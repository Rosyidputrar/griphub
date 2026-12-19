import 'models.dart';
import 'transcript_store.dart';

/// Loading the open chat's history: the messages, the queue still waiting, routing and memory
/// decisions, plus the later entry-id fill and the summarized turns a summary replaced.
class ChatHistory {
  ChatHistory({
    required this.call,
    required this.transcript,
    required this.sessionId,
    required this.resetTranscript,
    required this.applyQueue,
    required this.loadRoutingLog,
    required this.loadMemoryDecisions,
    required this.notify,
  });

  final Future<Object?> Function(String type, Map<String, dynamic> args) call;
  final TranscriptStore transcript;
  final String? Function() sessionId;
  final void Function() resetTranscript;
  final void Function(Map<String, dynamic> record) applyQueue;

  /// Each loader checks [stale] after its host call and before it writes into the open session, so a chat switch or
  /// reset during the call cannot have the old chat's answer land in the new one.
  final Future<void> Function(bool Function() stale) loadRoutingLog;
  final Future<void> Function(bool Function() stale) loadMemoryDecisions;
  final void Function() notify;

  /// Bumped by every [load]: the latest one started is the one whose answer is shown. The host answers in order, so an
  /// earlier load can arrive first with the chat as it was before (say) an edit, and must not win over the later one.
  int _loads = 0;

  Future<void> load() async {
    final sid = sessionId();
    final load = ++_loads;
    final before = transcript.generation;
    final messages = await call('messages', const {}) as List;
    // The session changed, a later load was started, or something else replaced the transcript, while the host was
    // answering.
    if (sessionId() != sid || load != _loads || transcript.generation != before) return;
    resetTranscript();
    final generation = transcript.generation;
    bool stale() => sessionId() != sid || load != _loads || transcript.generation != generation;
    var added = 0;
    for (final m in messages.cast<Map>()) {
      if (stale()) return;
      transcript.addMessage(m.cast<String, dynamic>(), fromHistory: true);
      // Home is already on screen: let a long chat land in pieces instead of one blocking loop (PERF-06). Another load
      // or a chat switch can run in these yields; if it reset the transcript, this load must not add to it any more.
      if (++added % 120 == 0) {
        await Future<void>.delayed(Duration.zero);
        if (stale()) return;
      }
    }
    // Follow-ups still waiting (after a reconnect, or the app came back).
    try {
      final q = await call('prompt_queue', const {});
      if (stale()) return;
      if (q is List) applyQueue({'items': q});
    } catch (_) {}
    await loadRoutingLog(stale);
    if (stale()) return;
    await loadMemoryDecisions(stale);
    if (stale()) return;
    notify();
  }

  /// Fills in the entry id of a user message heard live (the host's echo carries one only when history is read), so a
  /// rewind or fork names the turn itself. Skipped when the session changed, the transcript was reset/
  /// replaced meanwhile, the user count differs, or the host is older.
  Future<void> fillEntryIds() async {
    final users = transcript.entries.whereType<UserEntry>().toList();
    if (users.isEmpty || users.every((e) => (e.entryId ?? '').isNotEmpty)) return;
    final sid = sessionId();
    final generation = transcript.generation;
    try {
      final ids = (await call('user_entry_ids', const {}) as List).cast<String>();
      if (sid != sessionId() || generation != transcript.generation || ids.length != users.length) return;
      for (var i = 0; i < users.length; i++) {
        if ((users[i].entryId ?? '').isEmpty) users[i].entryId = ids[i];
      }
      notify();
    } catch (_) {
      // An older host: the message stays on the ordinal fallback.
    }
  }

  /// The open chat's older turns that a summary replaced: the model no longer gets them, but the chat's file keeps
  /// them, so they can still be read. Empty for a chat never summarized.
  Future<({List<ChatEntry> entries, Map<String, ToolRun> tools})> summarizedTurns() async {
    final messages = await call('summarized_messages', const {}) as List;
    final entries = <ChatEntry>[];
    final tools = <String, ToolRun>{};
    for (final m in messages.cast<Map>()) {
      TranscriptStore.addSavedMessage(m.cast<String, dynamic>(), entries, tools);
    }
    return (entries: entries, tools: tools);
  }
}
