import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'agent_boot.dart';
import 'agent_client.dart';
import 'agent_fs.dart';
import 'chat_events.dart';
import 'chat_history.dart';
import 'clock.dart';
import 'conversation_sender.dart';
import 'drafts.dart';
import 'features.dart';
import 'follow_up_queue.dart';
import 'host_records.dart';
import 'integrations.dart';
import 'jobs.dart';
import 'memory_store.dart';
import 'model_store.dart';
import 'models.dart';
import 'offline_prompts.dart';
import 'offline_queue.dart';
import 'plan_tracker.dart';
import 'remote_mode.dart';
import 'sent_attachments.dart';
import 'session_navigator.dart';
import 'session_store.dart';
import 'subagent_coordinator.dart';
import 'subagent_notifications_coordinator.dart';
import 'subagents.dart';
import 'todos.dart';
import 'transcript_store.dart';

export 'agent_boot.dart' show BootStatus;

/// App-wide agent state: boot, the active session's transcript rebuilt from
/// pi's event stream, and model/provider selection.
/// A scan waits for the user's yes to a paid reading ("ask first" in Settings → Vision translator).
class ScanNeedsConsent implements Exception {
  ScanNeedsConsent(this.ask);
  final VisionAsk ask;
}

class AgentController extends ChangeNotifier {
  AgentController(this.client) : features = Features(client) {
    _records = client.records.listen(_onRecord);
  }

  final AgentClient client;
  StreamSubscription<Map<String, dynamic>>? _records;
  late final integrations = Integrations(client);

  /// Made with the controller, not on first use: it keeps approvals and runs from the host's records, and one that
  /// arrived before anything looked at it would be lost.
  final Features features;

  /// The files the agent works on: this phone's, or the server's over the link ([RemoteMode] sets it).
  AgentFs fs = const LocalFs();

  /// The server agent, when the user set one up (server_agent.md). The phone's own agent otherwise.
  late final remote = RemoteMode(
    client: client,
    fs: () => fs,
    setFs: (next) => fs = next,
    restart: restart,
  );

  /// The agent's start/stop lifecycle and the status the root watches.
  late final lifecycle = AgentBoot(
    client: client,
    applyState: _applyState,
    notify: notifyListeners,
    onReady: _afterBootReady,
  );

  ValueNotifier<BootStatus> get bootStatus => lifecycle.bootStatus;
  BootStatus get status => lifecycle.status;
  set status(BootStatus value) => lifecycle.status = value;
  String? get bootError => lifecycle.bootError;
  set bootError(String? value) => lifecycle.bootError = value;
  int get bootFailures => lifecycle.bootFailures;
  set bootFailures(int value) => lifecycle.bootFailures = value;
  Map<String, dynamic> get info => lifecycle.info;
  set info(Map<String, dynamic> value) => lifecycle.info = value;

  Future<void> boot() => lifecycle.boot();
  Future<void> restart() => lifecycle.restart();

  // Session state
  final session = SessionStore();

  // Model catalog state.
  late final modelStore = ModelStore(
    call: (type, args) => client.call<Object?>(type, args),
    applyState: (state) async => _applyState(state),
    notify: notifyListeners,
  );

  ModelInfo? get model => modelStore.model;
  set model(ModelInfo? value) => modelStore.model = value;
  String get thinkingLevel => modelStore.thinkingLevel;
  set thinkingLevel(String value) => modelStore.thinkingLevel = value;
  List<String> get thinkingLevels => modelStore.thinkingLevels;
  set thinkingLevels(List<String> value) => modelStore.thinkingLevels = value;

  String? get sessionId => session.id;
  set sessionId(String? value) => session.id = value;
  String? get sessionName => session.name;
  set sessionName(String? value) => session.name = value;
  String? get sessionFile => session.file;
  set sessionFile(String? value) => session.file = value;
  String get cwd => session.cwd;
  set cwd(String value) => session.cwd = value;
  bool get isChat => session.isChat;
  set isChat(bool value) => session.isChat = value;
  String? get billingNotice => session.billingNotice;
  set billingNotice(String? value) => session.billingNotice = value;
  bool get busy => session.busy;
  set busy(bool value) => session.busy = value;
  String? get verifying => session.verifying;
  set verifying(String? value) => session.verifying = value;
  DateTime? get turnStartedAt => session.turnStartedAt;
  set turnStartedAt(DateTime? value) => session.turnStartedAt = value;
  bool get planMode => session.planMode;
  set planMode(bool value) => session.planMode = value;
  String get approvalMode => session.approvalMode;
  set approvalMode(String value) => session.approvalMode = value;
  SmartRouterState get smartRouter => session.smartRouter;
  set smartRouter(SmartRouterState value) => session.smartRouter = value;
  List<RoutingDecision> get routingLog => session.routingLog;
  set routingLog(List<RoutingDecision> value) => session.routingLog = value;
  Set<int> get autoRoutedTurns => session.autoRoutedTurns;

