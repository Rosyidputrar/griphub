import 'agent_client.dart';
import 'models.dart';
import 'offline_queue.dart';
import 'sent_attachments.dart';

/// Sending a chat message, with or without pictures: the refusal contract, attachments, the vision
/// "ask first" retry, the offline queue and Try again.
///
/// The controller keeps the composer-facing delegates and the vision confirmer; this object owns the
/// send paths so they can be tested without a whole controller.
class ConversationSender {
  ConversationSender({
    required this.call,
    required this.offline,
    required this.sendLocked,
    required this.visionAsk,
    required this.confirmVision,
    required this.addNotice,
    required this.queueAttachments,
    required this.retractAttachments,
    required this.noteQueued,
    required this.whenLocked,
  });

  final Future<Object?> Function(String type, Map<String, dynamic> args) call;
  final OfflineQueue offline;
  final bool Function() sendLocked;
  final VisionAsk? Function(Object? result) visionAsk;
  final Future<bool> Function(VisionAsk ask) confirmVision;
  final void Function(String text, bool error) addNotice;
  final void Function(List<SentAttachment> attachments) queueAttachments;
  final void Function(List<SentAttachment> attachments) retractAttachments;
  final void Function(Object? result, [List<SentAttachment> attachments]) noteQueued;

  /// Another chat is on screen: Try again waits for it instead of running here.
  final void Function() whenLocked;

  /// Sends a chat message. Returns false when the host refuses it (budget, no model, host error): the caller
  /// must then keep the text, because a refused message never reaches the transcript and would otherwise be
  /// lost. With a server agent out of reach the message is kept instead ([OfflineQueue]) and goes once the
  /// link is back; that counts as sent.
  Future<bool> send(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return false;
    if (sendLocked()) return false;
    if (offline.mustWait) return offline.hold(trimmed);
    try {
      noteQueued(await call('prompt', {'text': trimmed}));
      return true;
    } on AgentError catch (e) {
      if (offline.neverSent(e)) return offline.hold(trimmed);
      addNotice(offline.droppedWhileSending(e) ? OfflineQueue.maybeArrived : e.message, true);
      return false;
    }
  }

  /// Sends with images (base64) attached; files are referenced by path in [text].
  /// Same false-on-refusal contract as [send]. [attachments] ride along with the message's echo; queued here
  /// so a cancelled follow-up can drop them.
  Future<bool> sendWith(
    String text, {
    List<Map<String, String>> images = const [],
    List<SentAttachment> attachments = const [],
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty && images.isEmpty) return false;
    // Another chat is on screen while this one works: nothing is sent from it, whatever asked (Fitur 8).
    if (sendLocked()) return false;
    final body = trimmed.isEmpty ? 'See the attached image.' : trimmed;
    if (offline.mustWait) return offline.hold(body, images: images, attachments: attachments);
    queueAttachments(attachments);
    try {
      var r = await call('prompt', {'text': body, 'images': images});
      // "Ask first": a picture for a model that cannot read it waits for a yes before the paid reading.
      if (visionAsk(r) case final ask?) {
        if (!await confirmVision(ask)) {
          retractAttachments(attachments);
          return false;
        }
        r = await call('prompt', {'text': body, 'images': images, 'visionConsent': true});
      }
      noteQueued(r, attachments);
      return true;
    } on AgentError catch (e) {
      retractAttachments(attachments);
      if (offline.neverSent(e)) return offline.hold(body, images: images, attachments: attachments);
      addNotice(offline.droppedWhileSending(e) ? OfflineQueue.maybeArrived : e.message, true);
      return false;
    }
  }

  /// Tries the last failed request again (on the current model, which may have been changed since).
  Future<void> retry() async {
    if (sendLocked()) {
      whenLocked();
      return;
    }
    try {
      final r = await call('retry', const {});
      if (visionAsk(r) case final ask?) {
        if (await confirmVision(ask)) await call('retry', {'visionConsent': true});
      }
    } on AgentError catch (e) {
      addNotice(e.message, true);
    }
  }
}
