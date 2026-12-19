import 'models.dart';
import 'todos.dart';

/// Derives the plan a chat should show from its transcript, caches it between streaming frames,
/// and remembers which earlier plans the user dismissed.
///
/// It reads the transcript and tools through suppliers and keeps the latest current-turn plan on
/// disk so it survives compaction. TranscriptStore owns both collections; the controller remains the
/// single [ChangeNotifier] for now.
class PlanTracker {
  PlanTracker({
    required this.entries,
    required this.tools,
    required this.sessionId,
    required this.notify,
  }) : _store = PlanStore.instance;

  /// Suppliers, not captured lists: a later TranscriptStore may swap the collections on a chat switch.
  final List<ChatEntry> Function() entries;
  final Map<String, ToolRun> Function() tools;

  /// The chat on screen now; a plan is kept per chat so it survives compaction.
  final String? Function() sessionId;
  final void Function() notify;
  final PlanStore _store;

  final _dismissed = <String>{};
  Object? _key;
  TodoState? _todo;

  /// The agent's plan for the chat (see [currentPlan]), worked out once per change rather than on
  /// every rebuild.
  TodoState? get todo {
    final transcript = entries();
    final toolMap = tools();
    final last = transcript.lastOrNull;
    final key = (
      sessionId(),
      transcript.length,
      identityHashCode(last),
      last is AssistantEntry ? (last.streaming, last.blocks.length) : null,
      toolMap.length,
      toolMap.values.where((t) => t.status == ToolStatus.failed).length,
      _dismissed.length,
    );
    if (key == _key) return _todo;
    _key = key;
    _todo = currentPlan(
      transcript,
      tools: toolMap,
      dismissed: _dismissed,
      saved: _store.recall(sessionId()),
    );
    // Kept on disk so the plan outlives compaction.
    if (_todo case final t? when t.currentTurn) _store.remember(sessionId(), t);
    return _todo;
  }

  /// Hides a plan from an earlier turn that no longer applies.
  void dismiss(String id) {
    _dismissed.add(id);
    notify();
  }
}