  /// Who asks whether a vision model may read a picture for this chat ("ask first" in Settings → Vision translator):
  /// every chat screen on screen adds itself and removes itself when it goes, and the newest one asks. A stack, not
  /// one slot: the panel's chat and the app's (kept underneath) are both alive, and the one that closes must not take
  /// the other's question away.
  final _visionConfirmers = <Future<bool> Function(VisionAsk ask)>[];

  void addVisionConfirmer(Future<bool> Function(VisionAsk ask) ask) => _visionConfirmers.add(ask);

  void removeVisionConfirmer(Future<bool> Function(VisionAsk ask) ask) => _visionConfirmers.remove(ask);

  static VisionAsk? _visionAsk(Object? r) =>
      r is Map && r['visionConsent'] is Map ? VisionAsk((r['visionConsent'] as Map).cast<String, dynamic>()) : null;

  /// Nobody to ask (no chat on screen): the message is not sent, and the chat says why instead of nothing happening.
  Future<bool> _confirmVision(VisionAsk ask) async {
    if (_visionConfirmers.isEmpty) {
      _addNotice(translate('The picture was not sent: open the chat to allow a vision model to read it.'), error: true);
      return false;
    }
    return _visionConfirmers.last(ask);
  }

  /// A photographed document read into text by a vision model through the router (Fitur 4); null when nothing was read.
  /// With "ask first" in Settings and no yes in this chat yet, throws [ScanNeedsConsent]: the caller asks, then calls
  /// again with [consent].
  Future<({String text, String name, double? credits})?> scanDocument(File photo, {bool consent = false}) async {
    final bytes = await photo.readAsBytes();
    final lower = photo.path.toLowerCase();
    final mime = lower.endsWith('.png') ? 'image/png' : lower.endsWith('.webp') ? 'image/webp' : 'image/jpeg';
    final r = (await client.call<Map>('scan_document', {
      'image': {'type': 'image', 'data': base64Encode(bytes), 'mimeType': mime},
      if (consent) 'visionConsent': true,
    })).cast<String, dynamic>();
    if (_visionAsk(r) case final ask?) throw ScanNeedsConsent(ask);
    final text = r['text'] as String? ?? '';
    return text.trim().isEmpty ? null : (text: text, name: r['name'] as String? ?? '', credits: (r['credits'] as num?)?.toDouble());
  }

  /// The whole output of a verification run.
  Future<String> verifyOutput(String id) async =>
      ((await client.call<Map>('verify_output', {'outputId': id}))['output'] as String?) ?? '';

  /// The open chat's entries, tools, streaming message and pending attachments.
  late final transcript = TranscriptStore(sessionId: () => sessionId, notify: notifyListeners);

  List<ChatEntry> get entries => transcript.entries;
  Map<String, ToolRun> get tools => transcript.tools;

  /// Bumped whenever the transcript's structure or a turn's final reply changes, so expensive derived views (the
  /// turn footers) can cache per version instead of rescanning on every streaming frame (PERF-05).
  int get transcriptVersion => transcript.version;

  /// Source-compatible with the old writable field; the app only reads it (TurnFooterCache).
  /// Writing it can leave cached turn footers stale.
  @Deprecated('Read-only in the app; TurnFooterCache keys on this value.')
  set transcriptVersion(int value) => transcript.version = value;

  /// Live subagents, mirrored from the host's subagent_* records. They are
  /// never transcript entries: the card list is rendered from here.
  final subagentStore = SubagentStore();

  /// Background jobs the agent started (`job` records). Their cards show them live; a job's result arrives in the chat
  /// as a [JobEntry].
  final jobStore = JobStore();

  /// Whether the host's job list was read at least once: until then, a card without a job is just not loaded yet, not
  /// a job the host lost (it forgets them when it restarts).
  bool jobsLoaded = false;

  /// The UI language for texts the controller produces (notifications). The
  /// app sets it to `tr`; tests and the default keep English.
  String Function(String) translate = (s) => s;

  late final subagentNotifications = SubagentNotifications(
    store: subagentStore,
    sessionFile: () => sessionFile,
    sessionId: () => sessionId,
    inBackground: () => inBackground,
    settings: () => integrations.settings,
    refreshSettings: () => integrations.refreshSettings(),
    notify: client.notify,
    cancel: client.cancelNotification,
    translate: (s) => translate(s),
  );

  /// The live subagents: mirroring the host's list, approvals and commands.
  late final subagentOps = SubagentCoordinator(
    call: (type, args) => client.call<Object?>(type, args),
    store: subagentStore,
    notifications: subagentNotifications,
    features: features,
    sessionId: () => sessionId,
    sessionFile: () => sessionFile,
    notify: notifyListeners,
  );

  /// Set by the home shell from the app lifecycle. While the app is in the
  /// background nothing is on screen, so the open chat's subagents notify too.
  bool get inBackground => _inBackground;
  bool _inBackground = false;
  set inBackground(bool v) {
    if (v == _inBackground) return;
    _inBackground = v;
    // A server agent hears it in its next ping and pushes instead of staying quiet (notify.ts).
    client.inBackground = v;
    unawaited(subagentNotifications.syncRunning());
  }

