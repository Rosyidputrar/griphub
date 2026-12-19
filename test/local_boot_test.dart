// BUG-01/BUG-06: a local boot that fails after the host is up, and a second boot or start while one is under way,
// must recover without waiting for a `ready` the already-running host will never send again.
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_client.dart';
import 'package:griphub_agent/agent/agent_controller.dart';

import 'support/fake_backend.dart';

void main() {
  late FakeBackend backend;

  setUp(() {
    backend = FakeBackend();
    backend.onCommand = (c) => switch (c['type']) {
      'hello' || 'state' => {'sessionId': 's', 'sessionFile': 's.jsonl', 'cwd': '/w', 'isStreaming': false},
      'messages' || 'providers' || 'models' || 'subagent_list' => const [],
      _ => const {},
    };
  });

  test('a boot that fails after the host said ready restarts the host on the next try', () async {
    var failHello = true;
    backend.onCommand = (c) {
      if (c['type'] == 'hello') {
        if (failHello) throw const FakeFailure('the host refused hello');
        return {'sessionId': 's', 'sessionFile': 's.jsonl', 'cwd': '/w', 'isStreaming': false};
      }
      return switch (c['type']) {
        'messages' || 'providers' || 'models' || 'subagent_list' => const [],
        _ => const {},
      };
    };
    final agent = AgentController(AgentClient(backend: backend)..readyTimeout = const Duration(seconds: 2));
    addTearDown(agent.dispose);

    await agent.boot();
    expect(agent.status, BootStatus.failed);
    expect(backend.running, isTrue, reason: 'the first host is still alive, and will not send ready again');

    failHello = false;
    await agent.boot().timeout(
      const Duration(seconds: 5),
      onTimeout: () => fail('the retry waited for a ready that never comes'),
    );
    expect(agent.status, BootStatus.ready, reason: agent.bootError);
    expect(backend.starts, 2, reason: 'the old host was stopped and a fresh one started');
  });

  test('a second boot while the first is under way joins it instead of replacing its ready', () async {
    final agent = AgentController(AgentClient(backend: backend));
    addTearDown(agent.dispose);

    final first = agent.boot();
    final second = agent.boot();
    expect(identical(first, second), isTrue);

    await Future.wait([first, second]);
    expect(agent.status, BootStatus.ready, reason: agent.bootError);
    expect(backend.starts, 1, reason: 'one host, one ready');
    expect(backend.sent.where((c) => c['type'] == 'hello'), hasLength(1));
  });

  test('a second start while the first is under way joins it too', () async {
    final client = AgentClient(backend: backend);
    final first = client.start();
    final second = client.start();
    expect(identical(first, second), isTrue);

    await Future.wait([first, second]);
    expect(backend.starts, 1);
  });
}
