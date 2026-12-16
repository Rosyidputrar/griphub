import 'dart:async';

import 'models.dart';
import 'sent_attachments.dart';
import 'transcript_store.dart';

/// Chat switching and the read-only view shown while the open chat works (Fitur 8): looking is never
/// locked, only sending is.
///
/// Owns [viewing], the switch guard, the unseen-finished marks and their streams. The controller
/// keeps the public delegates and supplies the session state and history loading.
class SessionNavigator {
  SessionNavigator({
    required this.call,
    required this.sessionId,
    required this.sessionFile,
    required this.chatTitle,
    required this.busy,
    required this.notify,
    required this.applyState,
    required this.resetTranscript,
    required this.loadHistory,
    required this.abort,
    required this.retry,
    required this.moveDraft,
    required this.refreshProjects,
    required this.setSessionName,
    required this.stopTimeout,
    this.unlockDelay = const Duration(milliseconds: 400),
  });

  /// Sends one host command. A function, not the whole client, so the navigator is testable.
  final Future<Object?> Function(String type, Map<String, dynamic> args) call;

  final String? Function() sessionId;
  final String? Function() sessionFile;
  final String Function() chatTitle;
  final bool Function() busy;
  final void Function() notify;

  /// Applies the host's session state (the controller's `_applyState`).
  final void Function(Map<String, dynamic> state) applyState;

  /// Clears the transcript for a new chat.
  final void Function() resetTranscript;

  final Future<void> Function() loadHistory;
  final Future<void> Function() abort;
  final Future<void> Function() retry;

  /// Moves a draft kept under a read-only "new chat" key to the new chat's id.
  final void Function(String from, String? to) moveDraft;

  final Future<void> Function() refreshProjects;
  final void Function(String name) setSessionName;
  final Duration Function() stopTimeout;

  /// How long after the turn ends the read-only chat opens for real (a queued follow-up may start at once).
  final Duration unlockDelay;

  /// Another chat shown read-only while the open chat (the one at work) works; null when the open chat is shown.
  ChatView? viewing;

  /// Chats whose turn ended while the user looked elsewhere: the chat list marks them until opened.
  final finishedUnseen = <String>{};

  /// Says "`chat` is done" when the chat at work ends while another is on screen.
  final viewFinished = StreamController<String>.broadcast();

  /// Sending is locked: another chat is on screen while this one works.
  bool get sendLocked => viewing != null;

  /// Where a chat switch is going while one runs: the chat's path, or `new:<folder>` for a new chat.
  String? switchingTo;

  /// The switch waits for the running turn to stop (the user chose Stop and switch).
  bool stoppingToSwitch = false;

  /// Why a switch did not happen, for the user (English; the app translates it).
  final switchProblems = StreamController<String>.broadcast();

  /// Asks the user whether to stop the running turn to switch chats; set by the home shell.
  Future<bool> Function()? confirmStopToSwitch;

  Timer? _unlockTimer;
  bool _disposed = false;

  /// Notifies the controller, unless it is already gone.
  void _notify() {
    if (!_disposed) notify();
  }

  void _problem(String message) {
    if (!_disposed && !switchProblems.isClosed) switchProblems.add(message);
  }

  void _finished(String title) {
    if (!_disposed && !viewFinished.isClosed) viewFinished.add(title);
  }

