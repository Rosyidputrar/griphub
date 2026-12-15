// PlanTracker owns the derived plan, its cache and the dismissed set (ARS-03 phase 2). These pin it
// directly, without booting AgentController; the controller's todos_test.dart remains the end-to-end
// characterization suite.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/drafts.dart';
import 'package:griphub_agent/agent/models.dart';
import 'package:griphub_agent/agent/plan_tracker.dart';
import 'package:griphub_agent/agent/todos.dart';

var _ids = 0;

AssistantEntry plan(Object todos, {String? id}) => AssistantEntry()
  ..applyMessage({
    'content': [
      {'type': 'text', 'text': 'On it.'},
      {
        'type': 'toolCall',
        'id': id ?? 't${_ids++}',
        'name': 'todo_write',
        'arguments': {'todos': todos},
      },
    ],
  });

const _unfinished = [
  {'content': 'A', 'status': 'completed'},
  {'content': 'B', 'status': 'pending'},
];
const _finished = [
  {'content': 'A', 'status': 'completed'},
  {'content': 'B', 'status': 'completed'},
];

void main() {
  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('plan-tracker-');
    Drafts.root = root.path;
  });
  tearDown(() => root.deleteSync(recursive: true));

  PlanTracker tracker(
    List<ChatEntry> entries, {
    String chat = 'chat',
    void Function()? notify,
    Map<String, ToolRun> tools = const {},
  }) => PlanTracker(
    entries: () => entries,
    tools: () => tools,
    sessionId: () => chat,
    notify: notify ?? () {},
  );

  test('derives the current-turn plan and caches it until the transcript changes', () {
    final entries = <ChatEntry>[UserEntry('go'), plan(_unfinished, id: 'p1')];
    final t = tracker(entries);
    final first = t.todo;
    expect(first?.plan.total, 2);
    expect(first?.currentTurn, isTrue);
    expect(identical(first, t.todo), isTrue, reason: 'same key, same derived object');

    entries.add(UserEntry('carry on'));
    final paused = t.todo;
    expect(identical(first, paused), isFalse, reason: 'the transcript changed');
    expect(paused?.currentTurn, isFalse);
    expect(paused?.plan.done, 1);
  });

  test('dismissing a paused plan hides it and notifies once', () {
    var notifications = 0;
    final entries = <ChatEntry>[UserEntry('go'), plan(_unfinished, id: 'p1'), UserEntry('carry on')];
    final t = tracker(entries, notify: () => notifications++);
    expect(t.todo?.id, 'p1');
    t.dismiss('p1');
    expect(t.todo, isNull);
    expect(notifications, 1);
    t.dismiss('p1');
    expect(notifications, 2, reason: 'dismissal is still a state change; the plan stays hidden');
  });

  test('a finished plan is not shown after the next message', () {
    final entries = <ChatEntry>[UserEntry('go'), plan(_finished), UserEntry('next task')];
    expect(tracker(entries).todo, isNull);
  });

  test('tool results and a chat switch invalidate the cache', () {
    var chat = 'a';
    var entries = <ChatEntry>[UserEntry('go'), plan(_unfinished, id: 'p1'), plan('garbage', id: 'bad')];
    final tools = <String, ToolRun>{'bad': ToolRun('bad')};
    final t = PlanTracker(entries: () => entries, tools: () => tools, sessionId: () => chat, notify: () {});
    expect(t.todo, isNull, reason: 'the latest todo_write parsed to nothing');
    tools['bad']!.status = ToolStatus.failed;
    expect(t.todo?.id, 'p1', reason: 'a failed call no longer replaces the plan');
    chat = 'b';
    entries = <ChatEntry>[];
    expect(t.todo, isNull, reason: 'another chat has no transcript');
    chat = 'a';
    entries = <ChatEntry>[UserEntry('go'), plan(_unfinished, id: 'p1'), plan('garbage', id: 'bad')];
    expect(t.todo?.id, 'p1');
  });

  test('the saved plan is per chat, even with the same transcript object', () {
    PlanStore.instance.remember(
      'a',
      TodoState(TodoPlan(parseTodos(_unfinished)), id: 'savedA', currentTurn: true),
    );
    final entries = <ChatEntry>[NoticeEntry('Earlier messages were summarized to save context.')];
    var chat = 'a';
    final t = PlanTracker(entries: () => entries, tools: () => const {}, sessionId: () => chat, notify: () {});
    expect(t.todo?.id, 'savedA');
    chat = 'b';
    expect(t.todo, isNull, reason: 'chat b has no saved plan');
    chat = 'a';
    expect(t.todo?.id, 'savedA');
  });

  test('a plan saved before compaction stands in when the call is gone', () {
    PlanStore.instance.remember(
      'chat',
      TodoState(TodoPlan(parseTodos(_unfinished)), id: 'saved', currentTurn: true),
    );
    final entries = <ChatEntry>[NoticeEntry('Earlier messages were summarized to save context.')];
    final t = tracker(entries);
    expect(t.todo?.id, 'saved');
    expect(t.todo?.currentTurn, isFalse);
    expect(t.todo?.plan.total, 2);
  });
}
