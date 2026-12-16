import 'clock.dart';
import 'features.dart';
import 'subagent_notifications_coordinator.dart';
import 'subagents.dart';

/// The live subagents: mirroring the host's list, restoring approvals after a reconnect, and the
/// stop/queue/approval commands. The notification decisions stay in [SubagentNotifications].
class SubagentCoordinator {
  SubagentCoordinator({
    required this.call,
    required this.store,
    required this.notifications,
    required this.features,
    required this.sessionId,
    required this.sessionFile,
    required this.notify,
  });

  final Future<Object?> Function(String type, Map<String, dynamic> args) call;
  final SubagentStore store;
  final SubagentNotifications notifications;
  final Features features;
  final String? Function() sessionId;
  final String? Function() sessionFile;
  final void Function() notify;

  /// Why a subagent the app saw at work is gone from the host.
  static const lost = "Lost: the server's agent was restarted while this subagent was at work.";

  /// Subagents of the open chat, oldest first.
  List<SubagentState> get forCurrent => store.forParent(file: sessionFile(), id: sessionId());

  /// Active subagents of other chats (for the cross-chat banner).
  List<SubagentState> get elsewhere => store.runningElsewhere(file: sessionFile(), id: sessionId());

  /// Re-reads the host's live subagents (after a reconnect or restart of the app side).
  Future<void> refresh() async {
    final list = await call('subagent_list', const {}) as List;
    final known = <String>{};
    for (final r in list.whereType<Map>()) {
      final rec = r.cast<String, dynamic>();
      known.add(rec['id'] as String? ?? '');
      store.applyRecord({'type': 'subagent_started', 'subagent': rec});
      if (rec['status'] != 'queued' &&
          rec['status'] != 'running' &&
          rec['status'] != 'waiting_approval' &&
          rec['status'] != 'stopping') {
        store.applyRecord({'type': 'subagent_finished', 'subagent': rec});
      }
    }
    // One the app saw at work that the host no longer has went with a host that was restarted (the host keeps its
    // subagents in memory only). Shown as lost, as a lost background job is: never "running" for good.
    for (final s in store.all) {
      if (!s.isActive || known.contains(s.id)) continue;
      store.applyRecord({
        'type': 'subagent_finished',
        'subagent': {'id': s.id, 'status': 'failed', 'error': lost, 'finishedAt': clock().millisecondsSinceEpoch},
      });
    }
    notify();
  }

  /// Shows again what still waits for an answer, chat and subagents alike (`approvals_pending`), and forgets cards the
  /// host no longer waits on.
  Future<void> restoreApprovals() async {
    final pending = (await call('approvals_pending', const {}) as List)
        .whereType<Map>()
        .map((m) => m.cast<String, dynamic>())
        .toList();
    features.replaceApprovals(pending);
    final waiting = {
      for (final r in pending.where((r) => r['type'] == 'subagent_approval_request')) r['subagentId'] as String?: r,
    };
    for (final s in store.all) {
      final r = waiting[s.id];
      if (r != null) {
        store.applyRecord(r);
      } else if (s.approval != null) {
        store.applyRecord({
          'type': 'subagent_approval_dismiss',
          'subagentId': s.id,
          'approvalId': s.approval!.approvalId,
        });
      }
    }
    notify();
  }

  /// Stops a subagent gracefully ([force] aborts it immediately instead).
  Future<void> stop(String id, {bool force = false}) => call('subagent_stop', {'subagentId': id, 'force': force});

  /// Queues a message for a running subagent; it is sent at the next safe boundary.
  Future<void> queueMessage(String id, String text) => call('subagent_queue', {'subagentId': id, 'text': text});

  Future<void> removeQueuedMessage(String id, String queueId) =>
      call('subagent_queue_remove', {'subagentId': id, 'queueId': queueId});

  Future<void> moveQueuedMessage(String id, String queueId, String direction) =>
      call('subagent_queue_move', {'subagentId': id, 'queueId': queueId, 'direction': direction});

  /// Answers a subagent's approval request; [always] also allows the same action ([key]) for the rest of this app run,
  /// like the chat's approvals.
  Future<void> replyApproval(String id, String approvalId, bool allow, {bool always = false, String? key}) => call(
    'subagent_approval_reply',
    {'subagentId': id, 'approvalId': approvalId, 'allow': allow, 'always': always, 'key': ?key},
  );

  /// The running notification follows the active subagents nobody is looking at.
  Future<void> syncRunning() => notifications.syncRunning();
}
