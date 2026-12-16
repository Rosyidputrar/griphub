// ARS-03 lifecycle contracts: a disposed controller must close the navigator's streams and cancel its
// unlock timer; a chat switch must drop the previous chat's queued follow-ups even when the host's
// prompt_queue answer never arrives.
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_backend.dart';
import 'package:griphub_agent/agent/agent_client.dart';
import 'package:griphub_agent/agent/agent_controller.dart';

import 'support/fake_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      PlatformBackend.method,
      (call) async => null,
    );
  });

  late FakeBackend backend;
  late AgentClient client;
  late AgentController agent;

  setUp(() {
    backend = FakeBackend()
      ..onCommand = (c) => switch (c['type']) {
        'hello' || 'state' => {'sessionId': 's', 'sessionFile': 'a.jsonl', 'cwd': '/w', 'isStreaming': false},
        'messages' || 'providers' || 'models' || 'subagent_list' || 'job_list' => const [],
        'session_read' => {'sessionId': 'b', 'sessionName': 'B', 'messages': const []},
        'open_session' => {'sessionId': 's2', 'sessionFile': 'b.jsonl', 'cwd': '/w', 'isStreaming': false},
        // The queue answer is best-effort; losing it must not leave the old chat's bubbles on screen.
        'prompt_queue' => throw const FakeFailure('no queue'),
        _ => <String, dynamic>{},
      };
    client = AgentClient(backend: backend);
    agent = AgentController(client);
  });

  tearDown(() async {
    await client.stop();
  });

  Future<void> boot() async {
    await agent.boot();
    expect(agent.status, BootStatus.ready, reason: agent.bootError);
  }

  test('dispose cancels the read-only unlock and closes both streams', () async {
    await boot();
    var finished = false;
    agent.viewFinished.stream.listen(null, onDone: () => finished = true);

    backend.say({
      'type': 'event',
      'event': {'type': 'agent_start'},
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(agent.busy, isTrue);

    await agent.openSession('b.jsonl');
    expect(agent.viewing?.path, 'b.jsonl');

    // The turn ends: the navigator arms its 400 ms unlock.
    backend.say({
      'type': 'event',
      'event': {'type': 'agent_settled'},
    });
    await Future<void>.delayed(const Duration(milliseconds: 100));

    agent.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 600));

    expect(finished, isTrue, reason: 'the viewFinished stream was closed by dispose');
    expect(
      backend.sent.where((c) => c['type'] == 'open_session'),
      isEmpty,
      reason: 'the unlock timer was cancelled instead of opening the chat after dispose',
    );
  });

  test('a chat switch drops the previous chat\'s follow-ups even without a prompt_queue answer', () async {
    await boot();
    backend.say({
      'type': 'prompt_queue',
      'sessionId': 's',
      'items': [
        {'id': 'q1', 'text': 'one'},
      ],
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(agent.queuedPrompts.single.id, 'q1');

    await agent.openSession('b.jsonl');
    expect(agent.queuedPrompts, isEmpty);
  });
  test('late collaborators after dispose do not touch a closed controller', () async {
    await boot();
    agent.dispose();

    expect(() => agent.lifecycle.status = BootStatus.ready, returnsNormally);
    expect(() => agent.transcript.addNotice('late'), returnsNormally);
    expect(() => agent.modelStore.addAuthRecord({'type': 'auth_event'}), returnsNormally);

    backend.say({'type': 'dev_server', 'port': 3000, 'url': 'http://127.0.0.1:3000'});
    backend.say({
      'type': 'sync',
      'status': {'running': true},
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(agent.features.devServers, isEmpty, reason: 'Features stopped listening');
  });
}
