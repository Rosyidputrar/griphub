// The queue is its own object (ARS-03), not a set of fields on AgentController. These pin its
// ownership of order, per-chat filtering, persistence, flush/refusal/retry and the attachment
// callbacks without booting a controller or an AgentClient.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_client.dart';
import 'package:griphub_agent/agent/drafts.dart';
import 'package:griphub_agent/agent/offline_prompts.dart';
import 'package:griphub_agent/agent/offline_queue.dart';
import 'package:griphub_agent/agent/sent_attachments.dart';

class _Link implements OfflineTransport {
  bool remote = true;
  bool up = false;
  final sent = <String>[];
  Object? Function(String text)? answer;
  Completer<void>? block;

  @override
  bool get isRemote => remote;

  @override
  bool get connected => up;

  @override
  Future<Object?> prompt(String text, {List<Map<String, String>> images = const []}) async {
    if (block != null) await block!.future;
    sent.add(text);
    return answer?.call(text) ?? {'queued': 'q-${sent.length}'};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late _Link link;
  var session = 'chat-a';
  var notifications = 0;
  late List<List<SentAttachment>> queuedAttachments;
  late List<List<SentAttachment>> retractedAttachments;
  late List<(String?, List<SentAttachment>)> noted;

  OfflineQueue queue() => OfflineQueue(
    transport: link,
    sessionId: () => session,
    notify: () => notifications++,
    queueAttachments: queuedAttachments.add,
    noteQueued: (id, attachments) => noted.add((id, attachments)),
    retractAttachments: retractedAttachments.add,
  );

  setUp(() {
    root = Directory.systemTemp.createTempSync('offline-store-');
    Drafts.root = root.path;
    session = 'chat-a';
    notifications = 0;
    link = _Link();
    queuedAttachments = [];
    retractedAttachments = [];
    noted = [];
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('holds in order, filters by the open chat and persists', () {
    final q = queue()..load();
    expect(q.mustWait, isTrue, reason: 'the server link is down');
    q.hold('first');
    q.hold('second');
    expect(q.prompts.map((p) => p.text), ['first', 'second']);
    expect(q.forCurrent.map((p) => p.text), ['first', 'second']);
    expect(notifications, 2);
    expect(File('${root.path}/offline-prompts.json').existsSync(), isTrue);

    session = 'chat-b';
    expect(q.forCurrent, isEmpty);
    q.hold('other chat');
    expect(q.forCurrent.map((p) => p.text), ['other chat']);
    expect(q.prompts.map((p) => p.text), ['first', 'second', 'other chat']);
  });

  test('the empty queue is growable before boot, like the old public field', () {
    final q = queue();
    q.prompts.add(OfflinePrompt(id: 'x', text: 'added before load'));
    expect(q.prompts.single.text, 'added before load');
    expect(notifications, 0);
  });

  test('loads what a previous run kept, and a prompt with no chat is seen everywhere', () {
    OfflinePromptStore.instance.save([OfflinePrompt(id: 'old', text: 'from yesterday')]);
    final q = queue()..load();
    expect(q.prompts.single.text, 'from yesterday');
    session = 'anything';
    expect(q.forCurrent.single.text, 'from yesterday', reason: 'a prompt kept before chats were known');
  });

  test('flushes the open chat in order, once, with the attachment callbacks', () async {
    final q = queue()..load();
    final files = [(path: '/tmp/a.png', name: 'a.png', mime: 'image/png', size: 3)];
    q.hold('one', attachments: files);
    q.hold('two');
    await q.flush();
    expect(link.sent, isEmpty, reason: 'the link is still down');

    link.up = true;
    await q.flush();
    expect(link.sent, ['one', 'two']);
    expect(q.prompts, isEmpty);
    expect(queuedAttachments, hasLength(2), reason: 'the callback runs for every prompt, empty or not');
    expect(queuedAttachments.first, files);
    expect(noted.map((n) => n.$1), ['q-1', 'q-2']);
    expect(noted.first.$2, files);
    expect(retractedAttachments, isEmpty);
  });

  test('a refusal stops the queue, marks why, and retry sends it before the rest', () async {
    final files = [(path: '/tmp/a.png', name: 'a.png', mime: 'image/png', size: 3)];
    link.up = true;
    link.answer = (text) => text == 'one' ? throw AgentError('Daily budget reached') : {'queued': 'q'};
    final q = queue()..load();
    q.hold('one', attachments: files);
    q.hold('two');
    await q.flush();
    expect(link.sent, ['one'], reason: 'nothing after a refusal overtakes it');
    expect(q.prompts.first.error, 'Daily budget reached');
    expect(q.prompts.last.error, isNull);
    expect(retractedAttachments.single, files);

    link.answer = null;
    await q.retry(q.prompts.first.id);
    expect(link.sent, ['one', 'one', 'two']);
    expect(q.prompts, isEmpty);
  });

  test('a flush already running is not entered twice', () async {
    link.up = true;
    final gate = Completer<void>();
    link.block = gate;
    final q = queue()..load();
    q.hold('one');
    final first = q.flush();
    await Future<void>.delayed(Duration.zero);
    await q.flush();
    expect(link.sent, isEmpty, reason: 'the first flush is still waiting on the host; the second is a no-op');
    gate.complete();
    await first;
    expect(link.sent, ['one']);
    expect(q.prompts, isEmpty);
  });

  test('a refused head is not resent by a later flush', () async {
    link.up = true;
    final q = queue()..load();
    q.replaceAll([
      OfflinePrompt(id: 'one', text: 'one', error: 'refused'),
      OfflinePrompt(id: 'two', text: 'two'),
    ]);
    await q.flush();
    expect(link.sent, isEmpty, reason: 'the refused head stops the queue until retry/drop');
    expect(q.prompts.first.error, 'refused');
  });

  test('drop returns the message and removes it from memory and disk', () {
    final q = queue()..load();
    q.hold('keep');
    q.hold('drop me');
    final dropped = q.drop(q.prompts.last.id);
    expect(dropped?.text, 'drop me');
    expect(q.prompts.map((p) => p.text), ['keep']);
    final saved = File('${root.path}/offline-prompts.json').readAsStringSync();
    expect(saved, contains('keep'));
    expect(saved, isNot(contains('drop me')));
  });

  test('replaceAll keeps the old field semantics: by reference, no persist/notify', () {
    final q = queue()..load();
    final handed = [OfflinePrompt(id: 'x', text: 'handed over')];
    q.replaceAll(handed);
    expect(q.prompts.single.text, 'handed over');
    handed.add(OfflinePrompt(id: 'y', text: 'added after'));
    expect(q.prompts, hasLength(2), reason: 'the old setter aliased the list, so mutations were visible');
    expect(identical(q.prompts, handed), isTrue);
    expect(notifications, 0);
    expect(File('${root.path}/offline-prompts.json').existsSync(), isFalse);
  });

  test('classifies refusals the way send() expects', () {
    final q = queue()..load();
    expect(q.neverSent(AgentError('x', code: 'not_sent')), isTrue);
    expect(q.neverSent(AgentError('x', code: 'offline')), isTrue);
    expect(q.neverSent(AgentError('x', code: 'connection_lost')), isFalse);
    expect(q.droppedWhileSending(AgentError('x', code: 'connection_lost')), isTrue);
    expect(q.droppedWhileSending(AgentError('x', code: 'not_sent')), isFalse);
    expect(OfflineQueue.maybeArrived, contains('check whether it arrived'));
  });
}
