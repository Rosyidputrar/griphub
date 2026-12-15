// SessionStore is the open chat's identity/status/mode state after the ARS-03 session split. It is
// a plain state object; AgentController delegates its public fields to it.
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_client.dart';
import 'package:griphub_agent/agent/agent_controller.dart';
import 'package:griphub_agent/agent/models.dart';
import 'package:griphub_agent/agent/session_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('starts with the controller defaults', () {
    final s = SessionStore();
    expect(s.id, isNull);
    expect(s.name, isNull);
    expect(s.file, isNull);
    expect(s.cwd, '');
    expect(s.isChat, isFalse);
    expect(s.billingNotice, isNull);
    expect(s.busy, isFalse);
    expect(s.verifying, isNull);
    expect(s.turnStartedAt, isNull);
    expect(s.planMode, isFalse);
    expect(s.approvalMode, 'ask_risky');
    expect(s.smartRouter.enabled, isFalse);
    expect(s.routingLog, isEmpty);
    expect(s.autoRoutedTurns, isEmpty);
  });

  test('routing decisions mark the turns the smart router picked', () {
    final s = SessionStore()
      ..routingLog = [
        RoutingDecision({'kind': 'route', 'turn': 0}),
        RoutingDecision({'kind': 'escalate', 'turn': 1}),
        RoutingDecision({'kind': 'route', 'turn': 2}),
      ];
    expect(s.autoRoutedTurns, {0, 2});
  });

  test('AgentController delegates its session fields to the store', () {
    final agent = AgentController(AgentClient());
    addTearDown(agent.dispose);
    agent
      ..sessionId = 's'
      ..sessionName = 'Chat'
      ..sessionFile = 's.jsonl'
      ..cwd = '/w'
      ..isChat = true
      ..busy = true
      ..verifying = 'flutter test'
      ..turnStartedAt = DateTime.fromMillisecondsSinceEpoch(0)
      ..planMode = true
      ..approvalMode = 'auto'
      ..billingNotice = 'notice'
      ..smartRouter = const SmartRouterState(enabled: true)
      ..routingLog = [RoutingDecision({'kind': 'route', 'turn': 3})];
    expect(
      [
        agent.sessionId,
        agent.sessionName,
        agent.sessionFile,
        agent.cwd,
        agent.isChat,
        agent.busy,
        agent.verifying,
        agent.planMode,
        agent.approvalMode,
        agent.billingNotice,
        agent.smartRouter.enabled,
        agent.autoRoutedTurns,
      ],
      ['s', 'Chat', 's.jsonl', '/w', true, true, 'flutter test', true, 'auto', 'notice', true, {3}],
    );
    expect(agent.turnStartedAt?.millisecondsSinceEpoch, 0);
  });

  test('the identity/status fields stay writable, like the old controller fields', () {
    final s = SessionStore()
      ..id = 's'
      ..name = 'Chat'
      ..file = 's.jsonl'
      ..cwd = '/w'
      ..isChat = true
      ..busy = true
      ..verifying = 'flutter test'
      ..turnStartedAt = DateTime.fromMillisecondsSinceEpoch(0)
      ..planMode = true
      ..approvalMode = 'auto'
      ..billingNotice = 'notice';
    expect(
      [s.id, s.name, s.file, s.cwd, s.isChat, s.busy, s.verifying, s.planMode, s.approvalMode, s.billingNotice],
      ['s', 'Chat', 's.jsonl', '/w', true, true, 'flutter test', true, 'auto', 'notice'],
    );
    expect(s.turnStartedAt?.millisecondsSinceEpoch, 0);
  });
}
