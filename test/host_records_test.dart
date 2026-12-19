// ARS-03 P1: the host record router, branch by branch, without a controller.
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_backend.dart';
import 'package:griphub_agent/agent/agent_client.dart';
import 'package:griphub_agent/agent/chat_events.dart';
import 'package:griphub_agent/agent/features.dart';
import 'package:griphub_agent/agent/follow_up_queue.dart';
import 'package:griphub_agent/agent/host_records.dart';
import 'package:griphub_agent/agent/jobs.dart';
import 'package:griphub_agent/agent/memory_store.dart';
import 'package:griphub_agent/agent/model_store.dart';
import 'package:griphub_agent/agent/models.dart';
import 'package:griphub_agent/agent/subagent_notifications_coordinator.dart';
import 'package:griphub_agent/agent/subagents.dart';
import 'package:griphub_agent/agent/transcript_store.dart';

import 'support/fake_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      PlatformBackend.method,
      (call) async => null,
    );
  });

  late TranscriptStore transcript;
  late SubagentStore subagents;
  late ModelStore models;
  late JobStore jobs;
  late Features features;
  late FollowUpQueue followUps;
  late MemoryStore memory;
  late ChatEvents events;
  late HostRecords records;
  late List<String> notices;
  late List<RoutingDecision> routing;
  late List<String?> verifying;
  late Map<String, dynamic> state;
  late int schedules;
  late int notifies;
  late int fills;
  late int refreshes;
  late int resyncs;
  late int flushes;
  late int turnDone;
  late int failures;
  late bool remote;
  late bool ready;
  late String session;

  setUp(() {
    transcript = TranscriptStore(sessionId: () => session, notify: () {});
    subagents = SubagentStore();
    models = ModelStore(call: (type, args) async => const {}, applyState: (s) async {}, notify: () {});
    jobs = JobStore();
    features = Features(AgentClient(backend: FakeBackend()));
    followUps = FollowUpQueue(
      call: (type, args) async => const {},
      sessionId: () => session,
      notify: () {},
      retractAttachments: (_) {},
      addNotice: (_) {},
    );
    memory = MemoryStore(call: (type, args) async => const {}, notify: () {});
    events = ChatEvents(
      transcript: transcript,
      turnStartedAt: () => null,
      setTurnStartedAt: (_) {},
      onBusy: (_) {},
      onRunningTool: (_) {},
      refreshStateQuietly: () {},
      scheduleNotify: () {},
      onSessionName: (_) {},
      onThinkingLevel: (_) {},
    );
    notices = [];
    routing = [];
    verifying = [];
    state = const {};
    schedules = 0;
    notifies = 0;
    fills = 0;
    refreshes = 0;
    resyncs = 0;
    flushes = 0;
    turnDone = 0;
    failures = 0;
    remote = false;
    ready = true;
    session = 's1';

    final noNotifications = SubagentNotifications(
      store: subagents,
      sessionFile: () => null,
      sessionId: () => session,
      inBackground: () => false,
      settings: () => null,
      refreshSettings: () async => null,
      notify: (
        int id,
        String title,
        String body, {
        String channel = '',
        Map<String, Object?>? launch,
        List<({String label, Map<String, Object?> launch})> actions = const [],
      }) async {},
      cancel: (int id) async {},
      translate: (s) => s,
    );
    records = HostRecords(
      events: events,
      subagents: subagents,
      subagentNotifications: noNotifications,
      models: models,
      jobs: jobs,
      features: features,
      followUps: followUps,
      memory: memory,
      transcript: transcript,
      sessionId: () => session,
      setTurnDone: () => turnDone++,
      translate: (s) => s,
      scheduleNotify: () => schedules++,
      notify: () => notifies++,
      addNotice: (text, {bool error = false}) => notices.add('$text|$error'),
      applyState: (s) => state = s,
      setVerifying: verifying.add,
      addRouting: (decision, router) => routing.add(decision),
      fillEntryIds: () async => fills++,
      refreshProviders: () async => refreshes++,
      resync: () async => resyncs++,
      flushOffline: () async => flushes++,
      isRemote: () => remote,
      isReady: () => ready,
      failHost: (code) => failures = code,
    );
  });

  test('a local exit fails a ready host once; remote or not-ready exits do not', () {
    records.apply({'type': 'exit', 'code': 3});
    expect(failures, 3);
    ready = false; // failHost moves the controller off ready
    records.apply({'type': 'exit', 'code': 4});
    expect(failures, 3, reason: 'not ready any more');

    ready = true;
    remote = true;
    records.apply({'type': 'exit', 'code': 5});
    expect(failures, 3, reason: 'on a server the link reconnects by itself');
  });

  test('resync reloads, and a gap-free reconnect flushes the offline queue', () {
    records.apply({'type': 'resync'});
    expect(resyncs, 1);

    records.apply({'type': 'reconnected', 'resync': false});
    expect(flushes, 1);
    records.apply({'type': 'reconnected', 'resync': true});
    expect(flushes, 1, reason: 'after a gap, resync flushes once the chat is loaded');
  });

  test('models_changed refreshes the picker and an error is a notice', () {
    records.apply({'type': 'models_changed'});
    expect(refreshes, 1);

    records.apply({'type': 'error', 'message': 'boom'});
    expect(notices.single, 'boom|true');
  });

  test('memory proposals reach the store; saved/refused are quiet notices', () {
    records.apply({
      'type': 'memory_proposal',
      'proposal': {'id': 'p1', 'text': 'fact'},
    });
    expect(memory.proposals['p1']?.text, 'fact');
    expect(notifies, 1);

    records.apply({
      'type': 'memory_saved',
      'entry': {'text': 'fact'},
    });
    records.apply({'type': 'memory_refused', 'reason': 'secret'});
    expect(notices, ['Remembered: fact|false', 'Not remembered: secret|false']);
  });

  test('verify and routing records only touch the open chat', () {
    records.apply({'type': 'verify', 'sessionId': 's1', 'phase': 'running', 'command': 'npm test'});
    records.apply({'type': 'verify', 'sessionId': 's2', 'phase': 'running', 'command': 'other'});
    records.apply({
      'type': 'routing',
      'sessionId': 's1',
      'decision': {'kind': 'route', 'turn': 0, 'model': 'm'},
    });
    records.apply({
      'type': 'routing',
      'sessionId': 's2',
      'decision': {'kind': 'route', 'turn': 1, 'model': 'n'},
    });

    expect(verifying, ['npm test']);
    expect(routing.single.turn, 0);
    expect(notifies, 2);
  });

  test('agent_done needs a numeric turn time and no retry', () {
    records.apply({'type': 'agent_done', 'turnMs': 1200});
    expect(turnDone, 1);
    expect(fills, 1);
    expect(schedules, 1);

    records.apply({'type': 'agent_done', 'turnMs': 1200, 'retrying': true});
    records.apply({'type': 'agent_done', 'turnMs': 'x'});
    expect(turnDone, 1);
  });

  test('prompt_queue reaches the follow-ups and a job updates the mirror', () {
    records.apply({
      'type': 'prompt_queue',
      'sessionId': 's1',
      'items': [
        {'id': 'q1', 'text': 'later'},
      ],
    });
    expect(followUps.queuedPrompts.single.id, 'q1');

    records.apply({
      'type': 'job',
      'job': {'id': 'j1', 'status': 'running', 'command': 'npm run build'},
    });
    expect(jobs['j1']!.running, isTrue);
    expect(features.jobsRunning, 1);
    expect(schedules, 1);
  });

  test('state is applied, and a subagent record reaches the store', () {
    records.apply({
      'type': 'state',
      'state': {'sessionId': 's2'},
    });
    expect(state['sessionId'], 's2');

    records.apply({
      'type': 'subagent_started',
      'subagent': {'id': 'sub1', 'status': 'running', 'parentSessionFile': 's1'},
    });
    expect(subagents['sub1'], isNotNull);
  });
}