  /// Re-reads the host's background jobs (at boot, and after a reconnect that could not replay what it missed).
  /// All chats' jobs on purpose: the store draws other chats' cards after a switch, and the keep-alive counts every
  /// running job on the host. The host caps what it keeps per chat, so this list stays small.
  Future<void> refreshJobs() async {
    final list = await client.call<List>('job_list');
    jobStore.replaceAll(list.whereType<Map>().map((m) => m.cast<String, dynamic>()));
    jobsLoaded = true;
    features.setJobsRunning(jobStore.running);
    notifyListeners();
  }

  /// Stops a background job; its chat is then told it was stopped.
  Future<void> stopJob(String id) async {
    jobStore.apply((await client.call<Map>('job_stop', {'jobId': id})).cast<String, dynamic>());
    notifyListeners();
  }

  /// Re-reads the host's live subagents (after a reconnect or restart of the app side).
  Future<void> refreshSubagents() => subagentOps.refresh();

  /// Why a subagent the app saw at work is gone from the host.
  static const lostSubagent = SubagentCoordinator.lost;

  /// Reloads everything after a server link came back without being able to replay what it missed (the buffer had
  /// moved on, or the server's host was restarted): the chat, subagents, approvals still waiting, and background runs.
  /// On the phone this never happens.
  Future<void> resync() async {
    try {
      // The chat on screen stays on screen. A server host that was restarted comes back in another chat (its most
      // recent, or a new empty one); adopting that put an empty "Connect a model" screen in place of the chat the user
      // was in, with its work out of sight. Open the chat again instead (its file is on the server); only a chat that
      // is gone (deleted elsewhere) gives way to the host's.
      final open = sessionFile;
      final openCwd = cwd;
      var state = await client.call<Map<String, dynamic>>('state');
      if (open != null && state['sessionFile'] != open) {
        try {
          state = await client.call<Map<String, dynamic>>('open_session', {'path': open, 'cwd': openCwd});
        } on AgentError catch (_) {
          // Gone, or the host is busy in another chat: show what it has.
        }
      }
      _applyState(state);
      transcript.clearStreaming();
      await loadHistory();
      await refreshSubagents();
      await refreshJobs().catchError((_) {});
      await restoreApprovals();
      await features.refreshRuns().catchError((_) {});
      unawaited(integrations.refresh().catchError((_) {}));
      notifyListeners();
      unawaited(flushOffline());
    } catch (_) {
      // Dropped again before it finished: the next reconnect asks again.
    }
  }

  /// Shows again what still waits for an answer, chat and subagents alike (`approvals_pending`), and forgets cards the
  /// host no longer waits on.
  Future<void> restoreApprovals() => subagentOps.restoreApprovals();

  /// Subagents of the open chat, oldest first.
  List<SubagentState> get subagentsForCurrent => subagentOps.forCurrent;

  /// Active subagents of other chats (for the cross-chat banner).
  List<SubagentState> get subagentsElsewhere => subagentOps.elsewhere;

  /// Stops a subagent gracefully ([force] aborts it immediately instead).
  Future<void> stopSubagent(String id, {bool force = false}) => subagentOps.stop(id, force: force);

  /// Queues a message for a running subagent; it is sent at the next safe boundary.
  Future<void> queueSubagentMessage(String id, String text) => subagentOps.queueMessage(id, text);

  Future<void> removeQueuedSubagentMessage(String id, String queueId) =>
      subagentOps.removeQueuedMessage(id, queueId);

  Future<void> moveQueuedSubagentMessage(String id, String queueId, String direction) =>
      subagentOps.moveQueuedMessage(id, queueId, direction);

  /// Answers a subagent's approval request; [always] also allows the same
  /// action ([key]) for the rest of this app run, like the chat's approvals.
  Future<void> replySubagentApproval(String id, String approvalId, bool allow, {bool always = false, String? key}) =>
      subagentOps.replyApproval(id, approvalId, allow, always: always, key: key);

  /// The chat's plan: derived from the transcript, cached, with earlier plans the user dismissed.
  late final plans = PlanTracker(
    entries: () => entries,
    tools: () => tools,
    sessionId: () => sessionId,
    notify: notifyListeners,
  );

  /// The agent's plan for the chat (see [currentPlan]), worked out once per change rather than on
  /// every rebuild.
  TodoState? get todo => plans.todo;

  /// Hides a plan from an earlier turn that no longer applies.
  void dismissPlan(String id) => plans.dismiss(id);

  List<ProviderInfo> get providers => modelStore.providers;
  set providers(List<ProviderInfo> value) => modelStore.providers = value;
  List<ModelInfo> get models => modelStore.models;
  set models(List<ModelInfo> value) => modelStore.models = value;

  /// Login prompts and notices from pi's auth flow, handled by the UI.
  StreamController<Map<String, dynamic>> get authRecords => modelStore.authRecords;

