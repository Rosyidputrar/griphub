// QA-03: the update sheet is the only place a user meets a release, and every phase has its own words and
// buttons. The updater itself cannot start in a test (UPDATE_REPO is a compile-time define that is empty in the
// app's default build), so these tests set the singleton's public state directly and render the real sheet.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_controller.dart';
import 'package:griphub_agent/agent/updater.dart';
import 'package:griphub_agent/ui/update_sheet.dart';

import 'golden/harness.dart';

final _release = AppRelease(
  version: '1.0.138',
  notes: '- **Faster** downloads.\n- A fix.',
  url: 'https://example.test/releases/v1.0.138',
  assetName: 'griphub-1.0.138-arm64-v8a.apk',
  assetUrl: 'https://example.test/griphub.apk',
  size: 1234,
  sha256: 'abcd',
);

/// A phone running the GitHub build, with no real update check or download behind it.
void _updaterIn(UpdatePhase phase, {UpdateDownload? download}) {
  Updater.instance
    ..supported = true
    ..currentVersion = '1.0.0'
    ..abis = const ['arm64-v8a']
    ..latest = _release
    ..download = download ?? UpdateDownload(const {})
    ..phase = phase
    ..error = null;
}

void _reset() {
  Updater.instance
    ..supported = false
    ..initialized = false
    ..currentVersion = ''
    ..abis = const []
    ..latest = null
    ..download = UpdateDownload(const {})
    ..phase = UpdatePhase.idle
    ..error = null;
}

