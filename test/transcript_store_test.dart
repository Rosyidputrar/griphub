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
    final before = store.version;
    store.addMessage({'role': 'user', 'content': 'hello'}, fromHistory: true);
    expect(store.version, before + 1);
    expect(store.entries.whereType<UserEntry>().single.text, 'hello');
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
    expect(store.tools['t1']?.output, 'output');
    expect(store.tools['t1']?.status, ToolStatus.done);
    expect(store.entries.whereType<NoticeEntry>().single.text, contains('ls'));
  });

  test('a live assistant streams deltas and is finished by the final message', () {
    final before = store.version;
    store.addMessage({'role': 'assistant', 'content': const []});
    expect(store.version, before + 1);
    final entry = store.entries.single as AssistantEntry;
    expect(entry.streaming, isTrue);
    store.applyDelta({'type': 'text_start', 'contentIndex': 0});
    store.applyDelta({'type': 'text_delta', 'contentIndex': 0, 'delta': 'Hel'});
    store.applyDelta({'type': 'text_delta', 'contentIndex': 0, 'delta': 'lo'});
    store.applyDelta({'type': 'text_end', 'contentIndex': 0, 'content': 'Hello'});
    expect(entry.block(0, BlockKind.text).text, 'Hello');
    final beforeFinish = store.version;
    store.finishAssistant({
      'role': 'assistant',
      'content': [
        {'type': 'text', 'text': 'Hello'},
      ],
    });
    expect(store.version, beforeFinish + 1);
    expect(entry.streaming, isFalse);
    expect(entry.orderedBlocks.single.text, 'Hello');
  });

  test('a message_end without a message_start falls back to the last streaming entry', () {
    final entry = AssistantEntry()..streaming = true;
    store.entries.add(entry);
    store.finishAssistant({
      'role': 'assistant',
      'content': [
        {'type': 'text', 'text': 'late'},
      ],
    });
    expect(entry.streaming, isFalse);
    expect(entry.orderedBlocks.single.text, 'late');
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

  test('tool starts replace, tool() creates a missing run, and reset bumps generation', () {
    final a = store.startTool('t');
    expect(identical(store.tools['t'], a), isTrue);
    final b = store.startTool('t');
    expect(identical(store.tools['t'], b), isTrue);
    expect(identical(a, b), isFalse);
    final c = store.tool('new');
    expect(store.tools['new'], same(c));
    final before = store.generation;
    store.reset();
    expect(store.generation, before + 1);
  });

  test('reset drops the streaming entry and a queued attachment batch, not just the lists', () {
    final batch = [(path: '/tmp/late.png', name: 'late.png', mime: 'image/png', size: 1)];
    final streaming = AssistantEntry()..streaming = true;
    store.entries.add(streaming);
    store.queueAttachments(batch);
    store.reset();

    // If _streaming survived the reset, this would write into the detached entry.
    store.finishAssistant({
      'role': 'assistant',
      'content': [
        {'type': 'text', 'text': 'too late'},
      ],
    });
    expect(streaming.orderedBlocks, isEmpty);

    // If the batch survived, the first user message in the next chat would carry it.
    store.addMessage({'role': 'user', 'content': 'after reset'});
    expect(store.entries.whereType<UserEntry>().single.attachments, isEmpty);
  });

  test('a notice notifies and counts; reset clears entries, tools, streaming and queued files', () {
    store.addMessage({'role': 'assistant', 'content': const []});
    store.tools['t'] = ToolRun('t');
    final beforeNotice = store.version;
    store.addNotice('Something happened', error: true);
    expect(store.entries.whereType<NoticeEntry>().single.error, isTrue);
    expect(notifications, 1);
    expect(store.version, beforeNotice + 1, reason: 'turn footers key on this bump');
    final version = store.version;
    store.reset();
    expect(store.entries, isEmpty);
    expect(store.tools, isEmpty);
    expect(store.lastAssistant(), isNull);
    expect(store.version, greaterThan(version));
  });

  test('a non-message entry and the turn duration bump the version', () {
    final before = store.version;
    store.addEntry(NoticeEntry('compaction'));
    expect(store.version, before + 1);
    final assistant = AssistantEntry()..streaming = false;
    store.entries.add(assistant);
    store.setLastTurnMs(123);
    expect(assistant.turnMs, 123);
    expect(store.version, before + 2);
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