  Timer? _notifyTimer;

  bool get hasModel => modelStore.hasModel;

  /// The display name for a model id from a transcript ("claude-sonnet-5-5" -> "Claude Sonnet 5.5"),
  /// or the id itself when the model isn't in the list.
  String modelLabel(String id) => modelStore.modelLabel(id);

  /// The tool the agent is running right now, for the ongoing notification.
  String? runningTool;

  // -------------------------------------------------------------------------
  // Lifecycle

  /// What the app loads once the host is up: providers and history first (home is already on screen), then the
  /// background refreshes, and finally the prompts typed while the server was away.
  Future<void> _afterBootReady() async {
    await refreshProviders();
    await loadHistory();
    unawaited(integrations.refresh().then((_) => integrations.refreshProjects()).catchError((_) {}));
    // Notification toggles and limits must be known before the first subagent record.
    unawaited(integrations.refreshSettings().then((_) {}).catchError((_) {}));
    // A server agent may have been waiting for answers while the app was closed: show them again.
    unawaited(refreshSubagents().then((_) => client.isRemote ? restoreApprovals() : null).catchError((_) {}));
    unawaited(refreshJobs().catchError((_) {}));
    // A server keeps its own clock (UTC as a rule): schedules follow the phone's time zone instead.
    if (client.isRemote) {
      unawaited(
        client
            .call('timezone_set', {'offsetMinutes': DateTime.now().timeZoneOffset.inMinutes})
            .then((_) {})
            .catchError((_) {}),
      );
    }
    // The server's newest automatic backup comes to this phone while the app is open (when they are on).
    if (client.isRemote) remote.startBackupPulls();
    // Messages typed while the server was out of reach, in an earlier run too, go now if the link is up.
    offline.load();
    unawaited(flushOffline());
  }

  // -------------------------------------------------------------------------
  // Conversation

  /// Sending, attachments, vision consent and Try again.
  late final sender = ConversationSender(
    call: (type, args) => client.call<Object?>(type, args),
    offline: offline,
    sendLocked: () => sendLocked,
    visionAsk: _visionAsk,
    confirmVision: _confirmVision,
    addNotice: (text, error) => _addNotice(text, error: error),
    queueAttachments: queueSentAttachments,
    retractAttachments: retractSentAttachments,
    noteQueued: followUps.noteQueued,
    whenLocked: _markRetryWhenFree,
  );

  /// Sends a chat message. Returns false when the host refuses it (budget, no model, host error): the caller must
  /// then keep the text, because a refused message never reaches the transcript and would otherwise be lost.
  ///
  /// With a server agent out of reach the message is kept instead ([offlinePrompts]) and goes once the link is back;
  /// that counts as sent.
  Future<bool> send(String text) => sender.send(text);

  // -------------------------------------------------------------------------
  // Messages typed while the server was out of reach

  /// The waiting-message queue: order, per-chat filtering, refusal state and persistence.
  late final offline = OfflineQueue(
    transport: AgentClientOfflineTransport(client),
    sessionId: () => sessionId,
    notify: notifyListeners,
    queueAttachments: queueSentAttachments,
    noteQueued: followUps.rememberQueued,
    retractAttachments: retractSentAttachments,
  );

  /// Waiting for the server link, oldest first, every chat's (see [offlineForCurrent]).
  List<OfflinePrompt> get offlinePrompts => offline.prompts;

  /// Tests and goldens seed the queue directly; the app only adds through hold()/load().
  set offlinePrompts(List<OfflinePrompt> prompts) => offline.replaceAll(prompts);

  /// The open chat's waiting messages (and any kept before chats were known).
  List<OfflinePrompt> get offlineForCurrent => offline.forCurrent;

  /// Sends the open chat's waiting messages in order, once the server is reachable.
  Future<void> flushOffline() => offline.flush();

  /// Tries a refused waiting message again.
  Future<void> retryOffline(String id) => offline.retry(id);

  /// Drops a waiting message; returns it, so its text can go back to the composer.
  OfflinePrompt? dropOffline(String id) => offline.drop(id);

  Future<void> abort() => client.call('abort');

  /// Work a switch between this phone and a server would cut off: the chat's turn, subagents, queued or running runs.
  bool get working => busy || subagentStore.all.any((s) => s.isActive) || features.runs.any((r) => r.active);

  /// The host refuses to switch chats mid-turn with this message (host.ts BUSY_SWITCH).
  static const busySwitchError = 'The agent is still working in this chat. Stop it before switching chats.';

  /// How long Stop and switch waits for the running turn to end (a stuck tool gets this long).
  @visibleForTesting
  static Duration stopToSwitchTimeout = const Duration(seconds: 10);

  // -------------------------------------------------------------------------
  // Browsing while the agent works (Fitur 8): looking is never locked, only sending is.