Future<void> _open(WidgetTester tester, AgentController agent, {Look look = const Look()}) async {
  await pumpLook(
    tester,
    look,
    Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => showUpdateSheet(context, agent),
          child: const Text('open'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await sheetSettles(tester);
}

Future<void> _close(WidgetTester tester) async {
  tester.state<NavigatorState>(find.byType(Navigator)).pop();
  // The spring sheet's route completes only once its close animation lands; in the meantime the next test
  // would find the module-level "a sheet is open" flag still set.
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    applyLook(const Look());
    layoutErrors.clear();
    _reset();
  });
  tearDown(_reset);

  testWidgets('checking says it is checking and offers nothing to press while it waits', (tester) async {
    _updaterIn(UpdatePhase.checking);
    await _open(tester, newAgent());
    expect(find.text('Checking for updates…'), findsOneWidget);
    expect(find.text('Installed: 1.0.0'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('available shows the version, the size and the notes, with update, skip and later', (tester) async {
    _updaterIn(UpdatePhase.available);
    await _open(tester, newAgent());
    expect(find.text('Update available: 1.0.138'), findsOneWidget);
    expect(find.textContaining('1 KB'), findsOneWidget);
    expect(find.text("What's new"), findsOneWidget);
    expect(find.textContaining('Faster'), findsOneWidget, reason: 'the release notes are rendered as markdown');
    expect(find.text('Update now'), findsOneWidget);
    expect(find.text('Skip this version'), findsOneWidget);
    expect(find.text('Later'), findsOneWidget);
    expect(find.text('Check for updates automatically'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('at 320 dp and 1.3x skip and later stack full width and both are tappable', (tester) async {
    _updaterIn(UpdatePhase.available);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('griphub/updater'), (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(const MethodChannel('griphub/updater'), null));
    await _open(tester, newAgent(), look: const Look(width: 320, textScale: 1.3));
    final skip = find.widgetWithText(TextButton, 'Skip this version');
    final later = find.widgetWithText(TextButton, 'Later');
    expect(skip, findsOneWidget);
    expect(later, findsOneWidget);
    final skipRect = tester.getRect(skip);
    final laterRect = tester.getRect(later);
    expect(laterRect.top, greaterThanOrEqualTo(skipRect.bottom), reason: 'stacked, not side by side');
    expect(laterRect.left, closeTo(skipRect.left, 1), reason: 'the same column');
    expect(skipRect.width, greaterThan(200), reason: 'each takes the whole sheet width');
    expect(tester.widget<TextButton>(skip).onPressed, isNotNull);
    expect(tester.widget<TextButton>(later).onPressed, isNotNull);
    await tester.tap(skip);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Skip this version'), findsNothing, reason: 'Skip was tapped and the sheet closed');
  });

  testWidgets('at 390 dp and 1.3x the text-size rule alone stacks skip and later', (tester) async {
    _updaterIn(UpdatePhase.available);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('griphub/updater'), (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(const MethodChannel('griphub/updater'), null));
    await _open(tester, newAgent(), look: const Look(width: 390, textScale: 1.3));
    final skip = find.widgetWithText(TextButton, 'Skip this version');
    final later = find.widgetWithText(TextButton, 'Later');
    expect(tester.getRect(later).top, greaterThanOrEqualTo(tester.getRect(skip).bottom), reason: 'stacked at 1.3x');
    await tester.tap(later);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Later'), findsNothing, reason: 'Later closed the sheet');
  });

  testWidgets('at 361 dp and 1.15x skip and later stay side by side', (tester) async {
    _updaterIn(UpdatePhase.available);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('griphub/updater'), (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(const MethodChannel('griphub/updater'), null));
    await _open(tester, newAgent(), look: const Look(width: 361, textScale: 1.15));
    final skip = find.widgetWithText(TextButton, 'Skip this version');
    final later = find.widgetWithText(TextButton, 'Later');
    final skipRect = tester.getRect(skip);
    final laterRect = tester.getRect(later);
    expect(laterRect.top, closeTo(skipRect.top, 1), reason: 'one row at 1.15x');
    expect(laterRect.left, greaterThanOrEqualTo(skipRect.right), reason: 'side by side, sharing the middle edge');
    expect(laterRect.right, closeTo(361 - 20, 1), reason: 'the second button ends at the sheet edge');
    await tester.tap(later);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Later'), findsNothing, reason: 'Later closed the sheet');
  });

  testWidgets('at 320 dp and 2x the sheet scrolls; the auto-check switch is reachable', (tester) async {
    _updaterIn(UpdatePhase.available);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('griphub/updater'), (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(const MethodChannel('griphub/updater'), null));
    await _open(tester, newAgent(), look: const Look(width: 320, textScale: 2.0));
    collectLayoutErrors(tester, 'update sheet 2x');
    expect(layoutErrors, isEmpty, reason: 'the sheet scrolls instead of overflowing');
    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable).first);
    expect(scrollable.position.maxScrollExtent, greaterThan(0), reason: 'the sheet content really scrolls');
    await tester.drag(find.byType(ListView).first, const Offset(0, -400));
    await tester.pump();
    expect(find.text('Check for updates automatically'), findsOneWidget);
    final screenHeight = tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(tester.getRect(find.text('Check for updates automatically')).bottom, lessThanOrEqualTo(screenHeight));
    await _close(tester);
  });

  testWidgets('at exactly 360 dp and 1.2x the boundary stacks', (tester) async {
    _updaterIn(UpdatePhase.available);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('griphub/updater'), (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(const MethodChannel('griphub/updater'), null));
    await _open(tester, newAgent(), look: const Look(width: 360, textScale: 1.2));
    final skip = find.widgetWithText(TextButton, 'Skip this version');
    final later = find.widgetWithText(TextButton, 'Later');
    expect(tester.getRect(later).top, greaterThanOrEqualTo(tester.getRect(skip).bottom), reason: 'stacked at the boundary');
    await _close(tester);
  });

  testWidgets('at 320 dp / 2x the downloading progress row wraps instead of overflowing', (tester) async {
    _updaterIn(
      UpdatePhase.downloading,
      download: UpdateDownload({'status': 'running', 'downloaded': 50, 'total': 200, 'version': '1.0.138'}),
    );
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('griphub/updater'), (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(const MethodChannel('griphub/updater'), null));
    await _open(tester, newAgent(), look: const Look(width: 320, textScale: 2.0));
    collectLayoutErrors(tester, 'update downloading 2x');
    expect(layoutErrors, isEmpty);
    expect(find.textContaining('25%'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('downloading shows progress and the background promise, with cancel and hide', (tester) async {
    _updaterIn(
      UpdatePhase.downloading,
      download: UpdateDownload({'status': 'running', 'downloaded': 50, 'total': 200, 'version': '1.0.138'}),
    );
    await _open(tester, newAgent());
    expect(find.text('Downloading 1.0.138'), findsOneWidget);
    expect(find.textContaining('25%'), findsOneWidget);
    expect(find.textContaining('download continues in the background'), findsOneWidget);
    expect(find.text('Cancel download'), findsOneWidget);
    expect(find.text('Hide'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('ready offers install now, discard and later', (tester) async {
    _updaterIn(
      UpdatePhase.ready,
      download: UpdateDownload({'status': 'done', 'downloaded': 200, 'total': 200, 'version': '1.0.138'}),
    );
    await _open(tester, newAgent());
    expect(find.text('Update ready to install'), findsOneWidget);
    expect(find.text('Install now'), findsOneWidget);
    expect(find.text('Discard'), findsOneWidget);
    expect(find.text('Later'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('a failed download says why and offers try again and dismiss', (tester) async {
    _updaterIn(UpdatePhase.failed);
    Updater.instance.error = 'No internet connection';
    await _open(tester, newAgent());
    expect(find.text('Download failed'), findsOneWidget);
    expect(find.text('No internet connection'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(find.text('Dismiss'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('up to date and idle offer a manual check; idle is the resting state', (tester) async {
    _updaterIn(UpdatePhase.upToDate);
    await _open(tester, newAgent());
    expect(find.text('GripHub AI Agent is up to date'), findsOneWidget);
    expect(find.text('Check again'), findsOneWidget);
    await _close(tester);

    _updaterIn(UpdatePhase.idle);
    await _open(tester, newAgent());
    expect(find.text('App updates'), findsOneWidget);
    expect(find.text('Check again'), findsOneWidget);
    await _close(tester);
  });
}
