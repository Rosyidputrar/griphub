// ARS-03 phase 10: the boot lifecycle and its status notifier, without a controller.
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_boot.dart';
import 'package:griphub_agent/agent/agent_client.dart';

import 'support/fake_backend.dart';

void main() {
  late FakeBackend backend;
  late AgentBoot boot;
  late Map<String, dynamic> applied;
  late int ready;
  late int notifies;

  setUp(() {
    backend = FakeBackend()
      ..onCommand = (c) => switch (c['type']) {
        'hello' => {'sessionId': 's', 'sessionFile': 's.jsonl', 'cwd': '/w', 'isStreaming': false},
        _ => <String, dynamic>{},
      };
    applied = const {};
    ready = 0;
    notifies = 0;
    boot = AgentBoot(
      client: AgentClient(backend: backend),
      applyState: (s) => applied = s,
      notify: () => notifies++,
      onReady: () async => ready++,
    );
    addTearDown(boot.dispose);
  });

  test('a boot applies hello, turns ready, loads the rest and notifies', () async {
    await boot.boot();
    expect(boot.status, BootStatus.ready);
    expect(boot.bootStatus.value, BootStatus.ready);
    expect(applied['sessionId'], 's');
    expect(boot.info['sessionId'], 's');
    expect(boot.bootFailures, 0);
    expect(boot.bootError, isNull);
    expect(ready, 1);
    expect(notifies, greaterThanOrEqualTo(2), reason: 'starting and ready');
  });

  test('a failed boot keeps the reason, counts the failure and does not load the rest', () async {
    backend.onCommand = (c) => switch (c['type']) {
      'hello' => throw const FakeFailure('the host refused hello'),
      _ => <String, dynamic>{},
    };
    await boot.boot();
    expect(boot.status, BootStatus.failed);
    expect(boot.bootFailures, 1);
    expect(boot.bootError, contains('the host refused hello'));
    expect(ready, 0);
  });

  test('a second boot during the first joins it instead of starting twice', () async {
    final first = boot.boot();
    final second = boot.boot();
    expect(identical(first, second), isTrue);
    await Future.wait([first, second]);
    expect(backend.starts, 1);
    expect(ready, 1);
  });

  test('restart stops and starts the host again', () async {
    await boot.boot();
    expect(backend.starts, 1);
    await boot.restart();
    expect(backend.starts, 2);
    expect(boot.status, BootStatus.ready);
    expect(ready, 2);
  });
}
