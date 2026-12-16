// ARS-03 phase 18: the background job list and its two commands.
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_backend.dart';
import 'package:griphub_agent/agent/agent_client.dart';
import 'package:griphub_agent/agent/features.dart';
import 'package:griphub_agent/agent/job_coordinator.dart';
import 'package:griphub_agent/agent/jobs.dart';

import 'support/fake_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      PlatformBackend.method,
      (call) async => null,
    );
  });

  late JobStore store;
  late JobCoordinator jobs;
  late Features features;
  late List<Map<String, dynamic>> calls;
  late int notifies;

  setUp(() {
    store = JobStore();
    features = Features(AgentClient(backend: FakeBackend()));
    calls = [];
    notifies = 0;
    jobs = JobCoordinator(
      call: (type, args) async {
        calls.add({'type': type, ...args});
        return switch (type) {
          'job_list' => [
            {'id': 'j1', 'status': 'running', 'command': 'npm run build'},
            {'id': 'j2', 'status': 'done', 'command': 'echo done'},
          ],
          'job_stop' => {'id': 'j1', 'status': 'stopped', 'command': 'npm run build'},
          _ => const {},
        };
      },
      store: store,
      features: features,
      notify: () => notifies++,
    );
  });

  test('refresh replaces the list, marks it loaded and counts the running jobs', () async {
    await jobs.refresh();
    expect(jobs.loaded, isTrue);
    expect(store.all.map((j) => j.id), ['j1', 'j2']);
    expect(features.jobsRunning, 1);
    expect(notifies, 1);
    expect(calls.single, {'type': 'job_list'});
  });

  test('stop applies the host result and notifies', () async {
    await jobs.refresh();
    await jobs.stop('j1');
    expect(calls.last, {'type': 'job_stop', 'jobId': 'j1'});
    expect(store['j1']!.status, 'stopped');
    expect(notifies, 2);
  });
}
