// SubagentNotifications owns the notification decisions (ARS-03 phase 6): only subagents whose
// chat is not on screen (or while backgrounded) notify, with settings toggles and the approval
// pending re-check. Drives the real notifier with recording callbacks.
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/integrations.dart';
import 'package:griphub_agent/agent/subagent_notifications.dart';
import 'package:griphub_agent/agent/subagent_notifications_coordinator.dart';
import 'package:griphub_agent/agent/subagents.dart';

Map<String, dynamic> started({String id = 'sub-1', String parent = 'chat-1.jsonl', String status = 'running'}) => {
  'type': 'subagent_started',
  'subagent': {
    'id': id,
    'parentSessionFile': parent,
    'parentTitle': 'halo',
    'brief': 'Riset',
    'profile': 'read',
    'status': status,
    'createdAt': 1000,
    'startedAt': 1000,
    'toolCalls': [],
    'queue': [],
    'inputTokens': 0,
    'outputTokens': 0,
    'credits': null,
  },
};

void main() {
  late List<Map<String, dynamic>> posted;
  late List<int> cancelled;
  late SubagentStore store;
  late SubagentNotifications notifications;
  late AppSettings? settings;
  var refreshes = 0;
  var background = false;
  var openFile = 'chat-1.jsonl';

  AppSettings allOn() => AppSettings({
    'subagentNotifyRunning': true,
    'subagentNotifyDone': true,
    'subagentNotifyFailed': true,
    'subagentNotifyApproval': true,
  });

  setUp(() {
    posted = [];
    cancelled = [];
    store = SubagentStore();
    settings = allOn();
    refreshes = 0;
    background = false;
    openFile = 'chat-1.jsonl';
    notifications = SubagentNotifications(
      store: store,
      sessionFile: () => openFile,
      sessionId: () => 'chat-1',
      inBackground: () => background,
      settings: () => settings,
      refreshSettings: () async {
        refreshes++;
        return settings ?? allOn();
      },
      notify: (id, title, body, {channel = 'chats', launch, actions = const []}) async {
        posted.add({'id': id, 'title': title, 'body': body, 'channel': channel, 'launch': launch});
      },
      cancel: (id) async => cancelled.add(id),
      translate: (s) => s,
    );
  });

  test('the open chat in the foreground posts no running notification', () async {
    store.applyRecord(started());
    await notifications.syncRunning();
    expect(posted, isEmpty);
  });

  test('another chat, or backgrounding the open one, posts the running notification', () async {
    store.applyRecord(started(parent: 'other.jsonl'));
    await notifications.syncRunning();
    expect(posted.single['id'], SubagentNotifier.runningId);
    expect(posted.single['launch'], {'action': 'open_chat', 'path': 'other.jsonl'});

    posted.clear();
    final open = started(id: 'sub-2', parent: 'chat-1.jsonl');
    store.applyRecord(open);
    await notifications.syncRunning();
    expect(posted, isEmpty, reason: 'still foreground; both are ignored/one is open');

    background = true;
    await notifications.syncRunning();
    expect(posted, isNotEmpty, reason: 'background makes every active subagent unseen');
  });

  test('settings are fetched when not loaded; toggles are honoured', () async {
    settings = null;
    store.applyRecord(started(parent: 'other.jsonl'));
    await notifications.syncRunning();
    expect(refreshes, 1);
    expect(posted, hasLength(1), reason: 'the refreshed settings enable the running notification');

    posted.clear();
    cancelled.clear();
    settings = AppSettings({'subagentNotifyRunning': false});
    await notifications.syncRunning();
    expect(posted, isEmpty);
    expect(cancelled, contains(SubagentNotifier.runningId), reason: 'turning it off clears the running post');
  });

  test('finished notifies with the done/failed toggles, stopped does not', () async {
    store.applyRecord(started(id: 'done', parent: 'other.jsonl', status: 'done'));
    await notifications.syncRecord({
      'type': 'subagent_finished',
      'subagent': {...(started(id: 'done', parent: 'other.jsonl', status: 'done')['subagent'] as Map)},
    }, null);
    expect(posted.map((p) => p['title']), contains('Subagent finished'));

    posted.clear();
    settings = AppSettings({'subagentNotifyDone': false, 'subagentNotifyFailed': false});
    store.applyRecord(started(id: 'failed', parent: 'other.jsonl', status: 'failed'));
    await notifications.syncRecord({
      'type': 'subagent_finished',
      'subagent': {...(started(id: 'failed', parent: 'other.jsonl', status: 'failed')['subagent'] as Map)},
    }, null);
    expect(posted, isEmpty);

    store.applyRecord(started(id: 'stopped', parent: 'other.jsonl', status: 'stopped'));
    await notifications.syncRecord({
      'type': 'subagent_finished',
      'subagent': {...(started(id: 'stopped', parent: 'other.jsonl', status: 'stopped')['subagent'] as Map)},
    }, null);
    expect(posted, isEmpty);
  });

  test('an approval request notifies once; an answered one cancels', () async {
    store.applyRecord(started(parent: 'other.jsonl'));
    store.applyRecord({
      'type': 'subagent_approval_request',
      'subagentId': 'sub-1',
      'approvalId': 'a1',
      'toolName': 'bash',
      'summary': 'rm',
      'reason': 'r',
      'key': 'k',
    });
    final record = {
      'type': 'subagent_approval_request',
      'subagentId': 'sub-1',
      'approvalId': 'a1',
    };
    await notifications.syncRecord(record, null);
    expect(posted.map((p) => p['title']), contains('Subagent needs approval'));

    final id = posted.single['id'] as int;
    await notifications.syncRecord({'type': 'subagent_approval_dismiss'}, 'a1');
    expect(cancelled, contains(id));
  });
}