  /// Chat switching, the read-only view and the switch guard.
  late final navigator = SessionNavigator(
    call: (type, args) => client.call<Object?>(type, args),
    sessionId: () => sessionId,
    sessionFile: () => sessionFile,
    chatTitle: () => chatTitle,
    busy: () => busy,
    notify: notifyListeners,
    applyState: _applyState,
    resetTranscript: _resetTranscript,
    loadHistory: loadHistory,
    abort: abort,
    retry: retry,
    moveDraft: (from, to) => Drafts.instance.move(from, to),
    // Not a tear-off: dispose() must not construct Integrations for the first time.
    refreshProjects: () => integrations.refreshProjects(),
    setSessionName: (name) => sessionName = name,
    stopTimeout: () => stopToSwitchTimeout,
  );

  /// Loading the open chat's history, entry ids and summarized turns.
  late final history = ChatHistory(
    call: (type, args) => client.call<Object?>(type, args),
    transcript: transcript,
    sessionId: () => sessionId,
    resetTranscript: _resetTranscript,
    applyQueue: followUps.apply,
    loadRoutingLog: _loadRoutingLog,
    loadMemoryDecisions: () => _loadMemoryDecisions(),
    notify: notifyListeners,
  );

  /// Another chat shown read-only while the open chat (the one at work) works; null when the open chat is shown.
  ChatView? get viewing => navigator.viewing;

  /// Chats whose turn ended while the user looked elsewhere: the chat list marks them until opened.
  Set<String> get finishedUnseen => navigator.finishedUnseen;

  /// Says "`chat` is done" when the chat at work ends while another is on screen (the chat screen shows it quietly).
  StreamController<String> get viewFinished => navigator.viewFinished;

  /// Sending is locked: another chat is on screen while this one works.
  bool get sendLocked => navigator.sendLocked;

  /// Back to the open chat (the one at work), as it is now.
  void leaveView() => navigator.leaveView();

  void _unlockViewSoon() => navigator.unlockViewSoon();

  /// Whether a chat switch may go ahead: always when idle; while the agent
  /// works only if the user agrees to stop it, then once it has stopped.
  Future<bool> readyToSwitch() => navigator.readyToSwitch();

  /// Where a chat switch is going while one runs: the chat's path, or `new:<folder>` for a new chat.
  String? get switchingTo => navigator.switchingTo;

  /// The switch waits for the running turn to stop (the user chose Stop and switch).
  bool get stoppingToSwitch => navigator.stoppingToSwitch;

  /// Why a switch did not happen, for the user (English; the app translates it).
  StreamController<String> get switchProblems => navigator.switchProblems;

  /// Asks the user whether to stop the running turn to switch chats; set by
  /// the home shell (it owns a navigator). Null or false keeps the turn.
  Future<bool> Function()? get confirmStopToSwitch => navigator.confirmStopToSwitch;
  set confirmStopToSwitch(Future<bool> Function()? value) => navigator.confirmStopToSwitch = value;

  /// The [switchingTo] key of a new chat in [dir], or of a new plain conversation when [chat].
  static String newChatKey(String? dir, {bool chat = false}) => SessionNavigator.newChatKey(dir, chat: chat);

  /// Runs one switch to [target]; false when another is already running or the user kept the running turn.
  Future<bool> _switch(String target, Future<void> Function() go) => navigator.switchTo(target, go);

  /// Starts a session, in [dir] when given (a project folder), else the workspace. With [chat], a plain conversation
  /// instead (agent/src/chatmode.ts): the host gives it its own folder, so [dir] does not count then. False when the
  /// user kept the running turn instead, or another switch is still under way.
  Future<bool> newSession({String? dir, bool chat = false}) => navigator.newSession(dir: dir, chat: chat);

  /// Opens another chat. False when the user kept the running turn instead, or another switch is still under way.
  Future<bool> openSession(String path) => navigator.openSession(path);

  Future<void> renameSession(String path, String name) => navigator.renameSession(path, name);

  /// Deletes chats. If the open chat is among them, a fresh chat in the same folder takes its place.
  Future<int> deleteSessions(List<String> paths) => navigator.deleteSessions(paths);

  /// What deleting a project would lose (uncommitted work, unpushed commits, chats) and what blocks it.
  Future<ProjectDeleteCheck> projectDeleteCheck(String path) => navigator.projectDeleteCheck(path);

  /// Deletes a workspace project folder, and its chats when [deleteChats]. Returns how many chats went.
  Future<int> deleteProject(String path, {required bool deleteChats}) =>
      navigator.deleteProject(path, deleteChats: deleteChats);

  Future<List<SessionSummary>> listSessions() => navigator.listSessions();

  Future<void> loadHistory() => history.load();

  // -------------------------------------------------------------------------
  // Agent memory (agent/src/memory.ts)

  /// Memory proposals, decisions and the memory screens' host calls.
  late final memory = MemoryStore(
    call: (type, args) => client.call<Object?>(type, args),
    notify: notifyListeners,
  );

  /// The agent's memory proposals by id, as decided so far (their cards show Save / Edit / Refuse until then).
  Map<String, MemoryProposal> get memoryProposals => memory.proposals;

