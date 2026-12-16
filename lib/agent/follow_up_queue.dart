import 'agent_client.dart';
import 'models.dart';
import 'sent_attachments.dart';

/// The follow-ups typed while the agent works: the host's queue, mirrored for the dimmed bubbles.
///
/// Owns the list, the per-chat filter, the attachment side table and cancelling. The controller
/// keeps the delegates and the event route; this object is a plain store.
class FollowUpQueue {
  FollowUpQueue({
    required this.call,
    required this.sessionId,
    required this.notify,
    required this.retractAttachments,
    required this.addNotice,
  });

  /// Sends one host command. A function, not the whole client, so the queue is testable.
  final Future<Object?> Function(String type, Map<String, dynamic> args) call;

  /// The open chat now; a queue record for another chat is ignored.
  final String? Function() sessionId;

  final void Function() notify;

  /// Drops the files of a cancelled follow-up that never rode a message.
  final void Function(List<SentAttachment> attachments) retractAttachments;

  /// Says why a follow-up could not be cancelled (it was already delivered).
  final void Function(String text) addNotice;

  /// Messages waiting for the turn's boundary, oldest first.
  List<QueuedPrompt> queuedPrompts = const [];

  /// Attachments of each waiting follow-up, by queue id, so cancelling drops them too.
  final _attachments = <String, List<SentAttachment>>{};

  /// Remembers the host's queue for the open chat, and forgets attachments of entries that left it.
  void apply(Map<String, dynamic> record) {
    final sid = record['sessionId'] as String?;
    if (sid != null && sessionId() != null && sid != sessionId()) return;
    queuedPrompts = [for (final i in (record['items'] as List? ?? const []).whereType<Map>()) QueuedPrompt(i.cast())];
    final live = {for (final q in queuedPrompts) q.id};
    _attachments.removeWhere((id, _) => !live.contains(id));
    notify();
  }

  /// Reads the queue id from a prompt's answer and keeps its attachments until it is sent or cancelled.
  void noteQueued(Object? result, [List<SentAttachment> attachments = const []]) {
    final id = result is Map ? result['queued'] as String? : null;
    rememberQueued(id, attachments);
  }

  void rememberQueued(String? id, List<SentAttachment> attachments) {
    if (id != null && attachments.isNotEmpty) _attachments[id] = attachments;
  }

  /// Cancels one waiting follow-up; the others keep their order. Returns its text (for "Edit"),
  /// or null when it had already been sent.
  Future<String?> cancel(String id) async {
    final q = queuedPrompts.where((q) => q.id == id).firstOrNull;
    if (q == null) return null;
    // Gone from the screen at once; the host confirms with a prompt_queue record.
    queuedPrompts = queuedPrompts.where((x) => x.id != id).toList();
    notify();
    try {
      await call('prompt_queue_remove', {'queueId': id});
      final files = _attachments.remove(id);
      if (files != null) retractAttachments(files);
      return q.text;
    } on AgentError catch (e) {
      // Already delivered: it is in the chat now.
      addNotice(e.message);
      return null;
    }
  }

  /// The transcript was reset (switch, rewind, fork): the old chat's queue and attachments are gone.
  void reset() {
    queuedPrompts = const [];
    _attachments.clear();
  }
}
