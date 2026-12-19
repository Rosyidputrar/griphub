// ARS-03 phase 12: the chat event switch, without a controller.
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/chat_events.dart';
import 'package:griphub_agent/agent/models.dart';
import 'package:griphub_agent/agent/transcript_store.dart';

void main() {
  late TranscriptStore transcript;
  late ChatEvents events;
  late List<bool> busy;
  late List<String?> running;
  late List<String?> names;
  late List<String?> levels;
  late int refreshed;
  late int notified;
  late DateTime? started;

  setUp(() {
    transcript = TranscriptStore(sessionId: () => 's', notify: () {});
    busy = [];
    running = [];
    names = [];
    levels = [];
    refreshed = 0;
    notified = 0;
    started = null;
    events = ChatEvents(
      transcript: transcript,
      turnStartedAt: () => started,
      setTurnStartedAt: (value) => started = value,
      onBusy: (value) {
        if (busy.isEmpty || busy.last != value) busy.add(value);
      },
      onRunningTool: running.add,
      refreshStateQuietly: () => refreshed++,
      scheduleNotify: () => notified++,
      onSessionName: names.add,
      onThinkingLevel: levels.add,
    );
  });

  test('a turn starts once, and settling clears the streaming run and refreshes state', () {
    events.apply({'type': 'agent_start'});
    final first = started;
    expect(first, isNotNull);
    expect(busy, [true]);

    events.apply({'type': 'agent_start'});
    expect(started, first, reason: 'a second start keeps the original turn clock');

    transcript.addMessage({'role': 'assistant', 'content': const []});
    events.apply({'type': 'agent_settled'});
    expect(busy, [true, false]);
    expect(running, [null]);
    expect(refreshed, 1);
    expect(notified, 3);
  });

  test('streaming messages fill the assistant entry, and the final message closes it', () {
    events.apply({
      'type': 'message_start',
      'message': {'role': 'assistant', 'content': const []},
    });
    events.apply({
      'type': 'message_update',
      'assistantMessageEvent': {'type': 'text_delta', 'contentIndex': 0, 'delta': 'Hello'},
    });
    events.apply({
      'type': 'message_end',
      'message': {
        'role': 'assistant',
        'content': [
          {'type': 'text', 'text': 'Hello world'},
        ],
      },
    });

    final entry = transcript.entries.single as AssistantEntry;
    expect(entry.streaming, isFalse);
    expect(entry.orderedBlocks.map((b) => b.text).join(), 'Hello world');
    expect(notified, 3);
  });

  test('tools start, stream output and end with their status', () {
    events.apply({'type': 'tool_execution_start', 'toolCallId': 't1', 'toolName': 'bash'});
    expect(running, ['bash']);
    events.apply({
      'type': 'tool_execution_update',
      'toolCallId': 't1',
      'partialResult': {
        'content': [
          {'type': 'text', 'text': 'half'},
        ],
      },
    });
    expect(transcript.tools['t1']!.output, 'half');

    events.apply({
      'type': 'tool_execution_end',
      'toolCallId': 't1',
      'result': {
        'content': [
          {'type': 'text', 'text': 'done'},
        ],
      },
    });
    expect(transcript.tools['t1']!.status, ToolStatus.done);
    expect(transcript.tools['t1']!.output, 'done');
    expect(running, ['bash', null]);
  });

  test('compaction starts a line and its end records the result', () {
    events.apply({'type': 'compaction_start', 'reason': 'limit', 'limit': 100});
    final line = transcript.entries.single as CompactionEntry;
    expect(line.running, isTrue);
    expect(line.limit, 100);

    events.apply({
      'type': 'compaction_end',
      'result': {'tokensBefore': 10, 'estimatedTokensAfter': 4},
    });
    expect(line.running, isFalse);
    expect(line.tokensBefore, 10);
    expect(line.tokensAfter, 4);
    expect(line.aborted, isFalse);
  });

  test('session name and thinking level changes are forwarded', () {
    events.apply({'type': 'session_info_changed', 'name': 'Renamed'});
    events.apply({'type': 'thinking_level_changed', 'level': 'high'});
    expect(names, ['Renamed']);
    expect(levels, ['high']);
    expect(notified, 2);
  });
}