  /// What the user decided about the proposals in the loaded chat.
  Future<void> _loadMemoryDecisions() => memory.loadDecisions(tools);

  /// Saves a proposal (as proposed, or with the user's [text]) or refuses it.
  Future<void> decideMemory(String proposalId, {required bool save, String? text}) =>
      memory.decide(proposalId, save: save, text: text);

  /// A layer's entries, where they are kept (phone or server), and whether memory is on.
  Future<({List<MemoryEntry> entries, String host, bool on})> memoryList(String layer, {String? project}) =>
      memory.list(layer, project: project);

  Future<void> memoryAdd(String layer, String text, {String? project}) =>
      memory.add(layer, text, project: project);

  Future<void> memoryUpdate(String layer, String id, String text, {String? project}) =>
      memory.update(layer, id, text, project: project);

  Future<void> memoryRemove(String layer, String id, {String? project}) =>
      memory.remove(layer, id, project: project);

  Future<void> memoryClear(String layer, {String? project}) => memory.clear(layer, project: project);

  /// What a chat started with (the open one when [path] is null); null when it kept none.
  Future<MemorySnapshotInfo?> memorySnapshot([String? path]) => memory.snapshot(path);

  /// The open chat's routing log; an older host without the smart router has none.
  Future<void> _loadRoutingLog() async {
    try {
      final r = (await client.call<Map>('routing_log')).cast<String, dynamic>();
      routingLog = [for (final d in (r['log'] as List? ?? const [])) RoutingDecision((d as Map).cast<String, dynamic>())];
    } catch (_) {
      routingLog = const [];
    }
  }

  /// A chat's routing log by session id (the open chat's when null), for its details screen.
  Future<List<RoutingDecision>> routingLogOf([String? id]) async {
    final r = (await client.call<Map>('routing_log', {'sessionId': ?id})).cast<String, dynamic>();
    return [for (final d in (r['log'] as List? ?? const [])) RoutingDecision((d as Map).cast<String, dynamic>())];
  }

  /// Turns "Otomatis (Pintar)" on or off for the open chat. Picking a model by hand ([setModel]) also turns it off.
  Future<void> setSmartRouter(bool on) async {
    _applyState(await client.call<Map<String, dynamic>>('smart_router_set', {'on': on}));
    notifyListeners();
  }

  // -------------------------------------------------------------------------
  // Models & providers

  Future<void> refreshProviders() => modelStore.refresh();

  Future<void> setModel(ModelInfo m) => modelStore.setModel(m);

  /// How the agent asks before acting (`ask_all`, `ask_risky`, `auto`): saved on the host for every chat, and shown at once.
  Future<void> setApprovalMode(String mode) async {
    await integrations.updateSettings({'approvalMode': mode});
    approvalMode = mode;
    notifyListeners();
  }

  Future<void> setPlanMode(bool on) async {
    _applyState(await client.call<Map<String, dynamic>>('plan_mode', {'on': on}));
    notifyListeners();
  }

  /// Leaves plan mode and tells the agent to carry out its plan.
  Future<void> approvePlan([String? text]) async {
    _applyState(await client.call<Map<String, dynamic>>('plan_approve', {'text': ?text}));
    notifyListeners();
  }

  /// Sends with images (base64) attached; files are referenced by path in [text].
  /// Same false-on-refusal contract as [send].
  ///
  /// [attachments] ride along with the message's echo (see [queueSentAttachments]); queued here so a cancelled
  /// follow-up can drop them.
  Future<bool> sendWith(
    String text, {
    List<Map<String, String>> images = const [],
    List<SentAttachment> attachments = const [],
  }) => sender.sendWith(text, images: images, attachments: attachments);

  // -------------------------------------------------------------------------
  // Follow-ups waiting for the agent

  /// The follow-ups typed while the agent works: the host's queue and its attachments.
  late final followUps = FollowUpQueue(
    call: (type, args) => client.call<Object?>(type, args),
    sessionId: () => sessionId,
    notify: notifyListeners,
    retractAttachments: retractSentAttachments,
    addNotice: (text) => _addNotice(text),
  );

  /// Messages sent while the agent works, waiting for the turn's boundary
  /// (never steered in). Shown as dimmed bubbles; each can be cancelled.
  List<QueuedPrompt> get queuedPrompts => followUps.queuedPrompts;

  /// Cancels one waiting follow-up; the others keep their order. Returns its
  /// text (for "Edit"), or null when it had already been sent.
  Future<String?> cancelQueued(String id) => followUps.cancel(id);

  /// Tries the last failed request again (on the current model, which may have been changed since).
  Future<void> retry() => sender.retry();

  /// Another chat is on screen while this one works: Try again (a notification's too) waits until it is
  /// free, then runs in that chat; the locked composer says so meanwhile.
  void _markRetryWhenFree() {
    final v = viewing;
    if (v == null || v.isNew || v.retryWhenFree) return;
    v.retryWhenFree = true;
    notifyListeners();
  }