  /// Shows [path] read-only, or the open chat again when it is the open one.
  Future<void> _view(String path) async {
    if (path == sessionFile()) return leaveView();
    final v = ChatView.chat(path);
    viewing = v;
    _notify();
    try {
      final r = (await call('session_read', {'path': path}) as Map).cast<String, dynamic>();
      v
        ..sessionId = r['sessionId'] as String?
        ..name = r['sessionName'] as String?
        ..isChat = r['chatMode'] == 'chat';
      final sid = v.sessionId;
      var ordinal = 0;
      for (final m in (r['messages'] as List? ?? const []).cast<Map>()) {
        final msg = m.cast<String, dynamic>();
        TranscriptStore.addSavedMessage(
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
    if (identical(viewing, v)) _notify();
  }

  /// Back to the open chat (the one at work), as it is now.
  void leaveView() {
    if (viewing == null) return;
    viewing = null;
    _notify();
  }

  /// The open chat's turn ended while another chat was on screen: that chat opens for real now (the agent
  /// is free), and its composer works. Waits a moment first: a queued follow-up starts the next turn at once.
  void unlockViewSoon() {
    final chat = sessionFile();
    final title = chatTitle();
    _unlockTimer?.cancel();
    _unlockTimer = Timer(unlockDelay, () async {
      if (_disposed) return;
      final v = viewing;
      if (v == null || busy()) return;
      if (chat != null) finishedUnseen.add(chat);
      _finished(title);
      try {
        if (v.isNew) {
          // What the waiting chat was given (a share, a selection, a quick start) comes along into the real one.
          await _newSession(dir: v.newDir, chat: v.newChatMode, draftFrom: v.key);
        } else if (await openSession(v.path!) && v.retryWhenFree && viewing == null) {
          await retry();
        }
      } catch (e) {
        _problem('$e');
      }
      if (identical(viewing, v)) viewing = null;
      _notify();
    });
  }

  /// Whether a chat switch may go ahead: always when idle; while the agent works only if the user agrees to
  /// stop it, then once it has stopped.
  Future<bool> readyToSwitch() async {
    if (!busy()) return true;
    final ask = confirmStopToSwitch;
    if (ask == null || !await ask()) return false;
    stoppingToSwitch = true;
    _notify();
    try {
      await abort();
      // The turn ends on the host's agent_settled; wait for it, in steps, up to the timeout.
      const step = Duration(milliseconds: 100);
      for (var waited = Duration.zero; busy() && waited < stopTimeout(); waited += step) {
        await Future<void>.delayed(step);
      }
    } catch (_) {
      // The abort itself failed (the link dropped): the turn is still running, which is said below.
    } finally {
      stoppingToSwitch = false;
      _notify();
    }
    if (busy()) _problem('The agent did not stop in time. Try again in a moment.');
    return !busy();
  }

  /// The [switchingTo] key of a new chat in [dir], or of a new plain conversation when [chat].
  static String newChatKey(String? dir, {bool chat = false}) => chat ? 'new-chat:' : 'new:${dir ?? ''}';

  /// Runs one switch to [target]; false when another is already running or the user kept the running turn.
  Future<bool> switchTo(String target, Future<void> Function() go) async {
    if (switchingTo != null) return false;
    switchingTo = target;
    _notify();
    try {
      if (!await readyToSwitch()) return false;
      await go();
      return true;
    } finally {
      switchingTo = null;
      _notify();
    }
  }

  /// Starts a session, in [dir] when given (a project folder), else the workspace. With [chat], a plain
  /// conversation instead (agent/src/chatmode.ts): the host gives it its own folder. False when the user kept
  /// the running turn instead, or another switch is still under way.
  Future<bool> newSession({String? dir, bool chat = false}) async {
    // The agent works in the open chat: the new chat waits, read-only, and starts once it is free.
    if (busy()) {
      viewing = ChatView.newChat(newDir: dir, newChatMode: chat);
      _notify();
      return true;
    }
    return _newSession(dir: dir, chat: chat);
  }

  Future<bool> _newSession({String? dir, bool chat = false, String? draftFrom}) =>
      switchTo(newChatKey(dir, chat: chat), () async {
        viewing = null;
        applyState(
          (await call('new_session', chat ? {'chatMode': 'chat'} : {'cwd': ?dir}) as Map).cast<String, dynamic>(),
        );
        if (draftFrom != null) moveDraft(draftFrom, sessionId());
        resetTranscript();
      });

  /// Opens another chat. False when the user kept the running turn instead, or another switch is still under way.
  Future<bool> openSession(String path) async {
    finishedUnseen.remove(path);
    if (path == sessionFile() && switchingTo == null) {
      leaveView();
      return true;
    }
    // The agent works in the open chat: show this one read-only, without a question and without stopping anything.
    if (busy()) {
      await _view(path);
      return true;
    }
    return switchTo(path, () async {
      applyState((await call('open_session', {'path': path}) as Map).cast<String, dynamic>());
      await loadHistory();
      viewing = null;
    });
  }

  Future<void> renameSession(String path, String name) async {
    await call('rename_session', {'path': path, 'name': name});
    if (path == sessionFile()) setSessionName(name);
    _notify();
  }

  /// Deletes chats. If the open chat is among them, a fresh chat in the same folder takes its place.
  Future<int> deleteSessions(List<String> paths) async {
    final r = (await call('delete_sessions', {'paths': paths}) as Map).cast<String, dynamic>();
    await _afterSwitch(r);
    return r['deleted'] as int? ?? 0;
  }

  /// What deleting a project would lose (uncommitted work, unpushed commits, chats) and what blocks it.
  Future<ProjectDeleteCheck> projectDeleteCheck(String path) async =>
      ProjectDeleteCheck((await call('project_delete_check', {'path': path}) as Map).cast<String, dynamic>());

  /// Deletes a workspace project folder, and its chats when [deleteChats]. Returns how many chats went.
  Future<int> deleteProject(String path, {required bool deleteChats}) async {
    final r = (await call('delete_project', {'path': path, 'deleteChats': deleteChats}) as Map).cast<String, dynamic>();
    await _afterSwitch(r);
    await refreshProjects();
    return r['deletedChats'] as int? ?? 0;
  }

  /// Applies host state after a delete; the transcript reloads when the open chat was replaced.
  Future<void> _afterSwitch(Map<String, dynamic> state) async {
    final before = sessionId();
    applyState(state);
    if (sessionId() != before) await loadHistory();
    _notify();
  }

  Future<List<SessionSummary>> listSessions() async {
    final list = await call('sessions', const {}) as List;
    final out = list.map((e) => SessionSummary((e as Map).cast<String, dynamic>())).toList()
      ..sort((a, b) => b.modified.compareTo(a.modified));
    return out;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _unlockTimer?.cancel();
    viewFinished.close();
    switchProblems.close();
  }
}
