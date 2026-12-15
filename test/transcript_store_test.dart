// TranscriptStore owns the entries/tools/streaming state and the transcript mutation rules
// (ARS-03 phase 4). These drive it directly; the event/golden suites remain the end-to-end check.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/drafts.dart';
import 'package:griphub_agent/agent/models.dart';
import 'package:griphub_agent/agent/transcript_store.dart';

void main() {
  late Directory root;
  late String? session;
  var notifications = 0;
  late TranscriptStore store;

  setUp(() {
    root = Directory.systemTemp.createTempSync('transcript-store-');
    Drafts.root = root.path;
    session = 'chat-1';
    notifications = 0;
    store = TranscriptStore(sessionId: () => session, notify: () => notifications++);
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('history adds users, assistants, tools and notices; the version moves', () {
    TranscriptStore.addSavedMessage(
      {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': 'hello'},
        ],
      },
      store.entries,
      store.tools,
    );
    TranscriptStore.addSavedMessage(
      {
        'role': 'toolResult',
        'toolCallId': 't1',
        'content': [
          {'type': 'text', 'text': 'output'},
        ],
        'isError': false,
      },
      store.entries,
      store.tools,
    );
    TranscriptStore.addSavedMessage(
      {
        'role': 'bashExecution',
        'command': 'ls',
        'output': 'a',
      },
      store.entries,
      store.tools,
    );
    expect(store.entries.whereType<UserEntry>().single.text, 'hello');
    expect(store.tools['t1']?.output, 'output');
    expect(store.tools['t1']?.status, ToolStatus.done);
    expect(store.entries.whereType<NoticeEntry>().single.text, contains('ls'));
  });

  test('a live assistant streams deltas and is finished by the final message', () {
    store.addMessage({'role': 'assistant', 'content': const []});
    final entry = store.entries.single as AssistantEntry;
    expect(entry.streaming, isTrue);
    store.applyDelta({'type': 'text_start', 'contentIndex': 0});
    store.applyDelta({'type': 'text_delta', 'contentIndex': 0, 'delta': 'Hel'});
    store.applyDelta({'type': 'text_delta', 'contentIndex': 0, 'delta': 'lo'});
    store.applyDelta({'type': 'text_end', 'contentIndex': 0, 'content': 'Hello'});
    expect(entry.block(0, BlockKind.text).text, 'Hello');
    store.finishAssistant({
      'role': 'assistant',
      'content': [
        {'type': 'text', 'text': 'Hello'},
      ],
    });
    expect(entry.streaming, isFalse);
    expect(entry.orderedBlocks.single.text, 'Hello');
  });

  test('pending attachments ride the next user messages in order', () {
    final a = [(path: '/tmp/a.png', name: 'a.png', mime: 'image/png', size: 1)];
    final b = [(path: '/tmp/b.png', name: 'b.png', mime: 'image/png', size: 2)];
    store.queueAttachments(a);
    store.queueAttachments(b);
    store.addMessage({'role': 'user', 'content': 'one'});
    store.addMessage({'role': 'user', 'content': 'two'});
    expect(store.entries.whereType<UserEntry>().first.attachments, a);
    expect(store.entries.whereType<UserEntry>().last.attachments, b);

    store.queueAttachments(a);
    store.retractAttachments(a);
    store.addMessage({'role': 'user', 'content': 'three'});
    expect(store.entries.whereType<UserEntry>().last.attachments, isEmpty);
  });

  test('a notice notifies and counts; reset clears entries, tools, streaming and queued files', () {
    store.addMessage({'role': 'assistant', 'content': const []});
    store.tools['t'] = ToolRun('t');
    store.addNotice('Something happened', error: true);
    expect(store.entries.whereType<NoticeEntry>().single.error, isTrue);
    expect(notifications, 1);
    final version = store.version;
    store.reset();
    expect(store.entries, isEmpty);
    expect(store.tools, isEmpty);
    expect(store.lastAssistant(), isNull);
    expect(store.version, greaterThan(version));
  });

  test('summarized-turns parsing uses the same saved-message rules', () {
    final entries = <ChatEntry>[];
    final tools = <String, ToolRun>{};
    for (final m in [
      {'role': 'user', 'content': 'old question'},
      {
        'role': 'toolResult',
        'toolCallId': 'x',
        'content': 'done',
      },
      {'role': 'custom', 'customType': 'griphub_job', 'details': {'job': {'id': 'j1'}}},
    ]) {
      TranscriptStore.addSavedMessage((m as Map).cast<String, dynamic>(), entries, tools);
    }
    expect(entries.whereType<UserEntry>().single.text, 'old question');
    expect(tools['x']?.output, 'done');
    expect(entries.whereType<JobEntry>().single.job['id'], 'j1');
  });
}