  /// Whether the transcript ends in an error the user could retry.
  bool get endsInError => !busy && lastTurnError != null;

  /// The error the transcript ends in, if any (also while the run is still winding down).
  String? get lastTurnError {
    if (entries.isEmpty) return null;
    final last = entries.last;
    if (last is AssistantEntry && last.error != null && !last.aborted) return last.error;
    if (last is NoticeEntry && last.error) return last.text;
    return null;
  }

  /// A short name for the open chat: its name, else its first message.
  String get chatTitle {
    final name = sessionName?.trim();
    if (name != null && name.isNotEmpty) return name;
    final first = entries.whereType<UserEntry>().firstOrNull?.text.trim().split('\n').first ?? '';
    return first.length > 48 ? '${first.substring(0, 47)}…' : (first.isEmpty ? 'GripHub AI Agent' : first);
  }

  /// The message an edit or fork is working on (its entry id, or `''` for a fork of the whole chat), while one runs.
  /// The chat dims that message and shows a spinner on it; another edit or fork waits for this one.
  String? rewinding;

  /// Runs one edit or fork at a time. Throws [AgentError] when one is already running.
  Future<String> _rewind(String? entryId, Future<String> Function() go) async {
    if (rewinding != null || switchingTo != null) throw AgentError('Wait for the chat to finish updating.');
    rewinding = entryId ?? '';
    notifyListeners();
    try {
      return await go();
    } finally {
      rewinding = null;
      notifyListeners();
    }
  }

  /// Rewinds to just before a user message; returns its text for editing.
  Future<String> editMessage(String entryId) => _rewind(entryId, () async {
    final r = await client.call<Map>('edit_message', {'entryId': entryId});
    await loadHistory();
    return r['text'] as String? ?? '';
  });

  /// Copies this chat into a new one, rewound to just before [entryId].
  Future<String> forkAt(String? entryId) => _rewind(entryId, () async {
    String text = '';
    final switched = await _switch('fork:${entryId ?? ''}', () async {
      final r = (await client.call<Map>('fork_session', {'entryId': ?entryId})).cast<String, dynamic>();
      _applyState(r);
      await loadHistory();
      text = r['text'] as String? ?? '';
    });
    if (!switched) throw AgentError(busySwitchError);
    return text;
  });

  Future<void> setThinking(String level) => modelStore.setThinking(level);

  Future<void> login(String provider, String method) => modelStore.login(provider, method);

  void answerAuth(int authId, String? value) => modelStore.answerAuth(authId, value);

  Future<void> logout(String provider) => modelStore.logout(provider);

  /// Custom endpoints (base URL + API key) the user added.
  Future<List<CustomProvider>> customProviders() => modelStore.customProviders();

  /// Adds or updates a custom endpoint; an empty apiKey keeps the saved one.
  Future<void> saveCustomProvider(Map<String, dynamic> provider) => modelStore.saveCustomProvider(provider);

  Future<void> deleteCustomProvider(String id) => modelStore.deleteCustomProvider(id);

  /// Lists the models an endpoint serves. Without [apiKey], the key saved for [providerId] is used.
  Future<List<CustomModel>> fetchProviderModels({
    required String api,
    required String baseUrl,
    String apiKey = '',
    String? providerId,
  }) => modelStore.fetchProviderModels(api: api, baseUrl: baseUrl, apiKey: apiKey, providerId: providerId);

  /// The chat's live event stream: turn, transcript, tools and compaction.
  late final chatEvents = ChatEvents(
    transcript: transcript,
    turnStartedAt: () => turnStartedAt,
    setTurnStartedAt: (value) => turnStartedAt = value,
    onBusy: _setBusy,
    onRunningTool: (tool) => runningTool = tool,
    refreshStateQuietly: _refreshStateQuietly,
    scheduleNotify: _scheduleNotify,
    onSessionName: (name) => sessionName = name,
    onThinkingLevel: (level) => thinkingLevel = level ?? thinkingLevel,
  );

  /// The host's record dispatcher: subagents, jobs, auth, memory, verification, routing and lifecycle.
  late final hostRecords = HostRecords(
    events: chatEvents,
    subagents: subagentStore,
    subagentNotifications: subagentNotifications,
    models: modelStore,
    jobs: jobStore,
    features: features,
    followUps: followUps,
    memory: memory,
    transcript: transcript,
    sessionId: () => sessionId,
    setTurnDone: () => turnStartedAt = null,
    translate: (text) => translate(text),
    scheduleNotify: _scheduleNotify,
    notify: notifyListeners,
    addNotice: _addNotice,
    applyState: _applyState,
    setVerifying: (command) => verifying = command,
    addRouting: (decision, router) {
      routingLog = [...routingLog, decision];
      if (router != null) smartRouter = SmartRouterState.fromJson(router.cast<String, dynamic>());
    },
    fillEntryIds: history.fillEntryIds,
    refreshProviders: refreshProviders,
    resync: resync,
    flushOffline: flushOffline,
    isRemote: () => client.isRemote,
    isReady: () => status == BootStatus.ready,
    failHost: _failHost,
  );

