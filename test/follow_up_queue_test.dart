// ARS-03 phase 8: the follow-up queue's order, per-chat filter, attachment side table and cancel
// behavior, without a whole controller or host.
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_client.dart';
import 'package:griphub_agent/agent/follow_up_queue.dart';
import 'package:griphub_agent/agent/sent_attachments.dart';

void main() {
  late FollowUpQueue queue;
  late List<Map<String, dynamic>> calls;
  late List<String> notices;
  late List<List<SentAttachment>> retracted;
  late int notifies;
  late String? session;

  SentAttachment file(String name) => (path: '/tmp/$name', name: name, mime: null, size: 1);

  setUp(() {
    calls = [];
    notices = [];
    retracted = [];
    notifies = 0;
    session = 's1';
    queue = FollowUpQueue(
      call: (type, args) async {
        calls.add({'type': type, ...args});
        return const {};
      },
      sessionId: () => session,
      notify: () => notifies++,
      retractAttachments: retracted.add,
      addNotice: notices.add,
    );
  });

  test('applies the host queue for the open chat, in order, and notifies', () {
    queue.apply({
      'sessionId': 's1',
      'items': [
        {'id': 'q1', 'text': 'one', 'images': 0},
        {'id': 'q2', 'text': 'two', 'images': 2},
      ],
    });
    expect(queue.queuedPrompts.map((q) => q.id), ['q1', 'q2']);
    expect(queue.queuedPrompts.map((q) => q.text), ['one', 'two']);
    expect(queue.queuedPrompts.last.images, 2);
    expect(notifies, 1);
  });

  test('ignores a queue record for another chat', () {
    queue.apply({
      'sessionId': 'other',
      'items': [
        {'id': 'q1', 'text': 'one'},
      ],
    });
    expect(queue.queuedPrompts, isEmpty);
    expect(notifies, 0);
  });

  test('a record without a session id belongs to the open chat', () {
    queue.apply({
      'items': [
        {'id': 'q1', 'text': 'one'},
      ],
    });
    expect(queue.queuedPrompts.single.id, 'q1');
  });

  test('remembers the attachments of a queued follow-up from the prompt answer', () async {
    queue.apply({
      'items': [
        {'id': 'q1', 'text': 'one'},
      ],
    });
    queue.noteQueued({'queued': 'q1'}, [file('a.txt')]);
    expect(await queue.cancel('q1'), 'one');
    expect(retracted, [
      [file('a.txt')],
    ], reason: 'the attachment was kept under the id from the prompt answer');

    queue.apply({
      'items': [
        {'id': 'q2', 'text': 'two'},
      ],
    });
    queue.noteQueued({'other': 'q2'}, [file('b.txt')]);
    expect(await queue.cancel('q2'), 'two');
    expect(retracted, hasLength(1), reason: 'a wrong key stores no attachment');
  });

  test('cancel removes it at once, asks the host, drops its attachments and returns the text', () async {
    queue.apply({
      'items': [
        {'id': 'q1', 'text': 'one'},
        {'id': 'q2', 'text': 'two'},
      ],
    });
    queue.rememberQueued('q1', [file('a.txt')]);

    final text = await queue.cancel('q1');
    expect(text, 'one');
    expect(queue.queuedPrompts.single.id, 'q2');
    expect(calls, [
      {'type': 'prompt_queue_remove', 'queueId': 'q1'},
    ]);
    expect(retracted, [
      [file('a.txt')],
    ]);
    expect(notifies, 2, reason: 'once for apply, once for the optimistic removal');
    expect(notices, isEmpty);
  });

  test('cancel of an unknown or already delivered follow-up does nothing', () async {
    expect(await queue.cancel('missing'), isNull);
    expect(calls, isEmpty);

    queue.apply({
      'items': [
        {'id': 'q1', 'text': 'one'},
      ],
    });
    queue.apply({'items': const []});
    expect(await queue.cancel('q1'), isNull);
    expect(calls, isEmpty);
  });

  test('a host refusal says why, keeps the optimistic removal and returns null', () async {
    final refusing = FollowUpQueue(
      call: (type, args) async => throw AgentError('It was already sent.'),
      sessionId: () => session,
      notify: () {},
      retractAttachments: retracted.add,
      addNotice: notices.add,
    );
    refusing.apply({
      'items': [
        {'id': 'q1', 'text': 'one'},
      ],
    });

    expect(await refusing.cancel('q1'), isNull);
    expect(refusing.queuedPrompts, isEmpty);
    expect(notices, ['It was already sent.']);
    expect(retracted, isEmpty);
  });

  test('reset clears the queue and its attachments', () async {
    queue.apply({
      'items': [
        {'id': 'q1', 'text': 'one'},
        {'id': 'q2', 'text': 'two'},
      ],
    });
    queue.rememberQueued('q1', [file('a.txt')]);
    queue.rememberQueued('q2', [file('b.txt')]);
    queue.reset();
    expect(queue.queuedPrompts, isEmpty);
    expect(await queue.cancel('q1'), isNull, reason: 'the old queue is gone');

    // A new chat may reuse an id; the old chat's files must not be retracted for it.
    queue.apply({
      'items': [
        {'id': 'q1', 'text': 'one again'},
      ],
    });
    expect(await queue.cancel('q1'), 'one again');
    expect(retracted, isEmpty, reason: 'reset cleared the attachment table');
  });
}
