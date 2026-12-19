// ARS-03 phase 15: loading a chat's history, filling live entry ids and reading summarized turns.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/chat_history.dart';
import 'package:griphub_agent/agent/models.dart';
import 'package:griphub_agent/agent/transcript_store.dart';

void main() {
  late TranscriptStore transcript;
  late ChatHistory history;
  late List<Map<String, dynamic>> calls;
  late List<Map<String, dynamic>> queues;
  late int resets;
  late int routing;
  late int memory;
  late int notices;
  late String? session;

  setUp(() {
    transcript = TranscriptStore(sessionId: () => session, notify: () {});
    calls = [];
    queues = [];
    resets = 0;
    routing = 0;
    memory = 0;
    notices = 0;
    session = 's1';
    history = ChatHistory(
      call: (type, args) async {
        calls.add({'type': type, ...args});
        return switch (type) {
          'messages' => [
            {'role': 'user', 'content': 'hello'},
          ],
          'prompt_queue' => [
            {'id': 'q1', 'text': 'later'},
          ],
          'user_entry_ids' => const ['e1'],
          'summarized_messages' => [
            {
              'role': 'assistant',
              'content': [
                {'type': 'text', 'text': 'old reply'},
              ],
            },
          ],
          _ => const [],
        };
      },
      transcript: transcript,
      sessionId: () => session,
      resetTranscript: () {
        resets++;
        transcript.reset();
      },
      applyQueue: queues.add,
      loadRoutingLog: (_) async => routing++,
      loadMemoryDecisions: (_) async => memory++,
      notify: () => notices++,
    );
  });

  test('load resets first, adds the messages, then the queue, routing and memory', () async {
    await history.load();
    expect(resets, 1);
    expect(transcript.entries.whereType<UserEntry>().single.text, 'hello');
    expect(queues.single, {
      'items': [
        {'id': 'q1', 'text': 'later'},
      ],
    });
    expect(routing, 1);
    expect(memory, 1);
    expect(notices, 1);
  });

  test('of two loads at once the later one wins, even when the earlier answer arrives first', () async {
    final answers = <Completer<Object?>>[];
    history = ChatHistory(
      call: (type, args) {
        if (type == 'messages') {
          final c = Completer<Object?>();
          answers.add(c);
          return c.future;
        }
        return Future.value(const []);
      },
      transcript: transcript,
      sessionId: () => session,
      resetTranscript: () {
        resets++;
        transcript.reset();
      },
      applyQueue: queues.add,
      loadRoutingLog: (_) async => routing++,
      loadMemoryDecisions: (_) async => memory++,
      notify: () => notices++,
    );
    final first = history.load(); // e.g. a reconnect
    final second = history.load(); // e.g. the reload after an edit
    answers[0].complete([
      {'role': 'user', 'content': 'before the edit'},
    ]);
    await first;
    answers[1].complete([
      {'role': 'user', 'content': 'after the edit'},
    ]);
    await second;
    expect(transcript.entries.whereType<UserEntry>().map((e) => e.text), ['after the edit']);
    expect(resets, 1, reason: 'the earlier answer never touched the transcript');
  });

  test('fillEntryIds fills live user messages and notifies', () async {
    transcript.addMessage({'role': 'user', 'content': 'live'}, fromHistory: true);
    expect(transcript.entries.whereType<UserEntry>().single.entryId, isNull);

    await history.fillEntryIds();
    expect(transcript.entries.whereType<UserEntry>().single.entryId, 'e1');
    expect(notices, 1);
  });

  test('fillEntryIds does nothing when every message already has its id', () async {
    transcript.addMessage({'role': 'user', 'content': 'live'}, fromHistory: true);
    transcript.entries.whereType<UserEntry>().single.entryId = 'known';

    await history.fillEntryIds();
    expect(calls, isEmpty);
  });

  test('fillEntryIds skips a reply after the transcript or chat changed', () async {
    transcript.addMessage({'role': 'user', 'content': 'live'}, fromHistory: true);
    final call = history.fillEntryIds();
    session = 's2'; // the chat changed while the host was answering
    await call;
    expect(transcript.entries.whereType<UserEntry>().single.entryId, isNull);
    expect(notices, 0);
  });

  test('summarizedTurns parses the host messages', () async {
    final summary = await history.summarizedTurns();
    expect(summary.entries.whereType<AssistantEntry>().single.orderedBlocks.single.text, 'old reply');
    expect(calls.single, {'type': 'summarized_messages'});
  });
}
