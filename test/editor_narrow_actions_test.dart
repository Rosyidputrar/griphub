import 'dart:io';

import 'package:griphub_agent/agent/agent_client.dart';
import 'package:griphub_agent/agent/agent_controller.dart';
import 'package:griphub_agent/ui/editor_screen.dart';
import 'package:griphub_agent/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// The editor's app-bar actions: five icons leave the title about 60 px at 320 dp and 1.3x, so the less-used ones move
/// into the overflow menu there.
void main() {
  late Directory dir;
  late AgentController agent;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('editor_narrow_actions_test_');
  });
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> open(WidgetTester tester, {required double width, required double textScale}) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      const EventChannel('griphub/agent/events'),
      MockStreamHandler.inline(onListen: (_, s) {}, onCancel: (_) {}),
    );
    messenger.setMockMethodCallHandler(const MethodChannel('griphub/agent'), (call) async => null);
    addTearDown(() {
      messenger.setMockStreamHandler(const EventChannel('griphub/agent/events'), null);
      messenger.setMockMethodCallHandler(const MethodChannel('griphub/agent'), null);
    });
    agent = AgentController(AgentClient())..info = {'workspace': dir.path};
    final file = File('${dir.path}/main.dart');
    file.writeAsStringSync('one\ntwo\nthree\n');
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: EditorScreen(agent: agent, path: file.path),
      ),
    );
    await settle(tester);
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byIcon(LucideIcons.ellipsisVertical));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  testWidgets('at 390 dp and 1x the four action icons stay in the app bar', (tester) async {
    await open(tester, width: 390, textScale: 1);
    expect(find.byTooltip('Undo'), findsOneWidget);
    expect(find.byTooltip('Redo'), findsOneWidget);
    expect(find.byTooltip('Find'), findsOneWidget);
    expect(find.byTooltip('Save'), findsOneWidget);
    expect(find.byIcon(LucideIcons.ellipsisVertical), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('at 320 dp and 1x the find bar gives the field a row of its own', (tester) async {
    await open(tester, width: 320, textScale: 1);
    await openMenu(tester);
    await tester.tap(find.text('Find'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.getSize(find.byType(TextField).last).width, greaterThan(150));
    expect(tester.getSize(find.byType(TextField).last).height, greaterThanOrEqualTo(48));
    final close = tester.getSemantics(find.byTooltip('Close')).rect;
    expect(close.width, greaterThanOrEqualTo(48));
    expect(close.height, greaterThanOrEqualTo(48));
    expect(tester.takeException(), isNull);
  });

  testWidgets('at 500 dp and 1.3x the find bar still gives the field two rows', (tester) async {
    await open(tester, width: 500, textScale: 1.3);
    await tester.tap(find.byTooltip('Find'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.getSize(find.byType(TextField).last).width, greaterThan(300));
    final close = tester.getSemantics(find.byTooltip('Close')).rect;
    expect(close.width, greaterThanOrEqualTo(48));
    expect(tester.takeException(), isNull);
  });

  testWidgets('at 400 dp and 1x the find bar still gives the field two rows', (tester) async {
    await open(tester, width: 400, textScale: 1);
    await tester.tap(find.byTooltip('Find'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.getSize(find.byType(TextField).last).width, greaterThan(200));
    expect(tester.takeException(), isNull);
  });

  testWidgets('at 390 dp and 1.15x the back button plus icons no longer squeeze the title', (tester) async {
    await open(tester, width: 390, textScale: 1.15);
    expect(find.byTooltip('Undo'), findsNothing);
    expect(find.byTooltip('Save'), findsOneWidget);
    expect(tester.getSize(find.text('main.dart')).width, greaterThan(100));
    expect(tester.takeException(), isNull);
  });

  testWidgets('at 390 dp and 1.3x the text size alone collapses the actions and keeps the title readable', (tester) async {
    await open(tester, width: 390, textScale: 1.3);
    expect(find.byTooltip('Undo'), findsNothing);
    expect(find.byTooltip('Find'), findsNothing);
    expect(find.byTooltip('Save'), findsOneWidget);
    expect(tester.getSize(find.text('main.dart')).width, greaterThan(100));
    expect(tester.takeException(), isNull);
  });

  testWidgets('at 379 dp and 1x the actions collapse rather than squeezing the title', (tester) async {
    await open(tester, width: 379, textScale: 1);
    expect(find.byTooltip('Undo'), findsNothing);
    expect(find.byTooltip('Save'), findsOneWidget);
    expect(tester.getSize(find.text('main.dart')).width, greaterThan(100));
    expect(tester.takeException(), isNull);
  });

  testWidgets('at 320 dp and 1.3x only Save and the menu remain, and Find still opens the find bar', (tester) async {
    await open(tester, width: 320, textScale: 1.3);
    expect(find.text('main.dart'), findsOneWidget);
    expect(tester.getSize(find.text('main.dart')).width, greaterThan(100), reason: 'the name is readable, not clipped');
    expect(find.byTooltip('Undo'), findsNothing);
    expect(find.byTooltip('Redo'), findsNothing);
    expect(find.byTooltip('Find'), findsNothing);
    expect(find.byTooltip('Save'), findsOneWidget);
    expect(find.byIcon(LucideIcons.ellipsisVertical), findsOneWidget);
    expect(tester.takeException(), isNull, reason: 'the title and the two actions fit at 320/1.3');

    await openMenu(tester);
    expect(find.text('Undo'), findsOneWidget);
    expect(find.text('Redo'), findsOneWidget);
    expect(find.text('Find'), findsOneWidget);
    await tester.tap(find.text('Find'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byTooltip('Close'), findsOneWidget, reason: 'the find bar is open');
    final close = tester.getSemantics(find.byTooltip('Close')).rect;
    expect(close.width, greaterThanOrEqualTo(48), reason: 'the compact bar keeps a 48 dp tap target');
    expect(close.height, greaterThanOrEqualTo(48));
    expect(tester.getSize(find.byType(TextField).last).width, greaterThan(60), reason: 'the field has room');
    final matchCase = tester.getSemantics(find.bySemanticsLabel('Match case'));
    expect(matchCase.getSemanticsData().hasAction(SemanticsAction.tap), isTrue, reason: 'screen readers can toggle it');
    expect(tester.getSemantics(find.bySemanticsLabel('Regular expression')).getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    expect(tester.takeException(), isNull);
  });
}
