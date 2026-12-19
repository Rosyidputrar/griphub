import 'agent_client.dart';

/// Rewinding the chat: editing a user message and forking before one. One rewind at a time, so two
/// taps cannot run on top of each other.
class ChatRewind {
  ChatRewind({
    required this.call,
    required this.switching,
    required this.switchTo,
    required this.applyState,
    required this.loadHistory,
    required this.notify,
  });

  final Future<Object?> Function(String type, Map<String, dynamic> args) call;
  final bool Function() switching;
  final Future<bool> Function(String target, Future<void> Function() go) switchTo;
  final void Function(Map<String, dynamic> state) applyState;
  final Future<void> Function() loadHistory;
  final void Function() notify;

  /// The host refuses to switch chats mid-turn with this message (host.ts BUSY_SWITCH).
  static const busySwitchError = 'The agent is still working in this chat. Stop it before switching chats.';

  /// The message an edit or fork is working on (its entry id, or `''` for a fork of the whole chat), while one runs.
  /// The chat dims that message and shows a spinner on it; another edit or fork waits for this one.
  String? rewinding;

  /// Runs one edit or fork at a time. Throws [AgentError] when one is already running.
  Future<String> _run(String? entryId, Future<String> Function() go) async {
    if (rewinding != null || switching()) throw AgentError('Wait for the chat to finish updating.');
    rewinding = entryId ?? '';
    notify();
    try {
      return await go();
    } finally {
      rewinding = null;
      notify();
    }
  }

  /// Rewinds to just before a user message; returns its text for editing.
  Future<String> edit(String entryId) => _run(entryId, () async {
    final r = (await call('edit_message', {'entryId': entryId}) as Map).cast<String, dynamic>();
    await loadHistory();
    return r['text'] as String? ?? '';
  });

  /// Copies this chat into a new one, rewound to just before [entryId].
  Future<String> fork(String? entryId) => _run(entryId, () async {
    String text = '';
    final switched = await switchTo('fork:${entryId ?? ''}', () async {
      final r = (await call('fork_session', {'entryId': ?entryId}) as Map).cast<String, dynamic>();
      applyState(r);
      await loadHistory();
      text = r['text'] as String? ?? '';
    });
    if (!switched) throw AgentError(busySwitchError);
    return text;
  });
}
