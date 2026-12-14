import 'models.dart';
import 'todos.dart';

/// Derives the plan a chat should show from its transcript, caches it between streaming frames,
/// and remembers which earlier plans the user dismissed.
///
/// It only reads the transcript and tool map; the controller still owns both and remains the
/// single [ChangeNotifier] for now.
class PlanTracker {
  PlanTracker({
    required this.entries,
    required this.tools,
    required this.sessionId,
    required this.notify,
    PlanStore? store,
  }) : _store = store ?? PlanStore.instance;

  final List<ChatEntry> entries;
  final Map<String, ToolRun> tools;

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
    final last = entries.lastOrNull;
    final key = (
      sessionId(),
      entries.length,
      identityHashCode(last),
      last is AssistantEntry ? (last.streaming, last.blocks.length) : null,
      tools.length,
      tools.values.where((t) => t.status == ToolStatus.failed).length,
      _dismissed.length,
    );
    if (key == _key) return _todo;
    _key = key;
    _todo = currentPlan(
      entries,
      tools: tools,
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