  // -------------------------------------------------------------------------
  // Event handling

  void _onRecord(Map<String, dynamic> record) => hostRecords.apply(record);

  /// Queues [files] to ride along with the next echoed user message: the echo may arrive before
  /// the send call returns, so the composer queues first and retracts on refusal; the queue drains
  /// in transcript order, so rapid sends still line up. Cleared with the transcript on switch/rewind/fork.
  void queueSentAttachments(List<SentAttachment> files) => transcript.queueAttachments(files);

  /// Drops a queued batch that never reached the transcript (refused send).
  void retractSentAttachments(List<SentAttachment> files) => transcript.retractAttachments(files);

  /// Adds a saved message as history would (for widget tests and goldens).
  @visibleForTesting
  void addHistoryMessage(Map<String, dynamic> m) => transcript.addMessage(m, fromHistory: true);

  /// Adds a message as the chat's file keeps it to [entries] (and a tool's result to [tools]): history, or the turns
  /// a summary replaced ([summarizedTurns]). [attached]: the files sent with a user message.
  static void addSavedMessage(
    Map<String, dynamic> m,
    List<ChatEntry> entries,
    Map<String, ToolRun> tools, {
    List<SentAttachment> attached = const [],
  }) => TranscriptStore.addSavedMessage(m, entries, tools, attached: attached);

  /// The open chat's older turns that a summary replaced: the model no longer gets them, but the chat's file keeps
  /// them, so they can still be read. Empty for a chat never summarized.
  Future<({List<ChatEntry> entries, Map<String, ToolRun> tools})> summarizedTurns() => history.summarizedTurns();

  void _failHost(int code) {
    status = BootStatus.failed;
    bootError = 'The agent process stopped (code $code).\n\n${client.stderrTail.join('\n')}';
    _setBusy(false);
    notifyListeners();
  }

  void _addNotice(String text, {bool error = false}) => transcript.addNotice(text, error: error);

  void _resetTranscript() {
    transcript.reset();
    followUps.reset();
  }

  void _setBusy(bool value) {
    if (busy == value) return;
    busy = value;
    if (!value) verifying = null;
    if (!value && viewing != null) _unlockViewSoon();
    // The foreground service keeps this phone's agent alive; a server agent needs nothing from the phone.
    if (!client.isRemote) client.setBusy(value);
    features.setChatBusy(value);
  }

  void _applyState(Map<String, dynamic> s) {
    final wasChat = sessionId;
    modelStore.applyHostState(s);
    sessionId = s['sessionId'] as String?;
    // A chat with messages kept while the server was away is open again: they go now (on its last visit the link may
    // have come back while another chat was open).
    if (sessionId != wasChat && status == BootStatus.ready) scheduleMicrotask(() => unawaited(flushOffline()));
    sessionName = s['sessionName'] as String?;
    sessionFile = s['sessionFile'] as String?;
    cwd = s['cwd'] as String? ?? cwd;
    // Said with every chat's state; an answer without it (an older host) is a coding chat's.
    isChat = s['chatMode'] == 'chat';
    billingNotice = s['billingNotice'] as String?;
    smartRouter = SmartRouterState.fromJson((s['smartRouter'] as Map?)?.cast<String, dynamic>());
    planMode = s['planMode'] == true;
    approvalMode = s['approvalMode'] as String? ?? approvalMode;
    if (s['isStreaming'] is bool) _setBusy(s['isStreaming'] as bool);
    // A turn under way: count from where the host is (it may have begun before the app was there).
    final elapsed = s['turnElapsedMs'];
    if (elapsed is num) {
      turnStartedAt = clock().subtract(Duration(milliseconds: elapsed.toInt()));
    } else if (s.containsKey('turnElapsedMs') || !busy) {
      turnStartedAt = null;
    }
    // Another chat may now be on screen: its subagents stop (or start) needing the running notification.
    if (subagentStore.all.isNotEmpty) unawaited(subagentNotifications.syncRunning());
  }

  /// Re-reads session state after something outside the chat changed it (the shell).
  Future<void> refreshState() async {
    _applyState(await client.call<Map<String, dynamic>>('state'));
    notifyListeners();
  }

  Future<void> _refreshStateQuietly() async {
    try {
      _applyState(await client.call<Map<String, dynamic>>('state'));
      notifyListeners();
    } catch (_) {}
  }

  /// Coalesces streaming updates to roughly one rebuild per frame.
  void _scheduleNotify() {
    if (_notifyTimer?.isActive ?? false) return;
    _notifyTimer = Timer(const Duration(milliseconds: 32), notifyListeners);
  }

  @override
  void dispose() {
    _records?.cancel();
    _records = null;
    lifecycle.dispose();
    _notifyTimer?.cancel();
    modelStore.dispose();
    navigator.dispose();
    super.dispose();
  }
}
