// MemoryStore is its own object (ARS-03 phase 3): proposals, decisions and memory host calls. These
// pin the command shapes and the proposal map without booting AgentController.
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/memory_store.dart';
import 'package:griphub_agent/agent/models.dart';

void main() {
  late List<(String, Map<String, dynamic>)> calls;
  Object? snapshotReply;
  late MemoryStore store;
  var notifications = 0;

  Future<Object?> call(String type, Map<String, dynamic> args) async {
    calls.add((type, args));
    switch (type) {
      case 'memory_proposals':
        return {
          for (final id in args['ids'] as List) id: {'id': id, 'text': 'remember $id', 'layer': 'global'},
        };
      case 'memory_decide':
        return {'id': args['proposalId'], 'text': 'decided', 'layer': 'global', 'status': args['action'] == 'save' ? 'saved' : 'rejected'};
      case 'memory_list':
        return {
          'entries': [
            {'id': 'e1', 'text': 'A fact', 'source': 'chat'},
          ],
          'host': 'server',
          'on': true,
        };
      case 'memory_snapshot':
        return snapshotReply;
    }
    return null;
  }

  setUp(() {
    calls = [];
    notifications = 0;
    snapshotReply = {'global': [], 'project': [], 'left': 0};
    store = MemoryStore(call: call, notify: () => notifications++);
  });

  test('re-reads only the proposals carried by tool results', () async {
    ToolRun run(String id, Map<String, dynamic>? details) => ToolRun(id)..details = details;
    await store.loadDecisions({
      'a': run('a', {'proposal': {'id': 'p1'}}),
      'b': run('b', {'proposal': {'id': ''}}),
      'c': run('c', null),
      'd': run('d', {'other': 1}),
    });
    expect(calls.single.$1, 'memory_proposals');
    expect(calls.single.$2['ids'], ['p1']);
    expect(store.proposals['p1']?.text, 'remember p1');
  });

  test('no proposal ids means no host call', () async {
    await store.loadDecisions({'a': ToolRun('a')..details = {'other': 1}});
    expect(calls, isEmpty);
  });

  test('a decisions reply that arrives after the chat changed is dropped', () async {
    final tools = {
      'a': ToolRun('a')..details = {
        'proposal': {'id': 'p1'},
      },
    };
    await store.loadDecisions(tools, stale: () => true);
    expect(calls.single.$1, 'memory_proposals');
    expect(store.proposals, isEmpty);
  });

  test('a live record and a decision update the proposal map; decisions notify', () async {
    store.put(MemoryProposal({'id': 'p1', 'text': 'proposed', 'layer': 'global', 'status': 'pending'}));
    expect(store.proposals['p1']?.status, 'pending');
    expect(notifications, 0, reason: 'put is for a live record; the record handler notifies');
    await store.decide('p1', save: true, text: 'edited');
    expect(calls.last.$1, 'memory_decide');
    expect(calls.last.$2, {'proposalId': 'p1', 'action': 'save', 'text': 'edited'});
    expect(store.proposals['p1']?.status, 'saved');
    expect(notifications, 1);

    await store.decide('p1', save: false);
    expect(calls.last.$2, {'proposalId': 'p1', 'action': 'reject'}, reason: 'text is omitted when not given');
    expect(store.proposals['p1']?.status, 'rejected');
    expect(notifications, 2);
  });

  test('list and snapshot translate the host reply', () async {
    final list = await store.list('project', project: '/w');
    expect(calls.last.$2, {'layer': 'project', 'project': '/w'});
    expect(list.host, 'server');
    expect(list.on, isTrue);
    expect(list.entries.single.text, 'A fact');
    expect(await store.snapshot('/w/chat.jsonl'), isA<MemorySnapshotInfo>());
    expect(calls.last.$2, {'path': '/w/chat.jsonl'});
    snapshotReply = null;
    expect(await store.snapshot(), isNull, reason: 'an older host returns no snapshot');
  });

  test('add/update/remove/clear carry the layer and project, and update identifies the entry', () async {
    await store.add('global', 'new fact');
    expect(calls.last.$2, {'layer': 'global', 'text': 'new fact'});
    await store.update('project', 'e1', 'fixed', project: '/w');
    expect(calls.last.$2, {'layer': 'project', 'project': '/w', 'entryId': 'e1', 'text': 'fixed'});
    await store.remove('global', 'e1');
    expect(calls.last.$2, {'layer': 'global', 'entryId': 'e1'});
    await store.clear('project', project: '/w');
    expect(calls.last.$2, {'layer': 'project', 'project': '/w'});
  });
}
