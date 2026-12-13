// FUNC-B-03: after a clone, the chat must open on the root route. The repository screen is popped first, so the
// navigation is kept in one helper (openRepoChat) that takes the navigator before the pop and can be tested here.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_controller.dart';
import 'package:griphub_agent/ui/chat_screen.dart';
import 'package:griphub_agent/ui/repos_screen.dart';
import 'package:griphub_agent/ui/theme.dart';

import 'golden/harness.dart';

/// The routes on the navigator, so the test can tell a replaced stack from a missing one.
class _RouteLog extends NavigatorObserver {
  final routes = <Route<dynamic>>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => routes.add(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => routes.remove(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => routes.remove(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute != null) routes.remove(oldRoute);
    if (newRoute != null) routes.add(newRoute);
  }
}

/// Stands in for ReposScreen at the moment its clone finishes; pressing the button is the clone's continuation.
class _AfterClone extends StatelessWidget {
  const _AfterClone({required this.agent});
  final AgentController agent;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: TextButton(
        onPressed: () => openRepoChat(context, agent),
        child: const Text('clone finished'),
      ),
    ),
  );
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('opening a cloned repository replaces its screen with the chat on the root route', (tester) async {
    FakeHost(); // inside the fake-async zone: ChatScreen's first commands need an answer
    final agent = newAgent();
    final log = _RouteLog();

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        navigatorObservers: [log],
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => _AfterClone(agent: agent)),
              ),
              child: const Text('open repos'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open repos'));
    await settle(tester);
    expect(find.byType(_AfterClone), findsOneWidget);

    await tester.tap(find.text('clone finished'));
    await settle(tester);

    expect(find.byType(_AfterClone), findsNothing);
    expect(find.byType(ChatScreen), findsOneWidget);
    // Home stays underneath the chat: the screen was popped once and the chat pushed on top, not the whole stack lost.
    expect(log.routes, hasLength(2));
    expect(log.routes.first.settings.name, '/');
  });
}
