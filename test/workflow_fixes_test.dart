// FUNC-B-06 and FUNC-B-08: the branch sheet fetches before listing branches, and the Linux container cannot be
// installed or removed while the agent (or a background job) is using it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/companion.dart';
import 'package:griphub_agent/ui/companion_screen.dart';
import 'package:griphub_agent/ui/container_screen.dart';
import 'package:griphub_agent/ui/git_screen.dart';
import 'package:griphub_agent/ui/kit.dart';
import 'package:griphub_agent/ui/settings_hub.dart';
import 'package:griphub_agent/ui/theme.dart';

import 'golden/harness.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('BranchSheet fetches the remote before it lists branches', (tester) async {
    final host = FakeHost();
    final agent = newAgent();
    host.answers['git_fetch'] = (_) => {'repo': true, 'branch': 'main', 'root': '/w', 'files': const []};
    host.answers['git_branches'] = (_) => [
      {'name': 'main', 'current': true},
      {'name': 'origin/feature', 'remote': true},
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(body: BranchSheet(features: agent.features)),
      ),
    );
    await _settle(tester);

    final types = host.commands.map((c) => c['type']).toList();
    final fetch = types.indexOf('git_fetch');
    final branches = types.indexOf('git_branches');
    expect(fetch, isNonNegative, reason: 'the remote is fetched before the list is trusted');
    expect(branches, isNonNegative);
    expect(fetch, lessThan(branches));
    expect(find.text('origin/feature'), findsOneWidget);
  });

  testWidgets('Install is disabled while the agent is working', (tester) async {
    final host = FakeHost();
    final agent = newAgent();
    host.answers['container_status'] = (_) => {'installed': false, 'enabled': false};
    agent.busy = true;

    tester.view.physicalSize = const Size(780, 2200);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: ContainerScreen(agent: agent),
      ),
    );
    await _settle(tester);

    expect(find.text('The agent is working. Stop it before changing the container.'), findsOneWidget);
    final install = tester.widget<PrimaryButton>(find.byType(PrimaryButton));
    expect(install.onPressed, isNull, reason: 'the install button is blocked, not merely warned about');
  });

  testWidgets('Settings shows the notification permission and opens Android settings when off (FUNC-C-06)', (
    tester,
  ) async {
    final host = FakeHost();
    host.methods['notificationsEnabled'] = (_) => false;
    host.methods['notificationSettings'] = (_) => null;

    await pumpLook(tester, const Look(), SettingsHub(agent: newAgent()), height: 2000);
    await _settle(tester);
    await tester.scrollUntilVisible(find.text('Notifications'), 500, scrollable: find.byType(Scrollable).first);
    await _settle(tester);

    expect(find.text('Off: tap to allow them in Android settings'), findsOneWidget);
    await tester.tap(find.text('Notifications'));
    await _settle(tester);
    expect(host.calls.where((c) => c.method == 'notificationSettings'), isNotEmpty);
  });

  testWidgets('the distro name and size do not overflow at 320 dp and 2x text (UI-10)', (tester) async {
    final host = FakeHost();
    host.answers['container_status'] = (_) => {'installed': false, 'enabled': false};
    await pumpLook(tester, const Look(width: 320, textScale: 2), ContainerScreen(agent: newAgent()));
    await _settle(tester);
    collectLayoutErrors(tester, 'container_distros');
  });

  testWidgets('"Start in the panel" does not capture without the overlay permission', (tester) async {
    final host = FakeHost();
    final agent = newAgent();
    host.methods['overlayPermission'] = (_) => false;
    host.methods['companionStart'] = (_) => true;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => startCompanion(context, agent, openPanel: true),
              child: const Text('start'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('start'));
    await _settle(tester);

    expect(host.calls.where((c) => c.method == 'companionStart'), isEmpty);
    expect(find.textContaining('display over other apps'), findsOneWidget);
  });

  testWidgets('the companion is stopped when the panel cannot open', (tester) async {
    final host = FakeHost();
    final agent = newAgent();
    host.methods['overlayPermission'] = (_) => true;
    host.methods['companionStart'] = (_) => true;
    host.methods['panelOpen'] = (_) => false;
    host.methods['companionStop'] = (_) => null;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => startCompanion(context, agent, openPanel: true),
              child: const Text('start'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('start'));
    await _settle(tester);

    expect(host.calls.where((c) => c.method == 'companionStop'), isNotEmpty);
    expect(ScreenCompanion.instance.active, isFalse);
    expect(find.textContaining('screen companion was stopped'), findsOneWidget);
  });
}
