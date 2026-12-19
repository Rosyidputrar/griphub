// UI-13: the content screens stay a readable 720 dp column on a wide screen instead of stretching edge to edge. Each
// case pumps a screen at 800 dp and checks that its scrolling body is 720 dp wide, with no overflow.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/integrations.dart';
import 'package:griphub_agent/ui/backup_screen.dart';
import 'package:griphub_agent/ui/box_screen.dart';
import 'package:griphub_agent/ui/changelog_screen.dart';
import 'package:griphub_agent/ui/companion_screen.dart';
import 'package:griphub_agent/ui/container_screen.dart';
import 'package:griphub_agent/ui/folder_picker.dart';
import 'package:griphub_agent/ui/i18n.dart';
import 'package:griphub_agent/ui/image_gen_screen.dart';
import 'package:griphub_agent/ui/image_settings_screen.dart';
import 'package:griphub_agent/ui/kit.dart';
import 'package:griphub_agent/ui/repos_screen.dart';
import 'package:griphub_agent/ui/server_screen.dart';
import 'package:griphub_agent/ui/settings_screen.dart';
import 'package:griphub_agent/ui/subagent_settings_screen.dart';
import 'package:griphub_agent/ui/theme.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'golden/harness.dart';

Future<void> settle(WidgetTester tester, [int n = 10]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// The wide body's column: 720 dp, with the phone's own width untouched (<720).
void expectWideWidth(WidgetTester tester, Finder body) {
  final rect = tester.getRect(body);
  expect(rect.width, closeTo(720, 1));
  expect(rect.left, closeTo(40, 1), reason: 'the 720 column is centred with a 40 dp inset');
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    applyLook(const Look());
    layoutErrors.clear();
  });

  testWidgets('Models & providers keeps its list at 720 dp', (tester) async {
    final host = FakeHost();
    host.answers['providers'] = (_) => [
      {'id': 'griphub', 'name': 'GripHub Router', 'configured': true, 'models': 3},
    ];
    host.answers['models'] = (_) => const [];
    await pumpLook(tester, const Look(width: 800), SettingsScreen(agent: newAgent()), height: 900);
    await settle(tester);
    collectLayoutErrors(tester, 'settings wide');
    expectWideWidth(tester, find.byType(ListView).first);
    expect(layoutErrors, isEmpty);
  });

  testWidgets('Linux container keeps its list at 720 dp', (tester) async {
    FakeHost().answers['container_status'] = (_) => {'installed': false, 'enabled': false};
    await pumpLook(tester, const Look(width: 800), ContainerScreen(agent: newAgent()), height: 1200);
    await settle(tester);
    collectLayoutErrors(tester, 'container wide');
    expectWideWidth(tester, find.byType(ListView).first);
    expect(layoutErrors, isEmpty);
  });

  testWidgets('Open a repository keeps its column at 720 dp', (tester) async {
    final host = FakeHost();
    host.answers['github_repos'] = (_) => [
      {'fullName': 'octo/hello', 'name': 'hello', 'description': 'A repository', 'language': 'Dart'},
    ];
    final agent = newAgent()..integrations.github = GithubAccount(const {'login': 'octo'});
    await pumpLook(tester, const Look(width: 800), ReposScreen(agent: agent), height: 900);
    await settle(tester);
    collectLayoutErrors(tester, 'repos wide');
    expectWideWidth(tester, find.byType(ListView).first);
    expect(layoutErrors, isEmpty);
  });

  testWidgets('Generate image keeps its scroll view at 720 dp', (tester) async {
    // The body is a CustomScrollView (a sliver list plus a lazy history grid), not a ListView.
    FakeHost();
    await pumpLook(tester, const Look(width: 800), ImageGenScreen(agent: newAgent()), height: 900);
    await settle(tester);
    collectLayoutErrors(tester, 'image gen wide');
    expect(find.byType(CustomScrollView), findsOneWidget);
    expectWideWidth(tester, find.byType(CustomScrollView));
    expect(layoutErrors, isEmpty);
  });

  testWidgets('Changelog keeps its version list at 720 dp', (tester) async {
    const text = '# Changelog\n\n## 1.0.2\n\n### Added\n- A change.\n\n## 1.0.1 (1 Januari 2026)\n\n### Fixed\n- A fix.\n';
    await pumpLook(
      tester,
      const Look(width: 800),
      ChangelogScreen(installed: '1.0.2', load: () async => text),
      height: 900,
    );
    await settle(tester);
    collectLayoutErrors(tester, 'changelog wide');
    expectWideWidth(tester, find.byType(ListView).first);
    expect(layoutErrors, isEmpty);
  });

  testWidgets('Screen companion keeps its list at 720 dp', (tester) async {
    FakeHost();
    await pumpLook(tester, const Look(width: 800), CompanionScreen(agent: newAgent()), height: 900);
    await settle(tester);
    collectLayoutErrors(tester, 'companion wide');
    expectWideWidth(tester, find.byType(ListView).first);
    expect(layoutErrors, isEmpty);
  });

  testWidgets('Choose a folder keeps its column and bottom bar at 720 dp', (tester) async {
    // The first ListView is the horizontal breadcrumb row, not the folder list: check that and the main
    // ListView.builder (last), which share the same 720 dp column, so the bottom "Open workspace" bar lines up too.
    final ws = Directory.systemTemp.createTempSync('gh-wide-');
    addTearDown(() => ws.deleteSync(recursive: true));
    Directory('${ws.path}/project').createSync();
    final host = FakeHost();
    host.methods['storageAccess'] = (_) => {'available': true, 'granted': true, 'root': '/storage/emulated/0'};
    final agent = newAgent()..info = {'workspace': ws.path};
    await pumpLook(tester, const Look(width: 800), FolderPicker(agent: agent), height: 700);
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    collectLayoutErrors(tester, 'folder picker wide');
    expect(find.text('project'), findsOneWidget);
    final lists = find.byType(ListView);
    expect(tester.getSize(lists.first).width, closeTo(720, 1));
    expect(tester.getSize(lists.last).width, closeTo(720, 1));
    final bar = tester.getRect(find.byType(PrimaryButton));
    expect(bar.left, closeTo(56, 1));
    expect(bar.right, closeTo(744, 1));
    expect(layoutErrors, isEmpty);
  });

  testWidgets('Subagent settings keeps its list at 720 dp', (tester) async {
    FakeHost();
    await pumpLook(tester, const Look(width: 800), SubagentSettingsScreen(agent: newAgent()), height: 1200);
    await settle(tester);
    collectLayoutErrors(tester, 'subagent settings wide');
    expectWideWidth(tester, find.byType(ListView).first);
    expect(layoutErrors, isEmpty);
  });

  testWidgets('Pictures keeps its list at 720 dp', (tester) async {
    final host = FakeHost();
    host.answers['image_usage'] = (_) => {'count': 0, 'credits': 0, 'models': const []};
    await pumpLook(tester, const Look(width: 800), ImageSettingsScreen(agent: newAgent()), height: 1200);
    await settle(tester);
    collectLayoutErrors(tester, 'image settings wide');
    expectWideWidth(tester, find.byType(ListView).first);
    expect(layoutErrors, isEmpty);
  });

  testWidgets("The agent's box keeps its list at 720 dp", (tester) async {
    final host = FakeHost();
    host.answers['container_status'] = (_) => {'kind': 'podman', 'available': true, 'installed': false, 'state': 'none'};
    await pumpLook(
      tester,
      const Look(width: 800),
      BoxScreen(agent: newAgent(), refreshEvery: const Duration(hours: 1)),
      height: 900,
    );
    await settle(tester);
    collectLayoutErrors(tester, 'box wide');
    expectWideWidth(tester, find.byType(ListView).first);
    expect(layoutErrors, isEmpty);
  });

  testWidgets('Server agent keeps its list at 720 dp', (tester) async {
    // No server is configured: the screen still renders its body ListView (the setup steps), with no host calls.
    FakeHost();
    await pumpLook(tester, const Look(width: 800), ServerScreen(agent: newAgent()), height: 900);
    await settle(tester);
    collectLayoutErrors(tester, 'server wide');
    expectWideWidth(tester, find.byType(ListView).first);
    expect(layoutErrors, isEmpty);
  });

  testWidgets('auto backup actions wrap instead of overflowing at 360 dp / 1.3x', (tester) async {
    final host = FakeHost();
    host.answers['auto_backup_status'] = (_) => {
      'enabled': true,
      'backups': [
        {'at': 1700000000000, 'size': 2048},
      ],
      'dir': '/storage/GripHub/auto',
    };
    await pumpLook(tester, const Look(width: 360, textScale: 1.3), BackupScreen(agent: newAgent()), height: 1200);
    await settle(tester);
    collectLayoutErrors(tester, 'auto backup narrow');
    expect(find.text('Back up now'), findsOneWidget);
    expect(find.text('Recovery code'), findsOneWidget);
    expect(layoutErrors, isEmpty);
  });

  testWidgets('image generation chips ellipsize rather than overflow at 411 dp / 2x', (tester) async {
    final host = FakeHost();
    host.answers['custom_providers'] = (_) => <Object>[];
    await pumpLook(tester, const Look(width: 411, textScale: 2.0), ImageGenScreen(agent: newAgent()), height: 1600);
    await settle(tester);
    collectLayoutErrors(tester, 'image chips 2x');
    expect(find.text('gemini-3.1-flash-image'), findsOneWidget);
    expect(layoutErrors, isEmpty);
  });

  testWidgets('the provider card keeps its Connected status and chevron at 320 dp / 1.3x', (tester) async {
    final host = FakeHost();
    host.answers['providers'] = (_) => [
      {'id': 'griphub', 'name': 'GripHub Router', 'configured': true, 'models': 3},
    ];
    host.answers['models'] = (_) => const [];
    await pumpLook(
      tester,
      const Look(width: 320, textScale: 1.3),
      SettingsScreen(agent: newAgent()),
      height: 900,
    );
    await settle(tester);
    collectLayoutErrors(tester, 'provider card narrow');
    final card = find.byType(SurfaceCard).first;
    expect(find.descendant(of: card, matching: find.textContaining('Connected')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.byIcon(LucideIcons.chevronRight)), findsOneWidget);
    // The name keeps room for itself: not the one-character-per-line squeeze a Pill beside the chevron caused.
    final title = tester.getSize(find.text('GripHub Router').first);
    expect(title.width, greaterThan(100));
    expect(layoutErrors, isEmpty);
  });

  testWidgets('the container distro blurbs are Indonesian', (tester) async {
    FakeHost().answers['container_status'] = (_) => {'installed': false, 'enabled': false};
    await pumpLook(tester, const Look(language: 'id', width: 390), ContainerScreen(agent: newAgent()), height: 1200);
    await settle(tester);
    expect(
      find.text('apt, glibc. Paling kompatibel: pip wheel, modul native Node.'),
      findsOneWidget,
    );
    expect(
      find.text('apk, musl. Kecil dan cepat; sebagian binary pra-bangun tidak jalan.'),
      findsOneWidget,
    );
    expect(find.text('apt, glibc. Best compatibility: pip wheels, Node native modules.'), findsNothing);
  });

  test('tr() localizes the two container blurbs', () {
    Appearance.instance.language = 'id';
    addTearDown(() => Appearance.instance.language = 'en');
    expect(tr('apt, glibc. Best compatibility: pip wheels, Node native modules.'), 'apt, glibc. Paling kompatibel: pip wheel, modul native Node.');
    expect(tr("apk, musl. Tiny and fast; some prebuilt binaries won't run."), 'apk, musl. Kecil dan cepat; sebagian binary pra-bangun tidak jalan.');
  });
}
