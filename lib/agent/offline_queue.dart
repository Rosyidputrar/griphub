import 'agent_client.dart';
import 'clock.dart';
import 'offline_prompts.dart';
import 'sent_attachments.dart';

/// What the queue needs from the link: whether it is a server link, whether it is up, and how to
/// send one prompt. Narrow on purpose, so the queue can be exercised without a whole AgentClient.
abstract interface class OfflineTransport {
  bool get isRemote;
  bool get connected;
  Future<Object?> prompt(String text, {List<Map<String, String>> images});
}

/// Binds [OfflineTransport] to the real [AgentClient].
class AgentClientOfflineTransport implements OfflineTransport {
  AgentClientOfflineTransport(this.client);
  final AgentClient client;

  @override
  bool get isRemote => client.isRemote;

  @override
  bool get connected => client.connection.value.connected;

  @override
  Future<Object?> prompt(String text, {List<Map<String, String>> images = const []}) =>
      client.call<Object?>('prompt', {'text': text, if (images.isNotEmpty) 'images': images});
}

/// The queue of messages typed while a server agent was out of reach.
///
/// Owns the order, the per-chat filtering, the refusal classification and the persistence.
/// [flush] sends them once the link is back; one the host refuses stops the queue until the
/// user retries or drops it, so nothing typed after it overtakes it.
class OfflineQueue {
  OfflineQueue({
    required this.transport,
    required this.sessionId,
    required this.notify,
    required this.queueAttachments,
    required this.noteQueued,
    required this.retractAttachments,
    OfflinePromptStore? store,
  }) : _store = store ?? OfflinePromptStore.instance;

  final OfflineTransport transport;

  /// The chat on screen now; a prompt kept for another chat waits for that chat.
  final String? Function() sessionId;

  final void Function() notify;
  final void Function(List<SentAttachment> attachments) queueAttachments;
  final void Function(String? queueId, List<SentAttachment> attachments) noteQueued;
  final void Function(List<SentAttachment> attachments) retractAttachments;
  final OfflinePromptStore _store;

  List<OfflinePrompt> _prompts = const [];
  int _ids = 0;
  bool _flushing = false;

  /// Waiting messages, oldest first, every chat's. Mutable like the old public field: callers in
  /// this repo only read it, but the controller's API is unchanged.
  List<OfflinePrompt> get prompts => _prompts;

  /// The open chat's waiting messages (and any kept before chats were known).
  List<OfflinePrompt> get forCurrent => [
    for (final p in _prompts)
      if (p.session == null || p.session == sessionId()) p,
  ];

  bool get linkDown => transport.isRemote && !transport.connected;

  /// A new message waits too while the server is away, and while this chat already has messages
  /// waiting: it must not overtake them.
  bool get mustWait => transport.isRemote && (linkDown || forCurrent.isNotEmpty);

  /// The message surely never reached the host: refused before sending, or not written to the
  /// link. Safe to keep and send again.
  bool neverSent(AgentError e) => transport.isRemote && (e.code == 'offline' || e.code == 'not_sent');

  /// The link dropped while the message was on its way: the host may have it and be working on
  /// it. Sending it again by itself could run the task twice, so the user decides once the chat
  /// is back.
  bool droppedWhileSending(AgentError e) => transport.isRemote && e.code == 'connection_lost';

  static const maybeArrived =
      'The connection dropped while the message was being sent. Once it is back, check whether it '
      'arrived before sending it again.';

  /// Loads what the last run could not send.
  void load() => _prompts = _store.load();

  /// Adopts [prompts] by reference, without persisting or notifying (the old field assignment did
  /// the same); the controller's test seam.
  void replaceAll(List<OfflinePrompt> prompts) => _prompts = prompts;

  /// Keeps a message for later; returns true, as the composer clears.
  bool hold(
    String text, {
    List<Map<String, String>> images = const [],
    List<SentAttachment> attachments = const [],
  }) {
    _prompts = [
      ..._prompts,
      OfflinePrompt(
        id: 'off-${clock().microsecondsSinceEpoch}-${_ids++}',
        text: text,
        images: images,
        attachments: attachments,
        session: sessionId(),
      ),
    ];
    _store.save(_prompts);
    notify();
    return true;
  }

  /// Sends the open chat's waiting messages in order, once the server is reachable. The link
  /// dropping again leaves the rest waiting; a message the host refuses stops there, marked with
  /// why, so nothing typed after it overtakes it.
  Future<void> flush() async {
    if (_flushing || linkDown || forCurrent.isEmpty) return;
    _flushing = true;
    try {
      for (final p in forCurrent) {
        if (p.error != null) break;
        queueAttachments(p.attachments);
        try {
          final r = await transport.prompt(p.text, images: p.images);
          final queueId = r is Map ? r['queued'] as String? : null;
          noteQueued(queueId, p.attachments);
          _prompts = [
            for (final o in _prompts)
              if (o.id != p.id) o,
          ];
        } on AgentError catch (e) {
          retractAttachments(p.attachments);
          // Never sent: it waits for the next time the link is back. Anything else waits for the
          // user: refused by the host, or lost on the way (it may have arrived, and sending it
          // again could run it twice).
          if (!neverSent(e)) p.error = droppedWhileSending(e) ? maybeArrived : e.message;
          break;
        } finally {
          _store.save(_prompts);
          notify();
        }
      }
    } finally {
      _flushing = false;
    }
  }

  /// Tries a refused waiting message again (after topping up, choosing a model, ...).
  Future<void> retry(String id) async {
    for (final p in _prompts) {
      if (p.id == id) p.error = null;
    }
    notify();
    await flush();
  }

  /// Drops a waiting message; returns it, so its text can go back to the composer.
  OfflinePrompt? drop(String id) {
    final p = _prompts.where((o) => o.id == id).firstOrNull;
    if (p == null) return null;
    _prompts = [
      for (final o in _prompts)
        if (o.id != id) o,
    ];
    _store.save(_prompts);
    notify();
    return p;
  }
}
