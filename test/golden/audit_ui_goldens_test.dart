// Goldens for the screens the UI audit changed but had no committed picture of: Git's commit row, Web & DNS,
// Models & providers, the message menu, the Projects tab and onboarding. They pin the fixed layouts (a commit row
// that wraps instead of overflowing, the provider card at 1.3x text, ...) so the next regression is visible.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/updater.dart';
import 'package:griphub_agent/ui/editor_screen.dart';
import 'package:griphub_agent/ui/git_screen.dart';
import 'package:griphub_agent/ui/home_shell.dart';
import 'package:griphub_agent/ui/i18n.dart';
import 'package:griphub_agent/ui/message_menu.dart';
import 'package:griphub_agent/ui/message_views.dart';
import 'package:griphub_agent/ui/network_screen.dart';
import 'package:griphub_agent/ui/onboarding.dart';
import 'package:griphub_agent/ui/settings_screen.dart';
import 'package:griphub_agent/ui/update_sheet.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'harness.dart';

Future<void> frames(WidgetTester tester, [int n = 8]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Host replies (settings_get, providers, projects, ...) arrive on the real event loop, not the fake clock.
Future<void> settle(WidgetTester tester, [int n = 10]) async {
  for (var i = 0; i < n; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    applyLook(const Look());
    layoutErrors.clear();
  });

  group('Git main', () {
    Map<String, dynamic> status() => {
      'repo': true,
      'root': '/workspace/site',
      'branch': 'main',
      'upstream': 'origin/main',
      'ahead': 2,
      'behind': 1,
      'remote': 'https://github.com/akun1/site.git',
      'files': [
        {'path': 'lib/ui/git_screen.dart', 'code': 'M ', 'staged': true, 'unstaged': false, 'untracked': false},
        {'path': 'lib/ui/kit.dart', 'code': ' M', 'staged': false, 'unstaged': true, 'untracked': false},
        {'path': 'test/golden/audit_ui_goldens_test.dart', 'code': '??', 'staged': false, 'unstaged': false, 'untracked': true},
      ],
    };

    for (final look in const [Look(), Look(dark: true, language: 'id'), Look(language: 'id', width: 320, textScale: 1.3)]) {
      testWidgets('golden: git main ${look.name}', (tester) async {
        final host = FakeHost();
        host.answers['git_status'] = (_) => status();
        host.answers['git_log'] = (_) => const [];
        final agent = newAgent()..cwd = '/workspace/site';
        await pumpLook(tester, look, GitScreen(agent: agent));
        await settle(tester);
        collectLayoutErrors(tester, 'git ${look.name}');
        expect(find.text('Commit'), findsOneWidget, reason: 'the commit row is on screen');
        await expectLater(find.byType(MaterialApp), matchesGoldenFile(golden('git_main_${look.name}')));
      });
    }
  });

  group('Web & DNS', () {
    for (final look in const [Look(), Look(dark: true, language: 'id')]) {
      testWidgets('golden: network ${look.name}', (tester) async {
        FakeHost();
        await pumpLook(tester, look, NetworkScreen(agent: newAgent()));
        await settle(tester);
        collectLayoutErrors(tester, 'network ${look.name}');
        expect(find.textContaining('1.1.1.1'), findsWidgets, reason: 'the DNS choices are out');
        await expectLater(find.byType(MaterialApp), matchesGoldenFile(golden('network_${look.name}')));
      });
    }
  });

  group('Models & providers', () {
    for (final look in const [Look(), Look(dark: true, language: 'id'), Look(language: 'id', width: 320, textScale: 1.3)]) {
      testWidgets('golden: models & providers ${look.name}', (tester) async {
        final host = FakeHost();
        host.answers['providers'] = (_) => [
          {'id': 'griphub', 'name': 'GripHub Router', 'configured': true, 'models': 3},
        ];
        host.answers['models'] = (_) => const [];
        final agent = newAgent()
          ..info = {
            'version': '0.62.1',
            'node': 'v22.11.0',
            'workspace': '/workspace/ws',
            'agentDir': '/workspace/.griphub',
          };
        await pumpLook(tester, look, SettingsScreen(agent: agent));
        await settle(tester);
        collectLayoutErrors(tester, 'models ${look.name}');
        expect(find.text('GripHub Router'), findsOneWidget);
        await expectLater(find.byType(MaterialApp), matchesGoldenFile(golden('models_providers_${look.name}')));
      });
    }
  });

  group('Message menu', () {
    for (final look in const [
      Look(),
      Look(dark: true, language: 'id'),
      Look(language: 'id', width: 320, textScale: 1.3),
    ]) {
      testWidgets('golden: message menu ${look.name}', (tester) async {
        FakeHost();
        await pumpLook(
          tester,
          look,
          Scaffold(
            body: Stack(
              children: [
                Positioned(
                  top: 140,
                  right: 16,
                  width: 300,
                  child: Builder(
                    builder: (bubbleContext) => GestureDetector(
                      onLongPress: () => showMessageMenu(
                        bubbleContext,
                        bubble: const UserBubble('Perbaiki login yang gagal di HP baru.'),
                        // The chat passes these through tr() (chat_screen.dart _userMenu).
                        actions: [
                          MessageAction('copy', tr('Copy'), LucideIcons.copy),
                          MessageAction('edit', tr('Edit & resend'), LucideIcons.pencil),
                          MessageAction('fork', tr('Fork from here'), LucideIcons.gitFork),
                        ],
                      ),
                      child: const UserBubble('Perbaiki login yang gagal di HP baru.'),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        await tester.longPress(find.byType(UserBubble).first);
        for (var i = 0; i < 20 && find.text(tr('Copy')).evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.text(tr('Copy')), findsOneWidget, reason: 'the menu is out');
        // The route's 240 ms fade/scale, frame by frame, after the menu is out.
        await frames(tester);
        collectLayoutErrors(tester, 'message menu ${look.name}');
        // The overlay, not the Scaffold: the menu is pushed on top of it.
        await expectLater(find.byType(Overlay).first, matchesGoldenFile(golden('message_menu_${look.name}')));
      });
    }
  });

  group('Projects tab', () {
    for (final look in const [Look(), Look(dark: true, language: 'id')]) {
      testWidgets('golden: projects tab ${look.name}', (tester) async {
        final host = FakeHost();
        host.answers['integrations'] = (_) => {
          'github': {'login': 'akun1', 'name': 'Akun Satu', 'avatarUrl': null, 'expired': false},
          'vercel': null,
          'cloudflare': null,
          'ssh': {'publicKey': null, 'hosts': const []},
        };
        host.answers['projects'] = (_) => [
          {'name': 'kedai-kopi', 'path': '/ws/kedai-kopi', 'git': true, 'branch': 'main', 'remote': 'https://github.com/akun1/kedai-kopi.git'},
        ];
        host.answers['skills_search'] = (_) => const [];
        final agent = newAgent()..info = {'workspace': '/ws'};
        await pumpLook(tester, look, HomeShell(agent: agent));
        await frames(tester);
        await tester.tap(find.byIcon(LucideIcons.folders).first);
        await settle(tester, 12);
        collectLayoutErrors(tester, 'projects ${look.name}');
        expect(find.text('kedai-kopi'), findsOneWidget, reason: 'the Projects tab is showing');
        await expectLater(find.byType(MaterialApp), matchesGoldenFile(golden('projects_tab_${look.name}')));
      });
    }
  });

  group('Onboarding', () {
    for (final look in const [Look(), Look(language: 'id', width: 320, textScale: 1.3)]) {
      testWidgets('golden: onboarding ${look.name}', (tester) async {
        FakeHost();
        await pumpLook(tester, look, OnboardingScreen(agent: newAgent()));
        await settle(tester);
        // The brand logo is read from the asset bundle: without this the slide can be gold without it.
        await loadImages(tester);
        collectLayoutErrors(tester, 'onboarding ${look.name}');
        expect(find.text('GripHub AI Agent'), findsOneWidget);
        await expectLater(find.byType(MaterialApp), matchesGoldenFile(golden('onboarding_${look.name}')));
      });
    }
  });

  group('Editor', () {
    late Directory dir;
    setUp(() {
      // A fixed folder, so the path in the app bar (and therefore the golden) does not depend on the host's temp dir.
      dir = Directory('/tmp/griphub-golden-editor');
      if (dir.existsSync()) dir.deleteSync(recursive: true);
      dir.createSync(recursive: true);
    });
    tearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    testWidgets('golden: editor narrow light_id_x1.3_w320', (tester) async {
      FakeHost();
      const name = 'main.dart';
      final file = File('${dir.path}/$name')..writeAsStringSync('void main() {\n  print(\'halo\');\n}\n');
      await pumpLook(
        tester,
        const Look(language: 'id', width: 320, textScale: 1.3),
        EditorScreen(agent: newAgent()..cwd = dir.path, path: file.path),
      );
      await settle(tester, 12);
      collectLayoutErrors(tester, 'editor narrow');
      // The full name, with room for it: the other actions are in the overflow menu here.
      expect(find.text(name), findsOneWidget);
      expect(find.byTooltip(tr('Save')), findsOneWidget);
      expect(find.byTooltip(tr('Undo')), findsNothing);
      expect(find.byTooltip(tr('Redo')), findsNothing);
      expect(find.byTooltip(tr('Find')), findsNothing);
      expect(find.byIcon(LucideIcons.ellipsisVertical), findsOneWidget);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile(golden('editor_narrow_light_id_x1.3_w320')),
      );
    });
  });

  group('Update sheet', () {
    tearDown(_resetUpdater);

    testWidgets('golden: update sheet narrow light_id_x1.3_w320', (tester) async {
      FakeHost();
      _updaterIn(UpdatePhase.available);
      await pumpLook(
        tester,
        const Look(language: 'id', width: 320, textScale: 1.3),
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showUpdateSheet(context, newAgent()),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await sheetSettles(tester);
      collectLayoutErrors(tester, 'update sheet narrow');
      expect(find.textContaining(tr('Update available')), findsOneWidget);
      expect(find.text(tr('Update now')), findsOneWidget);
      // The sheet is a route over the scaffold: the overlay is what shows it.
      await expectLater(
        find.byType(Overlay).first,
        matchesGoldenFile(golden('update_sheet_narrow_light_id_x1.3_w320')),
      );
      // Close it and let the route finish, so the module-level "a sheet is open" flag clears for the next test.
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    });
  });
}

final _release = AppRelease(
  version: '1.0.138',
  notes: '- **Unduh lebih cepat**.\n- Perbaikan.',
  url: 'https://example.test/releases/v1.0.138',
  assetName: 'griphub-1.0.138-arm64-v8a.apk',
  assetUrl: 'https://example.test/griphub.apk',
  size: 1234,
  sha256: 'abcd',
);

/// A phone running the GitHub build with an update waiting (as test/update_sheet_test.dart sets it).
void _updaterIn(UpdatePhase phase) {
  Updater.instance
    ..supported = true
    ..currentVersion = '1.0.0'
    ..abis = const ['arm64-v8a']
    ..latest = _release
    ..download = UpdateDownload(const {})
    ..phase = phase
    ..error = null;
}

void _resetUpdater() {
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
