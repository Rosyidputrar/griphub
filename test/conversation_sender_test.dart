// ARS-03 phase 11: sending, attachments, vision consent, offline hold and retry without a controller.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_client.dart';
import 'package:griphub_agent/agent/conversation_sender.dart';
import 'package:griphub_agent/agent/drafts.dart';
import 'package:griphub_agent/agent/models.dart';
import 'package:griphub_agent/agent/offline_queue.dart';
import 'package:griphub_agent/agent/sent_attachments.dart';

class _Transport implements OfflineTransport {
  bool remote = false;
  bool up = true;

  @override
  bool get isRemote => remote;

  @override
  bool get connected => up;

  @override
  Future<Object?> prompt(String text, {List<Map<String, String>> images = const []}) async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late String oldRoot;
  late _Transport transport;
  late OfflineQueue offline;
  late ConversationSender sender;
  late List<Map<String, dynamic>> calls;
  late List<(String, bool)> notices;
  late List<List<SentAttachment>> queued;
  late List<List<SentAttachment>> retracted;
  late List<Object?> noted;
  late bool locked;
  late int lockedHook;

  SentAttachment file(String name) => (path: '/tmp/$name', name: name, mime: null, size: 1);

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('gh-sender-');
    oldRoot = Drafts.root;
    Drafts.root = tmp.path;
    transport = _Transport();
    offline = OfflineQueue(
      transport: transport,
      sessionId: () => 's',
      notify: () {},
      queueAttachments: (_) {},
      noteQueued: (_, _) {},
      retractAttachments: (_) {},
    );
    calls = [];
    notices = [];
    queued = [];
    retracted = [];
    noted = [];
    locked = false;
    lockedHook = 0;
    sender = ConversationSender(
      call: (type, args) async {
        calls.add({'type': type, ...args});
        return switch (type) {
          'prompt' when calls.length == 1 => {'queued': 'q1'},
          _ => const {},
        };
      },
      offline: offline,
      sendLocked: () => locked,
      visionAsk: (r) =>
          r is Map && r['visionConsent'] is Map ? VisionAsk((r['visionConsent'] as Map).cast<String, dynamic>()) : null,
      confirmVision: (ask) async => ask.model == 'yes',
      addNotice: (text, error) => notices.add((text, error)),
      queueAttachments: queued.add,
      retractAttachments: retracted.add,
      noteQueued: (result, [attachments = const []]) => noted.add(result),
      whenLocked: () => lockedHook++,
    );
  });

  tearDown(() {
    Drafts.root = oldRoot;
    tmp.deleteSync(recursive: true);
  });

  test('send trims, asks the host and remembers the queued id', () async {
    expect(await sender.send('  hello  '), isTrue);
    expect(calls.single, {'type': 'prompt', 'text': 'hello'});
    expect(noted.single, {'queued': 'q1'});
  });

  test('send refuses empty text and a locked composer without calling the host', () async {
    expect(await sender.send('   '), isFalse);
    locked = true;
    expect(await sender.send('hello'), isFalse);
    expect(calls, isEmpty);
  });

  test('send keeps a message for an offline server and shows a real refusal', () async {
    transport
      ..remote = true
      ..up = false;
    expect(await sender.send('later'), isTrue);
    expect(offline.prompts.single.text, 'later');
    expect(calls, isEmpty);

    transport.up = true;
    // The held message would make the next send wait too; this case is about a fresh, reachable queue.
    final fresh = OfflineQueue(
      transport: transport,
      sessionId: () => 's',
      notify: () {},
      queueAttachments: (_) {},
      noteQueued: (_, _) {},
      retractAttachments: (_) {},
    );
    sender = ConversationSender(
      call: (type, args) async => throw AgentError('No model selected.'),
      offline: fresh,
      sendLocked: () => false,
      visionAsk: (_) => null,
      confirmVision: (_) async => false,
      addNotice: (text, error) => notices.add((text, error)),
      queueAttachments: queued.add,
      retractAttachments: retracted.add,
      noteQueued: (result, [attachments = const []]) => noted.add(result),
      whenLocked: () => lockedHook++,
    );
    expect(await sender.send('now'), isFalse);
    expect(notices.single, ('No model selected.', true));
  });

  test('sendWith asks before a paid vision read and drops the attachments when refused', () async {
    final files = [file('a.txt')];
    sender = ConversationSender(
      call: (type, args) async {
        calls.add({'type': type, ...args});
        return {
          'visionConsent': {'model': 'no', 'modelName': 'No'},
        };
      },
      offline: offline,
      sendLocked: () => false,
      visionAsk: (r) =>
          r is Map && r['visionConsent'] is Map ? VisionAsk((r['visionConsent'] as Map).cast<String, dynamic>()) : null,
      confirmVision: (ask) async => ask.model == 'yes',
      addNotice: (text, error) => notices.add((text, error)),
      queueAttachments: queued.add,
      retractAttachments: retracted.add,
      noteQueued: (result, [attachments = const []]) => noted.add(result),
      whenLocked: () => lockedHook++,
    );

    expect(
      await sender.sendWith(
        'see this',
        images: const [
          {'data': 'x', 'mimeType': 'image/png'},
        ],
        attachments: files,
      ),
      isFalse,
    );
    expect(queued, [files]);
    expect(retracted, [files], reason: 'a refused vision read never sends its files');
    expect(calls, hasLength(1), reason: 'the second prompt needs consent');
  });

  test('sendWith sends again with consent, then notes the queue and its attachments', () async {
    final files = [file('a.txt')];
    sender = ConversationSender(
      call: (type, args) async {
        calls.add({'type': type, ...args});
        return calls.length == 1
            ? {
                'visionConsent': {'model': 'yes', 'modelName': 'Yes'},
              }
            : {'queued': 'q1'};
      },
      offline: offline,
      sendLocked: () => false,
      visionAsk: (r) =>
          r is Map && r['visionConsent'] is Map ? VisionAsk((r['visionConsent'] as Map).cast<String, dynamic>()) : null,
      confirmVision: (ask) async => ask.model == 'yes',
      addNotice: (text, error) => notices.add((text, error)),
      queueAttachments: queued.add,
      retractAttachments: retracted.add,
      noteQueued: (result, [attachments = const []]) => noted.add(result),
      whenLocked: () => lockedHook++,
    );

    expect(
      await sender.sendWith(
        'see this',
        images: const [
          {'data': 'x', 'mimeType': 'image/png'},
        ],
        attachments: files,
      ),
      isTrue,
    );
    expect(calls, hasLength(2));
    expect(calls.last['visionConsent'], isTrue);
    expect(queued, [files]);
    expect(retracted, isEmpty);
    expect(noted.single, {'queued': 'q1'});
  });

  test('retry waits for the read-only chat and asks consent before the paid retry', () async {
    locked = true;
    await sender.retry();
    expect(lockedHook, 1);
    expect(calls, isEmpty);

    locked = false;
    sender = ConversationSender(
      call: (type, args) async {
        calls.add({'type': type, ...args});
        return calls.length == 1
            ? {
                'visionConsent': {'model': 'yes'},
              }
            : const {};
      },
      offline: offline,
      sendLocked: () => false,
      visionAsk: (r) =>
          r is Map && r['visionConsent'] is Map ? VisionAsk((r['visionConsent'] as Map).cast<String, dynamic>()) : null,
      confirmVision: (ask) async => ask.model == 'yes',
      addNotice: (text, error) => notices.add((text, error)),
      queueAttachments: queued.add,
      retractAttachments: retracted.add,
      noteQueued: (result, [attachments = const []]) => noted.add(result),
      whenLocked: () => lockedHook++,
    );
    await sender.retry();
    expect(calls.first, {'type': 'retry'});
    expect(calls.last, {'type': 'retry', 'visionConsent': true});
  });

  test('retry reports a host error with the error flag', () async {
    sender = ConversationSender(
      call: (type, args) async => throw AgentError('Nothing to try again.'),
      offline: offline,
      sendLocked: () => false,
      visionAsk: (_) => null,
      confirmVision: (_) async => false,
      addNotice: (text, error) => notices.add((text, error)),
      queueAttachments: queued.add,
      retractAttachments: retracted.add,
      noteQueued: (result, [attachments = const []]) => noted.add(result),
      whenLocked: () => lockedHook++,
    );
    await sender.retry();
    expect(notices.single, ('Nothing to try again.', true));
  });
}
