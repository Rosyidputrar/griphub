import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'agent_client.dart';
import 'agent_fs.dart';
import 'clock.dart';
import 'drafts.dart';
import 'features.dart';
import 'host_messages.dart';
import 'integrations.dart';
import 'jobs.dart';
import 'models.dart';
import 'offline_prompts.dart';
import 'remote_mode.dart';
import 'sent_attachments.dart';
import 'subagent_notifications.dart';
import 'subagents.dart';
import 'todos.dart';

enum BootStatus { starting, ready, failed }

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

  /// The server agent, when the user set one up (server_agent.md). The phone's own agent otherwise.
  late final remote = RemoteMode(this);

  /// The files the agent works on: this phone's, or the server's over the link ([RemoteMode] sets it).
  AgentFs fs = const LocalFs();

  /// The root listens only to boot status changes: streaming notifications must not rebuild the whole app (PERF-04).
  final bootStatus = ValueNotifier<BootStatus>(BootStatus.starting);
  BootStatus _status = BootStatus.starting;
  BootStatus get status => _status;
  set status(BootStatus value) {
    _status = value;
    // A late boot can finish after the app is gone: never touch a disposed notifier.
    if (!_disposed && bootStatus.value != value) bootStatus.value = value;
  }
  bool _disposed = false;
  String? bootError;

  /// Failed starts in a row (0 once one works): how long the server boot screen waits before trying again.
  int bootFailures = 0;

  /// The boot under way, so a second one joins it (see [boot]).
  Future<void>? _booting;
  Map<String, dynamic> info = const {};

  // Session state
  ModelInfo? model;
  String thinkingLevel = 'off';
  List<String> thinkingLevels = const ['off'];
  String? sessionId;
  String? sessionName;
  String? sessionFile;
  String cwd = '';
  bool busy = false;

  /// The open chat is a plain conversation (agent/src/chatmode.ts): a few tools, no project, no plan mode. False for a
  /// coding chat, and with a host from before chat mode.
  bool isChat = false;

  /// Set when the current model is billed differently than the user may expect.
  String? billingNotice;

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

  /// The verification command running now for the open chat (agent/src/verify.ts), for the activity line; null when
  /// none runs.
  String? verifying;

  /// The whole output of a verification run.
  Future<String> verifyOutput(String id) async =>
      ((await client.call<Map>('verify_output', {'outputId': id}))['output'] as String?) ?? '';

  /// Smart router ("Otomatis (Pintar)") for the open chat.
  SmartRouterState smartRouter = const SmartRouterState();

  /// The open chat's routing decisions, oldest first (loaded with the chat, then added to as they happen).
  List<RoutingDecision> routingLog = const [];

  /// User turns (0-based) whose model the smart router picked: their footers say so.
  Set<int> get autoRoutedTurns => {
    for (final d in routingLog)
      if (d.kind == 'route') d.turn,
  };

  /// Plan mode: the agent plans first and changes nothing until approved.
  bool planMode = false;
  String approvalMode = 'ask_risky';

  final entries = <ChatEntry>[];
  final tools = <String, ToolRun>{};

  /// Bumped whenever the transcript's structure or a turn's final reply changes, so expensive derived views (the
  /// turn footers) can cache per version instead of rescanning on every streaming frame (PERF-05).
  int transcriptVersion = 0;

  /// Live subagents, mirrored from the host's subagent_* records. They are
  /// never transcript entries: the card list is rendered from here.
  final subagentStore = SubagentStore();

  /// Background jobs the agent started (`job` records). Their cards show them live; a job's result arrives in the chat
  /// as a [JobEntry].
  final jobStore = JobStore();

  /// Whether the host's job list was read at least once: until then, a card without a job is just not loaded yet, not
  /// a job the host lost (it forgets them when it restarts).
  bool jobsLoaded = false;

  /// When the running turn began, by this phone's clock (from the host's count when the app joins a turn already
  /// under way); null between turns. The chat's live clock counts from here.
  DateTime? turnStartedAt;

  /// The UI language for texts the controller produces (notifications). The
  /// app sets it to `tr`; tests and the default keep English.
  String Function(String) translate = (s) => s;

  late final subagentNotifier = SubagentNotifier(
    notify: client.notify,
    cancel: client.cancelNotification,
    translate: (s) => translate(s),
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
    unawaited(_syncRunningNotification());
  }

  /// Whether [s] belongs to the open chat.
  bool _subagentIsOpen(SubagentState s) => s.parentSessionFile == sessionFile || s.parentSessionFile == sessionId;

  /// Whether nobody is looking at [s]'s card right now.
  bool _subagentUnseen(SubagentState s) => _inBackground || !_subagentIsOpen(s);

  /// Settings drive the notification toggles. They are loaded at boot, but a
  /// record can arrive first; then they are fetched before deciding.
  Future<AppSettings?> _subagentSettings() async =>
      integrations.settings ?? await integrations.refreshSettings().then<AppSettings?>((s) => s).catchError((_) => null);

  Future<void> _syncRunningNotification() async {
    final settings = await _subagentSettings();
    await subagentNotifier.syncRunning(
      subagentStore.all.where((s) => s.isActive && _subagentUnseen(s)).toList()
        ..sort((a, b) => a.createdAt.compareTo(b.createdAt)),
      enabled: settings?.subagentNotifyRunning ?? true,
    );
  }

  /// Drives notifications from a subagent record. Only subagents nobody is
  /// looking at notify; an open chat in the foreground already shows its cards.
  /// [answeredApproval] is the request the record ended (if any).
  Future<void> _syncSubagentNotifications(Map<String, dynamic> record, String? answeredApproval) async {
    if (answeredApproval != null) unawaited(subagentNotifier.cancelApproval(answeredApproval));
    switch (record['type']) {
      // Membership changes only: tool events stream far too often to
      // re-post a notification for, and they never change the set.
      case 'subagent_started' || 'subagent_status' || 'subagent_queued':
        await _syncRunningNotification();
      case 'subagent_finished':
        final s = subagentStore[(record['subagent'] as Map)['id'] as String? ?? ''];
        await _syncRunningNotification();
        if (s != null && _subagentUnseen(s)) {
          final settings = await _subagentSettings();
          await subagentNotifier.notifyFinished(
            s,
            notifyDone: settings?.subagentNotifyDone ?? true,
            notifyFailed: settings?.subagentNotifyFailed ?? true,
          );
        }
      case 'subagent_approval_request':
        final s = subagentStore[record['subagentId'] as String? ?? ''];
        final ap = s?.approval;
        if (s != null && ap != null && _subagentUnseen(s)) {
          final settings = await _subagentSettings();
          // Still pending after the settings round-trip?
          if (s.approval?.approvalId != ap.approvalId) return;
          await subagentNotifier.notifyApproval(s, ap, enabled: settings?.subagentNotifyApproval ?? true);
        }
    }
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
  Future<void> refreshSubagents() async {
    final list = await client.call<List>('subagent_list');
    final known = <String>{};
    for (final r in list.whereType<Map>()) {
      final rec = r.cast<String, dynamic>();
      known.add(rec['id'] as String? ?? '');
      subagentStore.applyRecord({'type': 'subagent_started', 'subagent': rec});
      if (rec['status'] != 'queued' && rec['status'] != 'running' && rec['status'] != 'waiting_approval' && rec['status'] != 'stopping') {
        subagentStore.applyRecord({'type': 'subagent_finished', 'subagent': rec});
      }
    }
    // One the app saw at work that the host no longer has went with a host that was restarted (the host keeps its
    // subagents in memory only). Shown as lost, as a lost background job is: never "running" for good.
    for (final s in subagentStore.all) {
      if (!s.isActive || known.contains(s.id)) continue;
      subagentStore.applyRecord({
        'type': 'subagent_finished',
        'subagent': {
          'id': s.id,
          'status': 'failed',
          'error': lostSubagent,
          'finishedAt': clock().millisecondsSinceEpoch,
        },
      });
    }
    notifyListeners();
  }

  /// Why a subagent the app saw at work is gone from the host.
  static const lostSubagent = "Lost: the server's agent was restarted while this subagent was at work.";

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
      _streaming = null;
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
  Future<void> restoreApprovals() async {
    final pending = (await client.call<List>('approvals_pending'))
        .whereType<Map>()
        .map((m) => m.cast<String, dynamic>())
        .toList();
    features.replaceApprovals(pending);
    final waiting = {
      for (final r in pending.where((r) => r['type'] == 'subagent_approval_request')) r['subagentId'] as String?: r,
    };
    for (final s in subagentStore.all) {
      final r = waiting[s.id];
      if (r != null) {
        subagentStore.applyRecord(r);
      } else if (s.approval != null) {
        subagentStore.applyRecord({
          'type': 'subagent_approval_dismiss',
          'subagentId': s.id,
          'approvalId': s.approval!.approvalId,
        });
      }
    }
    notifyListeners();
  }

  /// Subagents of the open chat, oldest first.
  List<SubagentState> get subagentsForCurrent => subagentStore.forParent(file: sessionFile, id: sessionId);

  /// Active subagents of other chats (for the cross-chat banner).
  List<SubagentState> get subagentsElsewhere => subagentStore.runningElsewhere(file: sessionFile, id: sessionId);

  /// Stops a subagent gracefully ([force] aborts it immediately instead).
  Future<void> stopSubagent(String id, {bool force = false}) =>
      client.call('subagent_stop', {'subagentId': id, 'force': force});

  /// Queues a message for a running subagent; it is sent at the next safe boundary.
  Future<void> queueSubagentMessage(String id, String text) =>
      client.call('subagent_queue', {'subagentId': id, 'text': text});

  Future<void> removeQueuedSubagentMessage(String id, String queueId) =>
      client.call('subagent_queue_remove', {'subagentId': id, 'queueId': queueId});

  Future<void> moveQueuedSubagentMessage(String id, String queueId, String direction) =>
      client.call('subagent_queue_move', {'subagentId': id, 'queueId': queueId, 'direction': direction});

  /// Answers a subagent's approval request; [always] also allows the same
  /// action ([key]) for the rest of this app run, like the chat's approvals.
  Future<void> replySubagentApproval(String id, String approvalId, bool allow, {bool always = false, String? key}) =>
      client.call('subagent_approval_reply', {
        'subagentId': id,
        'approvalId': approvalId,
        'allow': allow,
        'always': always,
        'key': ?key,
      });

  /// Plans the user closed (todo_write call ids); kept for the app's lifetime.
  final _dismissedPlans = <String>{};
  Object? _todoKey;
  TodoState? _todo;

  /// The agent's plan for the chat (see currentPlan), worked out once per change rather than on every rebuild.
  TodoState? get todo {
    final last = entries.lastOrNull;
    final key = (
      sessionId,
      entries.length,
      identityHashCode(last),
      last is AssistantEntry ? (last.streaming, last.blocks.length) : null,
      tools.length,
      tools.values.where((t) => t.status == ToolStatus.failed).length,
      _dismissedPlans.length,
    );
    if (key == _todoKey) return _todo;
    _todoKey = key;
    _todo = currentPlan(entries, tools: tools, dismissed: _dismissedPlans, saved: PlanStore.instance.recall(sessionId));
    // Kept on disk so the plan outlives compaction.
    if (_todo case final t? when t.currentTurn) PlanStore.instance.remember(sessionId, t);
    return _todo;
  }

  /// Hides a plan from an earlier turn that no longer applies.
  void dismissPlan(String id) {
    _dismissedPlans.add(id);
    notifyListeners();
  }

  List<ProviderInfo> providers = const [];
  List<ModelInfo> models = const [];

  /// Login prompts and notices from pi's auth flow, handled by the UI.
  final authRecords = StreamController<Map<String, dynamic>>.broadcast();

  AssistantEntry? _streaming;
  Timer? _notifyTimer;
  Timer? _unlockTimer;

  bool get hasModel => model != null;

  /// The display name for a model id from a transcript ("claude-sonnet-5-5" -> "Claude Sonnet 5.5"),
  /// or the id itself when the model isn't in the list.
  String modelLabel(String id) {
    if (model?.id == id) return model!.name;
    for (final m in models) {
      if (m.id == id) return m.name;
    }
    return id;
  }

  /// The tool the agent is running right now, for the ongoing notification.
  String? runningTool;

  // -------------------------------------------------------------------------
  // Lifecycle

  /// One boot at a time: a second "Try again" during the first joins it instead of racing its start (and its `ready`)
  /// and leaving one of the two waiting out the timeout.
  Future<void> boot() {
    final running = _booting;
    if (running != null) return running;
    final done = _boot();
    _booting = done;
    done.whenComplete(() {
      if (identical(_booting, done)) _booting = null;
    }).ignore();
    return done;
  }

  Future<void> _boot() async {
    status = BootStatus.starting;
    bootError = null;
    notifyListeners();
    try {
      await client.start();
      info = await client.call<Map<String, dynamic>>('hello');
      _applyState(info);
      // Home can appear now: the transcript and the model list load while it is on screen (PERF-06). A long chat no
      // longer holds the first frame, and its pictures stay encoded until a card shows them (PERF-02).
      status = BootStatus.ready;
      bootFailures = 0;
      notifyListeners();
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
      offlinePrompts = OfflinePromptStore.instance.load();
      unawaited(flushOffline());
    } catch (e) {
      status = BootStatus.failed;
      bootFailures++;
      final tail = client.stderrTail;
      bootError = [
        e.toString(),
        if (tail.isNotEmpty) tail.skip(tail.length > 20 ? tail.length - 20 : 0).join('\n'),
      ].join('\n\n');
    }
    notifyListeners();
  }

  Future<void> restart() async {
    status = BootStatus.starting;
    notifyListeners();
    await client.stop();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await boot();
  }

  // -------------------------------------------------------------------------
  // Conversation

  /// Sends a chat message. Returns false when the host refuses it (budget,
  /// no model, host error): the caller must then keep the text, because a
  /// refused message never reaches the transcript and would otherwise be
  /// lost. The failure itself is shown as a notice.
  ///
  /// With a server agent out of reach the message is kept instead ([offlinePrompts]) and goes once the link is back;
  /// that counts as sent.
  Future<bool> send(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return false;
    if (sendLocked) return false;
    if (_mustWait) return _hold(trimmed);
    try {
      _noteQueued(await client.call<Object?>('prompt', {'text': trimmed}));
      return true;
    } on AgentError catch (e) {
      if (_neverSent(e)) return _hold(trimmed);
      _addNotice(_droppedWhileSending(e) ? _maybeArrived : e.message, error: true);
      return false;
    }
  }

  // -------------------------------------------------------------------------
  // Messages typed while the server was out of reach

  /// Waiting for the server link, oldest first, every chat's (see [offlineForCurrent]).
  List<OfflinePrompt> offlinePrompts = [];

  /// The open chat's waiting messages (and any kept before chats were known).
  List<OfflinePrompt> get offlineForCurrent =>
      [for (final p in offlinePrompts) if (p.session == null || p.session == sessionId) p];

  int _offlineIds = 0;
  bool _flushing = false;

  bool get _linkDown => client.isRemote && !client.connection.value.connected;

  /// A new message waits too while the server is away, and while this chat already has messages waiting: it must not
  /// overtake them (one the host refused waits for the user, and so does everything typed after it).
  bool get _mustWait => client.isRemote && (_linkDown || offlineForCurrent.isNotEmpty);

  /// The message surely never reached the host: refused before sending, or not written to the link. Safe to keep and
  /// send again.
  bool _neverSent(AgentError e) => client.isRemote && (e.code == 'offline' || e.code == 'not_sent');

  /// The link dropped while the message was on its way: the host may have it and be working on it. Sending it again
  /// by itself could run the task twice, so the user decides once the chat is back.
  bool _droppedWhileSending(AgentError e) => client.isRemote && e.code == 'connection_lost';

  static const _maybeArrived =
      'The connection dropped while the message was being sent. Once it is back, check whether it arrived before '
      'sending it again.';

  bool _hold(String text, {List<Map<String, String>> images = const [], List<SentAttachment> attachments = const []}) {
    offlinePrompts = [
      ...offlinePrompts,
      OfflinePrompt(
        id: 'off-${clock().microsecondsSinceEpoch}-${_offlineIds++}',
        text: text,
        images: images,
        attachments: attachments,
        session: sessionId,
      ),
    ];
    OfflinePromptStore.instance.save(offlinePrompts);
    notifyListeners();
    return true;
  }

  /// Sends the open chat's waiting messages in order, once the server is reachable. The link dropping again leaves
  /// the rest waiting; a message the host refuses (budget, no model) stops there, marked with why, so nothing typed
  /// after it overtakes it.
  Future<void> flushOffline() async {
    if (_flushing || _linkDown || offlineForCurrent.isEmpty) return;
    _flushing = true;
    try {
      for (final p in offlineForCurrent) {
        if (p.error != null) break;
        queueSentAttachments(p.attachments);
        try {
          final r = await client.call<Object?>('prompt', {
            'text': p.text,
            if (p.images.isNotEmpty) 'images': p.images,
          });
          _noteQueued(r, p.attachments);
          offlinePrompts = [for (final o in offlinePrompts) if (o.id != p.id) o];
        } on AgentError catch (e) {
          retractSentAttachments(p.attachments);
          // Never sent: it waits for the next time the link is back. Anything else waits for the user: refused by the
          // host, or lost on the way (it may have arrived, and sending it again could run it twice).
          if (!_neverSent(e)) p.error = _droppedWhileSending(e) ? _maybeArrived : e.message;
          break;
        } finally {
          OfflinePromptStore.instance.save(offlinePrompts);
          notifyListeners();
        }
      }
    } finally {
      _flushing = false;
    }
  }

  /// Tries a refused waiting message again (after topping up, choosing a model, ...).
  Future<void> retryOffline(String id) async {
    for (final p in offlinePrompts) {
      if (p.id == id) p.error = null;
    }
    notifyListeners();
    await flushOffline();
  }

  /// Drops a waiting message; returns it, so its text can go back to the composer.
  OfflinePrompt? dropOffline(String id) {
    final p = offlinePrompts.where((o) => o.id == id).firstOrNull;
    if (p == null) return null;
    offlinePrompts = [for (final o in offlinePrompts) if (o.id != id) o];
    OfflinePromptStore.instance.save(offlinePrompts);
    notifyListeners();
    return p;
  }

  Future<void> abort() => client.call('abort');

  /// Work a switch between this phone and a server would cut off: the chat's turn, subagents, queued or running runs.
  bool get working => busy || subagentStore.all.any((s) => s.isActive) || features.runs.any((r) => r.active);

  /// The host refuses to switch chats mid-turn with this message (host.ts BUSY_SWITCH).
  static const busySwitchError = 'The agent is still working in this chat. Stop it before switching chats.';

  /// Asks the user whether to stop the running turn to switch chats; set by
  /// the home shell (it owns a navigator). Null or false keeps the turn.
  Future<bool> Function()? confirmStopToSwitch;

  /// How long Stop and switch waits for the running turn to end (a stuck tool gets this long).
  @visibleForTesting
  static Duration stopToSwitchTimeout = const Duration(seconds: 10);

  // -------------------------------------------------------------------------
  // Browsing while the agent works (Fitur 8): looking is never locked, only sending is.

  /// Another chat shown read-only while the open chat (the one at work) works; null when the open chat is shown.
  ChatView? viewing;

  /// Chats whose turn ended while the user looked elsewhere: the chat list marks them until opened.
  final finishedUnseen = <String>{};

  /// Says "`chat` is done" when the chat at work ends while another is on screen (the chat screen shows it quietly).
  final viewFinished = StreamController<String>.broadcast();

  /// Sending is locked: another chat is on screen while this one works.
  bool get sendLocked => viewing != null;

  /// Shows [path] read-only, or the open chat again when it is the open one.
  Future<void> _view(String path) async {
    if (path == sessionFile) return leaveView();
    final v = ChatView.chat(path);
    viewing = v;
    notifyListeners();
    try {
      final r = (await client.call<Map>('session_read', {'path': path})).cast<String, dynamic>();
      v
        ..sessionId = r['sessionId'] as String?
        ..name = r['sessionName'] as String?
        ..isChat = r['chatMode'] == 'chat';
      final sid = v.sessionId;
      var ordinal = 0;
      for (final m in (r['messages'] as List? ?? const []).cast<Map>()) {
        final msg = m.cast<String, dynamic>();
        addSavedMessage(
          msg,
          v.entries,
          v.tools,
          attached: msg['role'] == 'user' ? SentAttachments.instance.forMessage(sid, ordinal++) : const [],
        );
      }
    } catch (e) {
      v.error = e;
    }
    v.loaded = true;
    if (identical(viewing, v)) notifyListeners();
  }

  /// Back to the open chat (the one at work), as it is now.
  void leaveView() {
    if (viewing == null) return;
    viewing = null;
    notifyListeners();
  }

  /// The open chat's turn ended while another chat was on screen: that chat opens for real now (the agent is free),
  /// and its composer works. Waits a moment first: a queued follow-up starts the next turn at once.
  void _unlockViewSoon() {
    final chat = sessionFile;
    final title = chatTitle;
    _unlockTimer?.cancel();
    _unlockTimer = Timer(const Duration(milliseconds: 400), () async {
      final v = viewing;
      if (v == null || busy) return;
      if (chat != null) finishedUnseen.add(chat);
      viewFinished.add(title);
      try {
        if (v.isNew) {
          // What the waiting chat was given (a share, a selection, a quick start) comes along into the real one.
          await _newSession(dir: v.newDir, chat: v.newChatMode, draftFrom: v.key);
        } else if (await openSession(v.path!) && v.retryWhenFree && viewing == null) {
          await retry();
        }
      } catch (e) {
        switchProblems.add('$e');
      }
      if (identical(viewing, v)) viewing = null;
      notifyListeners();
    });
  }

  /// Whether a chat switch may go ahead: always when idle; while the agent
  /// works only if the user agrees to stop it, then once it has stopped. Opening or starting another chat no longer
  /// asks (it is shown read-only instead, see [viewing]); only rewinding the chat at work (edit, fork) still does.
  Future<bool> readyToSwitch() async {
    if (!busy) return true;
    final ask = confirmStopToSwitch;
    if (ask == null || !await ask()) return false;
    stoppingToSwitch = true;
    notifyListeners();
    try {
      await abort();
      // The turn ends on the host's agent_settled; wait for it, in steps, up to the timeout.
      const step = Duration(milliseconds: 100);
      for (var waited = Duration.zero; busy && waited < stopToSwitchTimeout; waited += step) {
        await Future<void>.delayed(step);
      }
    } catch (_) {
      // The abort itself failed (the link dropped): the turn is still running, which is said below.
    } finally {
      stoppingToSwitch = false;
      notifyListeners();
    }
    if (busy) switchProblems.add('The agent did not stop in time. Try again in a moment.');
    return !busy;
  }

  /// Where a chat switch is going while one runs: the chat's path, or `new:<folder>` for a new chat. One at a time: a
  /// second tap while the first still waits on the host does nothing, so chats are never opened twice or on top of
  /// each other. Rows show a spinner for the one being opened.
  String? switchingTo;

  /// The switch waits for the running turn to stop (the user chose Stop and switch).
  bool stoppingToSwitch = false;

  /// Why a switch did not happen, for the user (English; the app translates it).
  final switchProblems = StreamController<String>.broadcast();

  /// The [switchingTo] key of a new chat in [dir], or of a new plain conversation when [chat].
  static String newChatKey(String? dir, {bool chat = false}) => chat ? 'new-chat:' : 'new:${dir ?? ''}';

  /// Runs one switch to [target]; false when another is already running or the user kept the running turn.
  Future<bool> _switch(String target, Future<void> Function() go) async {
    if (switchingTo != null) return false;
    switchingTo = target;
    notifyListeners();
    try {
      if (!await readyToSwitch()) return false;
      await go();
      return true;
    } finally {
      switchingTo = null;
      notifyListeners();
    }
  }

  /// Starts a session, in [dir] when given (a project folder), else the workspace. With [chat], a plain conversation
  /// instead (agent/src/chatmode.ts): the host gives it its own folder, so [dir] does not count then. False when the
  /// user kept the running turn instead, or another switch is still under way.
  Future<bool> newSession({String? dir, bool chat = false}) async {
    // The agent works in the open chat: the new chat waits, read-only, and starts once it is free.
    if (busy) {
      viewing = ChatView.newChat(newDir: dir, newChatMode: chat);
      notifyListeners();
      return true;
    }
    return _newSession(dir: dir, chat: chat);
  }

  /// [draftFrom]: the key a read-only "new chat" kept its draft under; it moves to the new chat's id before anyone is
  /// told, so the composer opens with it.
  Future<bool> _newSession({String? dir, bool chat = false, String? draftFrom}) =>
      _switch(newChatKey(dir, chat: chat), () async {
        viewing = null;
        _applyState(
          await client.call<Map<String, dynamic>>('new_session', chat ? {'chatMode': 'chat'} : {'cwd': ?dir}),
        );
        if (draftFrom != null) Drafts.instance.move(draftFrom, sessionId);
        _resetTranscript();
      });

  /// Opens another chat. False when the user kept the running turn instead, or another switch is still under way.
  Future<bool> openSession(String path) async {
    finishedUnseen.remove(path);
    if (path == sessionFile && switchingTo == null) {
      leaveView();
      return true;
    }
    // The agent works in the open chat: show this one read-only, without a question and without stopping anything.
    if (busy) {
      await _view(path);
      return true;
    }
    return _switch(path, () async {
      _applyState(await client.call<Map<String, dynamic>>('open_session', {'path': path}));
      await loadHistory();
      viewing = null;
    });
  }

  Future<void> renameSession(String path, String name) async {
    await client.call('rename_session', {'path': path, 'name': name});
    if (path == sessionFile) sessionName = name;
    notifyListeners();
  }

  /// Deletes chats. If the open chat is among them, a fresh chat in the same folder takes its place.
  Future<int> deleteSessions(List<String> paths) async {
    final r = await client.call<Map<String, dynamic>>('delete_sessions', {'paths': paths});
    await _afterSwitch(r);
    return r['deleted'] as int? ?? 0;
  }

  /// What deleting a project would lose (uncommitted work, unpushed commits, chats) and what blocks it.
  Future<ProjectDeleteCheck> projectDeleteCheck(String path) async =>
      ProjectDeleteCheck(await client.call<Map<String, dynamic>>('project_delete_check', {'path': path}));

  /// Deletes a workspace project folder, and its chats when [deleteChats]. Returns how many chats went.
  Future<int> deleteProject(String path, {required bool deleteChats}) async {
    final r = await client.call<Map<String, dynamic>>('delete_project', {'path': path, 'deleteChats': deleteChats});
    await _afterSwitch(r);
    await integrations.refreshProjects();
    return r['deletedChats'] as int? ?? 0;
  }

  /// Applies host state after a delete; the transcript reloads when the open chat was replaced.
  Future<void> _afterSwitch(Map<String, dynamic> state) async {
    final before = sessionId;
    _applyState(state);
    if (sessionId != before) await loadHistory();
    notifyListeners();
  }

  Future<List<SessionSummary>> listSessions() async {
    final list = await client.call<List>('sessions');
    final out = list.map((e) => SessionSummary((e as Map).cast<String, dynamic>())).toList()
      ..sort((a, b) => b.modified.compareTo(a.modified));
    return out;
  }

  Future<void> loadHistory() async {
    final messages = await client.call<List>('messages');
    _resetTranscript();
    var added = 0;
    for (final m in messages.cast<Map>()) {
      _addMessage(m.cast<String, dynamic>(), fromHistory: true);
      // Home is already on screen: let a long chat land in pieces instead of one blocking loop (PERF-06).
      if (++added % 120 == 0) await Future<void>.delayed(Duration.zero);
    }
    // Follow-ups still waiting (after a reconnect, or the app came back).
    try {
      final q = await client.call<Object?>('prompt_queue');
      if (q is List) _applyQueue({'items': q});
    } catch (_) {}
    await _loadRoutingLog();
    await _loadMemoryDecisions();
    notifyListeners();
  }

  /// Fills in the entry id of a user message heard live (the host's echo carries one only when history is read), so a
  /// rewind or fork names the turn itself. Skipped when the transcript changed meanwhile, and by an older host.
  Future<void> _fillEntryIds() async {
    final users = entries.whereType<UserEntry>().toList();
    if (users.isEmpty || users.every((e) => (e.entryId ?? '').isNotEmpty)) return;
    final sid = sessionId;
    try {
      final ids = (await client.call<List>('user_entry_ids')).cast<String>();
      if (sid != sessionId || ids.length != users.length) return;
      for (var i = 0; i < users.length; i++) {
        if ((users[i].entryId ?? '').isEmpty) users[i].entryId = ids[i];
      }
      notifyListeners();
    } catch (_) {
      // An older host: the message stays on the ordinal fallback.
    }
  }

  // -------------------------------------------------------------------------
  // Agent memory (agent/src/memory.ts)

  /// The agent's memory proposals by id, as decided so far (their cards show Save / Edit / Refuse until then).
  final memoryProposals = <String, MemoryProposal>{};

  /// What the user decided about the proposals in the loaded chat.
  Future<void> _loadMemoryDecisions() async {
    // Ids as the host wrote them; anything else in a saved chat (another type, a hand-edited file) is passed over.
    final ids = [
      for (final r in tools.values)
        if (r.details?['proposal'] case {'id': final String id} when id.isNotEmpty) id,
    ];
    if (ids.isEmpty) return;
    try {
      final r = (await client.call<Map>('memory_proposals', {'ids': ids})).cast<String, dynamic>();
      for (final v in r.values) {
        final p = MemoryProposal((v as Map).cast<String, dynamic>());
        memoryProposals[p.id] = p;
      }
    } catch (_) {}
  }

  /// Saves a proposal (as proposed, or with the user's [text]) or refuses it.
  Future<void> decideMemory(String proposalId, {required bool save, String? text}) async {
    final r = await client.call<Map>('memory_decide', {
      'proposalId': proposalId,
      'action': save ? 'save' : 'reject',
      'text': ?text,
    });
    final p = MemoryProposal(r.cast<String, dynamic>());
    memoryProposals[p.id] = p;
    notifyListeners();
  }

  Map<String, dynamic> _memoryArgs(String layer, String? project) => {'layer': layer, 'project': ?project};

  /// A layer's entries, where they are kept (phone or server), and whether memory is on.
  Future<({List<MemoryEntry> entries, String host, bool on})> memoryList(String layer, {String? project}) async {
    final r = (await client.call<Map>('memory_list', _memoryArgs(layer, project))).cast<String, dynamic>();
    return (
      entries: [for (final e in (r['entries'] as List? ?? const [])) MemoryEntry((e as Map).cast<String, dynamic>())],
      host: r['host'] as String? ?? 'phone',
      on: r['on'] != false,
    );
  }

  Future<void> memoryAdd(String layer, String text, {String? project}) =>
      client.call('memory_add', {..._memoryArgs(layer, project), 'text': text});

  Future<void> memoryUpdate(String layer, String id, String text, {String? project}) =>
      client.call('memory_update', {..._memoryArgs(layer, project), 'entryId': id, 'text': text});

  Future<void> memoryRemove(String layer, String id, {String? project}) =>
      client.call('memory_remove', {..._memoryArgs(layer, project), 'entryId': id});

  Future<void> memoryClear(String layer, {String? project}) => client.call('memory_clear', _memoryArgs(layer, project));

  /// What a chat started with (the open one when [path] is null); null when it kept none.
  Future<MemorySnapshotInfo?> memorySnapshot([String? path]) async {
    final r = await client.call<Object?>('memory_snapshot', {'path': ?path});
    return r is Map ? MemorySnapshotInfo(r.cast<String, dynamic>()) : null;
  }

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

  Future<void> refreshProviders() async {
    final list = await client.call<List>('providers');
    providers = list.map((e) => ProviderInfo((e as Map).cast<String, dynamic>())).toList()
      ..sort((a, b) {
        if (a.configured != b.configured) return a.configured ? -1 : 1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    final available = await client.call<List>('models');
    models = available.map((e) => ModelInfo((e as Map).cast<String, dynamic>())).toList();
    notifyListeners();
  }

  Future<void> setModel(ModelInfo m) async {
    _applyState(await client.call<Map<String, dynamic>>('set_model', {'provider': m.provider, 'model': m.id}));
    notifyListeners();
  }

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
  /// [attachments] ride along with the message's echo (see
  /// [queueSentAttachments]); queued here so a cancelled follow-up can drop them.
  Future<bool> sendWith(
    String text, {
    List<Map<String, String>> images = const [],
    List<SentAttachment> attachments = const [],
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty && images.isEmpty) return false;
    // Another chat is on screen while this one works: nothing is sent from it, whatever asked (Fitur 8).
    if (sendLocked) return false;
    final body = trimmed.isEmpty ? 'See the attached image.' : trimmed;
    if (_mustWait) return _hold(body, images: images, attachments: attachments);
    queueSentAttachments(attachments);
    try {
      var r = await client.call<Object?>('prompt', {
        'text': body,
        'images': images,
      });
      // "Ask first": a picture for a model that cannot read it waits for a yes before the paid reading.
      if (_visionAsk(r) case final ask?) {
        if (!await _confirmVision(ask)) {
          retractSentAttachments(attachments);
          return false;
        }
        r = await client.call<Object?>('prompt', {'text': body, 'images': images, 'visionConsent': true});
      }
      _noteQueued(r, attachments);
      return true;
    } on AgentError catch (e) {
      retractSentAttachments(attachments);
      if (_neverSent(e)) return _hold(body, images: images, attachments: attachments);
      _addNotice(_droppedWhileSending(e) ? _maybeArrived : e.message, error: true);
      return false;
    }
  }

  // -------------------------------------------------------------------------
  // Follow-ups waiting for the agent

  /// Messages sent while the agent works, waiting for the turn's boundary
  /// (never steered in). Shown as dimmed bubbles; each can be cancelled.
  List<QueuedPrompt> queuedPrompts = const [];

  /// Attachments of each queued follow-up, by queue id, so cancelling drops them too.
  final _queuedAttachments = <String, List<SentAttachment>>{};

  void _noteQueued(Object? result, [List<SentAttachment> attachments = const []]) {
    final id = result is Map ? result['queued'] as String? : null;
    if (id != null && attachments.isNotEmpty) _queuedAttachments[id] = attachments;
  }

  void _applyQueue(Map<String, dynamic> record) {
    final sid = record['sessionId'] as String?;
    if (sid != null && sessionId != null && sid != sessionId) return;
    queuedPrompts = [for (final i in (record['items'] as List? ?? const []).whereType<Map>()) QueuedPrompt(i.cast())];
    final live = {for (final q in queuedPrompts) q.id};
    _queuedAttachments.removeWhere((id, _) => !live.contains(id));
    notifyListeners();
  }

  /// Cancels one waiting follow-up; the others keep their order. Returns its
  /// text (for "Edit"), or null when it had already been sent.
  Future<String?> cancelQueued(String id) async {
    final q = queuedPrompts.where((q) => q.id == id).firstOrNull;
    if (q == null) return null;
    // Gone from the screen at once; the host confirms with a prompt_queue record.
    queuedPrompts = queuedPrompts.where((x) => x.id != id).toList();
    notifyListeners();
    try {
      await client.call('prompt_queue_remove', {'queueId': id});
      final files = _queuedAttachments.remove(id);
      if (files != null) retractSentAttachments(files);
      return q.text;
    } on AgentError catch (e) {
      // Already delivered: it is in the chat now.
      _addNotice(e.message);
      return null;
    }
  }

  /// Tries the last failed request again (on the current model, which may have been changed since).
  Future<void> retry() async {
    // Another chat on screen while this one works: Try again (a notification's too) waits until it is free, then runs
    // in that chat; the locked composer says so meanwhile.
    if (sendLocked) {
      final v = viewing!;
      if (!v.isNew && !v.retryWhenFree) {
        v.retryWhenFree = true;
        notifyListeners();
      }
      return;
    }
    try {
      final r = await client.call<Object?>('retry');
      if (_visionAsk(r) case final ask?) {
        if (await _confirmVision(ask)) await client.call<Object?>('retry', {'visionConsent': true});
      }
    } on AgentError catch (e) {
      _addNotice(e.message, error: true);
    }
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

  Future<void> setThinking(String level) async {
    _applyState(await client.call<Map<String, dynamic>>('set_thinking', {'level': level}));
    notifyListeners();
  }

  Future<void> login(String provider, String method) async {
    await client.call('login', {'provider': provider, 'method': method});
    await refreshProviders();
    if (model == null) {
      _applyState(await client.call<Map<String, dynamic>>('state'));
      if (model == null && models.isNotEmpty) await setModel(models.first);
    }
    notifyListeners();
  }

  void answerAuth(int authId, String? value) {
    client.call('auth_reply', {'authId': authId, 'value': value, 'cancel': value == null});
  }

  Future<void> logout(String provider) async {
    await client.call('logout', {'provider': provider});
    await refreshProviders();
    _applyState(await client.call<Map<String, dynamic>>('state'));
    notifyListeners();
  }

  /// Custom endpoints (base URL + API key) the user added.
  Future<List<CustomProvider>> customProviders() async =>
      (await client.call<List>('custom_providers'))
          .map((e) => CustomProvider((e as Map).cast<String, dynamic>()))
          .toList();

  /// Adds or updates a custom endpoint; an empty apiKey keeps the saved one.
  Future<void> saveCustomProvider(Map<String, dynamic> provider) async {
    await client.call('custom_provider_save', {'provider': provider});
    await refreshProviders();
    // The host swaps in the saved definition for the open chat: pick up its thinking levels and limits.
    _applyState(await client.call<Map<String, dynamic>>('state'));
    if (model == null && models.isNotEmpty) await setModel(models.first);
    notifyListeners();
  }

  Future<void> deleteCustomProvider(String id) async {
    await client.call('custom_provider_delete', {'providerId': id});
    await refreshProviders();
    _applyState(await client.call<Map<String, dynamic>>('state'));
    notifyListeners();
  }

  /// Lists the models an endpoint serves. Without [apiKey], the key saved for [providerId] is used.
  Future<List<CustomModel>> fetchProviderModels({
    required String api,
    required String baseUrl,
    String apiKey = '',
    String? providerId,
  }) async {
    final list = await client.call<List>('custom_provider_fetch_models', {
      'api': api,
      'baseUrl': baseUrl,
      'apiKey': apiKey,
      'providerId': ?providerId,
    });
    return list.map((e) => CustomModel((e as Map).cast<String, dynamic>())).toList();
  }

  // -------------------------------------------------------------------------
  // Event handling

  void _onRecord(Map<String, dynamic> record) {
    switch (record['type']) {
      case 'event':
        _onEvent((record['event'] as Map).cast<String, dynamic>());
      case 'subagent_started' ||
          'subagent_finished' ||
          'subagent_event' ||
          'subagent_status' ||
          'subagent_queued' ||
          'subagent_approval_request' ||
          'subagent_approval_dismiss':
        // The request this record ends, read before the store forgets it.
        final subId = record['subagentId'] as String? ?? ((record['subagent'] as Map?)?['id'] as String?);
        final before = subagentStore[subId ?? '']?.approval?.approvalId;
        subagentStore.applyRecord(record);
        final after = subagentStore[subId ?? '']?.approval?.approvalId;
        final answered = record['type'] == 'subagent_approval_dismiss'
            ? record['approvalId'] as String? ?? before
            : (before != null && before != after ? before : null);
        unawaited(_syncSubagentNotifications(record, answered));
        _scheduleNotify();
      case 'auth_prompt' || 'auth_event' || 'auth_dismiss':
        authRecords.add(record);
      case 'job':
        jobStore.apply((record['job'] as Map).cast<String, dynamic>());
        features.setJobsRunning(jobStore.running);
        _scheduleNotify();
      // The turn is over: its last reply shows how long it took.
      case 'agent_done' when record['turnMs'] is num && record['retrying'] != true:
        final last = entries.lastWhere((e) => e is AssistantEntry, orElse: () => NoticeEntry(''));
        if (last is AssistantEntry) last.turnMs = (record['turnMs'] as num).toInt();
        transcriptVersion++;
        turnStartedAt = null;
        _scheduleNotify();
        // A message heard live has no entry id yet: the host says them now that the turn is saved.
        unawaited(_fillEntryIds());
      // GripHub's model list changed on its daily refresh: reload the picker.
      case 'models_changed':
        unawaited(refreshProviders().catchError((_) {}));
      case 'notice':
        // Startup hints ("no models") are covered by the empty state; the rest
        // (model fallback, triggers) are worth showing.
        final message = record['message'] as String? ?? '';
        // A request ended by a limit (the daily budget, the tool-call cap) is a stop the person has to act on, not a hint.
        if (!message.startsWith('No models available')) _addNotice(message, error: limitStopOf(message) != null);
      // The host changed session state on its own (e.g. a fallback model).
      case 'prompt_queue':
        _applyQueue(record);
      case 'state':
        _applyState((record['state'] as Map).cast<String, dynamic>());
        notifyListeners();
      // A memory proposal was made or decided (agent/src/memory.ts).
      case 'memory_proposal':
        final p = MemoryProposal((record['proposal'] as Map).cast<String, dynamic>());
        memoryProposals[p.id] = p;
        notifyListeners();
      // "ingat ini": kept at once, or refused (a secret, not a fact): said quietly in the chat.
      case 'memory_saved':
        final entry = (record['entry'] as Map?)?['text'] as String? ?? '';
        _addNotice(translate('Remembered: {fact}').replaceAll('{fact}', entry));
      case 'memory_refused':
        _addNotice('${translate('Not remembered')}: ${translate(record['reason'] as String? ?? '')}');
      // Self-verification's check started or ended (agent/src/verify.ts).
      case 'verify' when record['sessionId'] == null || record['sessionId'] == sessionId:
        verifying = record['phase'] == 'running' ? record['command'] as String? : null;
        notifyListeners();
      // A routing decision of the open chat, as it happened (agent/src/smartrouter.ts).
      case 'routing' when record['sessionId'] == sessionId:
        routingLog = [...routingLog, RoutingDecision((record['decision'] as Map).cast<String, dynamic>())];
        final sr = record['smartRouter'];
        if (sr is Map) smartRouter = SmartRouterState.fromJson(sr.cast<String, dynamic>());
        notifyListeners();
      case 'error':
        _addNotice(readableError(record['message'] as String? ?? 'Error'), error: true);
      // A server link that could not replay what it missed: reload instead.
      case 'resync':
        unawaited(resync());
      // Back without a gap: what was typed meanwhile goes now. After a gap, resync sends it once the chat is reloaded.
      case 'reconnected' when record['resync'] != true:
        unawaited(flushOffline());
      // On a server agent an exit is the link dropping, not the host: the client reconnects by itself.
      case 'exit' when client.isRemote:
        break;
      case 'exit':
        if (status == BootStatus.ready) {
          status = BootStatus.failed;
          bootError = 'The agent process stopped (code ${record['code']}).\n\n${client.stderrTail.join('\n')}';
          _setBusy(false);
          notifyListeners();
        }
    }
  }

  void _onEvent(Map<String, dynamic> e) {
    switch (e['type']) {
      case 'agent_start':
        turnStartedAt ??= clock();
        _setBusy(true);
      case 'agent_settled':
        _setBusy(false);
        runningTool = null;
        _streaming = null;
        _refreshStateQuietly();
      case 'message_start':
        _addMessage((e['message'] as Map).cast<String, dynamic>());
      case 'message_update':
        _applyDelta((e['assistantMessageEvent'] as Map).cast<String, dynamic>());
      case 'message_end':
        final message = (e['message'] as Map).cast<String, dynamic>();
        if (message['role'] == 'assistant') {
          (_streaming ?? _lastAssistant())?.applyMessage(message);
          _streaming = null;
          transcriptVersion++;
        }
      case 'tool_execution_start':
        tools[e['toolCallId'] as String] = ToolRun(e['toolCallId'] as String);
        runningTool = e['toolName'] as String?;
      case 'tool_execution_update':
        final run = tools.putIfAbsent(e['toolCallId'] as String, () => ToolRun(e['toolCallId'] as String));
        run.output = contentText((e['partialResult'] as Map?)?['content']);
        run.imageJob = ImageJob.fromDetails((e['partialResult'] as Map?)?['details']) ?? run.imageJob;
      case 'tool_execution_end':
        final run = tools.putIfAbsent(e['toolCallId'] as String, () => ToolRun(e['toolCallId'] as String));
        run.output = contentText((e['result'] as Map?)?['content']);
        run.images = contentImageData((e['result'] as Map?)?['content']);
        run.imageJob = ImageJob.fromDetails((e['result'] as Map?)?['details']) ?? run.imageJob;
        run.details = ((e['result'] as Map?)?['details'] as Map?)?.cast<String, dynamic>();
        run.status = e['isError'] == true ? ToolStatus.failed : ToolStatus.done;
        runningTool = null;
      // The older turns are being summarized; the line it adds runs a clock until compaction_end says how it went.
      case 'compaction_start':
        entries.add(
          CompactionEntry(
            startedAt: clock(),
            limit: e['reason'] == 'limit' ? (e['limit'] as num?)?.toInt() : null,
          ),
        );
        transcriptVersion++;
      case 'compaction_end':
        final c = entries.whereType<CompactionEntry>().where((c) => c.running).lastOrNull;
        if (c != null) {
          final result = (e['result'] as Map?)?.cast<String, dynamic>();
          c
            ..running = false
            ..took = c.startedAt == null ? null : clock().difference(c.startedAt!)
            ..aborted = e['aborted'] == true
            ..error = e['errorMessage'] as String?
            ..tokensBefore = (result?['tokensBefore'] as num?)?.toInt()
            ..tokensAfter = (result?['estimatedTokensAfter'] as num?)?.toInt()
            ..credits = _credits(result?['griphubCost']);
          transcriptVersion++;
        }
      case 'session_info_changed':
        sessionName = e['name'] as String?;
      case 'thinking_level_changed':
        thinkingLevel = e['level'] as String? ?? thinkingLevel;
      default:
        return;
    }
    _scheduleNotify();
  }

  /// Attachments queued by the composer for the next user message the
  /// host echoes. The echo may arrive before the send call returns, so the
  /// composer queues first and retracts on refusal; the queue drains in
  /// transcript order, so rapid sends still line up. Cleared with the
  /// transcript on session switch, rewind and fork.
  final _pendingAttachments = <List<SentAttachment>>[];

  /// Queues [files] to ride along with the next echoed user message.
  void queueSentAttachments(List<SentAttachment> files) {
    if (files.isNotEmpty) _pendingAttachments.add(files);
  }

  /// Drops a queued batch that never reached the transcript (refused send).
  void retractSentAttachments(List<SentAttachment> files) {
    for (var i = _pendingAttachments.length - 1; i >= 0; i--) {
      if (identical(_pendingAttachments[i], files)) {
        _pendingAttachments.removeAt(i);
        return;
      }
    }
  }

  /// Adds a saved message as history would (for widget tests and goldens).
  @visibleForTesting
  void addHistoryMessage(Map<String, dynamic> m) => _addMessage(m, fromHistory: true);

  void _addMessage(Map<String, dynamic> m, {bool fromHistory = false}) {
    transcriptVersion++;
    switch (m['role']) {
      case 'user' when fromHistory:
        // The ordinal among user messages is assigned here, at append time,
        // so it always matches the transcript order — including history
        // reloads and rewind-and-resend (which reuses the index).
        final ordinal = entries.whereType<UserEntry>().length;
        addSavedMessage(m, entries, tools, attached: SentAttachments.instance.forMessage(sessionId, ordinal));
      case 'user':
        final ordinal = entries.whereType<UserEntry>().length;
        final attached = _pendingAttachments.isNotEmpty ? _pendingAttachments.removeAt(0) : const <SentAttachment>[];
        if (attached.isNotEmpty) SentAttachments.instance.record(sessionId, ordinal, attached);
        addSavedMessage(m, entries, tools, attached: attached);
      case 'assistant' when !fromHistory:
        final entry = AssistantEntry();
        if ((m['content'] as List?)?.isNotEmpty == true) entry.applyMessage(m);
        entry.streaming = true;
        entries.add(entry);
        _streaming = entry;
      default:
        addSavedMessage(m, entries, tools);
    }
  }

  /// Adds a message as the chat's file keeps it to [entries] (and a tool's result to [tools]): history, or the turns
  /// a summary replaced ([summarizedTurns]). [attached]: the files sent with a user message.
  static void addSavedMessage(
    Map<String, dynamic> m,
    List<ChatEntry> entries,
    Map<String, ToolRun> tools, {
    List<SentAttachment> attached = const [],
  }) {
    switch (m['role']) {
      case 'user':
        final (text, reads) = splitVisionReads(contentText(m['content']));
        entries.add(UserEntry(
          text,
          images: contentImages(m['content']),
          attachments: attached,
          visionReads: reads,
          entryId: m['griphubEntryId'] as String?,
        ));
      case 'assistant':
        entries.add(
          AssistantEntry()
            ..applyMessage(m)
            ..streaming = false,
        );
      case 'toolResult':
        final run = tools.putIfAbsent(m['toolCallId'] as String, () => ToolRun(m['toolCallId'] as String));
        run.output = contentText(m['content']);
        run.images = contentImageData(m['content']);
        run.imageJob = ImageJob.fromDetails(m['details']);
        run.details = (m['details'] as Map?)?.cast<String, dynamic>();
        run.status = m['isError'] == true ? ToolStatus.failed : ToolStatus.done;
      case 'bashExecution':
        entries.add(NoticeEntry('\$ ${m['command']}\n${m['output']}'));
      case 'compactionSummary':
        entries.add(
          CompactionEntry(running: false, tokensBefore: (m['tokensBefore'] as num?)?.toInt())
            ..credits = _credits(m['griphubCost']),
        );
      // A background job's result: the host's message to the agent, shown as a notice of the job's end.
      case 'custom' when m['customType'] == 'griphub_job':
        final job = (m['details'] as Map?)?['job'];
        if (job is Map) entries.add(JobEntry(job.cast<String, dynamic>()));
      case 'custom' when m['customType'] == 'griphub_verify':
        final details = m['details'];
        if (details is Map) entries.add(VerifyEntry(details.cast<String, dynamic>()));
    }
  }

  /// The open chat's older turns that a summary replaced: the model no longer gets them, but the chat's file keeps
  /// them, so they can still be read. Empty for a chat never summarized.
  Future<({List<ChatEntry> entries, Map<String, ToolRun> tools})> summarizedTurns() async {
    final messages = await client.call<List>('summarized_messages');
    final entries = <ChatEntry>[];
    final tools = <String, ToolRun>{};
    for (final m in messages.cast<Map>()) {
      addSavedMessage(m.cast<String, dynamic>(), entries, tools);
    }
    return (entries: entries, tools: tools);
  }

  /// The credits of a host cost estimate (`griphubCost`), or null.
  static double? _credits(Object? cost) => cost is Map ? (cost['credits'] as num?)?.toDouble() : null;

  void _applyDelta(Map<String, dynamic> d) {
    final entry = _streaming ??= _lastAssistant();
    if (entry == null) return;
    final index = d['contentIndex'] as int? ?? 0;
    switch (d['type']) {
      case 'text_start':
        entry.block(index, BlockKind.text);
      case 'text_delta':
        entry.block(index, BlockKind.text).buffer.write(d['delta'] ?? '');
      case 'text_end':
        entry.block(index, BlockKind.text).text = d['content'] as String? ?? '';
      case 'thinking_start':
        entry.block(index, BlockKind.thinking);
      case 'thinking_delta':
        entry.block(index, BlockKind.thinking).buffer.write(d['delta'] ?? '');
      case 'thinking_end':
        entry.block(index, BlockKind.thinking).text = d['content'] as String? ?? '';
      case 'toolcall_start':
        entry.block(index, BlockKind.toolCall)
          ..toolCallId = d['id'] as String?
          ..toolName = d['toolName'] as String?;
      case 'toolcall_delta':
        final block = entry.block(index, BlockKind.toolCall);
        block.toolCallId ??= d['id'] as String?;
        block.toolName ??= d['toolName'] as String?;
        block.buffer.write(d['delta'] ?? '');
      case 'toolcall_end':
        final call = (d['toolCall'] as Map?)?.cast<String, dynamic>();
        if (call != null) {
          entry.block(index, BlockKind.toolCall)
            ..toolCallId = call['id'] as String?
            ..toolName = call['name'] as String?
            ..args = (call['arguments'] as Map?)?.cast<String, dynamic>();
        }
    }
  }

  AssistantEntry? _lastAssistant() {
    for (final e in entries.reversed) {
      if (e is AssistantEntry) return e.streaming ? e : null;
    }
    return null;
  }

  void _addNotice(String text, {bool error = false}) {
    entries.add(NoticeEntry(text, error: error));
    transcriptVersion++;
    notifyListeners();
  }

  void _resetTranscript() {
    transcriptVersion++;
    entries.clear();
    tools.clear();
    _streaming = null;
    _pendingAttachments.clear();
    queuedPrompts = const [];
    _queuedAttachments.clear();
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
    final m = s['model'];
    model = m == null ? null : ModelInfo((m as Map).cast<String, dynamic>());
    thinkingLevel = s['thinkingLevel'] as String? ?? 'off';
    thinkingLevels = (s['thinkingLevels'] as List? ?? const ['off']).cast<String>();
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
    if (subagentStore.all.isNotEmpty) unawaited(_syncRunningNotification());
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
    _disposed = true;
    _records?.cancel();
    _records = null;
    _unlockTimer?.cancel();
    bootStatus.dispose();
    _notifyTimer?.cancel();
    authRecords.close();
    switchProblems.close();
    viewFinished.close();
    super.dispose();
  }
}
