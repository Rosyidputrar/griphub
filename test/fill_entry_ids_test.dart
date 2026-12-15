// The entry-id fill after a live turn must survive a notice/entry that arrives while the host reply
// is on its way (it must not be discarded just because transcriptVersion moved), but skip when the
// transcript was reset/replaced. ARS-03 phase 4.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_backend.dart';
import 'package:griphub_agent/agent/agent_client.dart';
import 'package:griphub_agent/agent/agent_controller.dart';
import 'package:griphub_agent/agent/drafts.dart';
import 'package:griphub_agent/agent/models.dart';

import 'support/fake_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late FakeBackend backend;
  late AgentController agent;
  late Completer<Object?> ids;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('fill-entry-ids-');
    Drafts.root = root.path;
    backend = FakeBackend();
    ids = Completer<Object?>();
    backend.onCommand = (c) {
      switch (c['type']) {
        case 'hello' || 'state':
          return {'sessionId': 's', 'sessionFile': 's.jsonl', 'cwd': '/w', 'isStreaming': false};
        case 'messages' || 'providers' || 'models' || 'sessions' || 'subagent_list' || 'approvals_pending':
          return const [];
        case 'runs':
          return {'runs': const [], 'schedules': const [], 'concurrency': 1};
        case 'settings_get':
          return {'dns': 'system'};
        case 'prompt_queue' || 'routing_log':
          return const [];
        case 'user_entry_ids':
          // A notice lands while the reply is in flight: version changes, transcript does not reset.
          agent.addHistoryMessage({'role': 'bashExecution', 'command': 'echo', 'output': 'hi'});
          scheduleMicrotask(() => ids.complete(['id-u1']));
          return ids.future;
      }
      return const {};
    };
    agent = AgentController(AgentClient(backend: backend)..remote = const LaunchSpec(['ssh', 'x']));
    await agent.boot();
    expect(agent.status, BootStatus.ready, reason: agent.bootError);
    agent.addHistoryMessage({'role': 'user', 'content': 'hello'});
  });
  tearDown(() {
    agent.dispose();
    root.deleteSync(recursive: true);
  });

  Future<void> until(bool Function() ok, String what) async {
    final end = DateTime.now().add(const Duration(seconds: 3));
    while (!ok()) {
      if (DateTime.now().isAfter(end)) fail('timed out waiting for $what');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  test('a notice in the await window does not discard the entry-id fill', () async {
    final generation = agent.transcript.generation;
    backend.say({'type': 'agent_done', 'turnMs': 12, 'retrying': false});
    await until(() => agent.entries.whereType<UserEntry>().single.entryId == 'id-u1', 'the id fill');
    expect(agent.entries.whereType<UserEntry>().single.entryId, 'id-u1');
    expect(agent.transcript.generation, generation, reason: 'nothing reset the transcript');
  });
}
