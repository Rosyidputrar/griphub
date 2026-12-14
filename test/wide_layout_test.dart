// UI-13: on a tablet the main list screens keep their body at 720 dp instead of stretching every row edge to edge.
// Below 720 ContentWidth changes nothing, so phone layouts stay as they were (test/golden pins those).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/ui/backup_screen.dart';
import 'package:griphub_agent/ui/files_screen.dart';
import 'package:griphub_agent/ui/git_screen.dart';
import 'package:griphub_agent/ui/network_screen.dart';
import 'package:griphub_agent/ui/sync_screen.dart';

import 'golden/harness.dart';

/// Wider than ContentWidth's 720, narrow enough to keep the phone/tablet breakpoint's single column.
const wide = Look(width: 800);

void main() {
  setUpAll(loadAppFonts);
  setUp(() => layoutErrors.clear());

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// The first ListView is the screen's main content list on every screen here except Files, whose breadcrumbs and sort
  /// bar are horizontal ListViews as well; there the list inside its [RefreshIndicator] is used. For Git the main list
  /// is the Changes tab's list, inside the content Column that also holds the bottom commit bar, so both share the edge.
  void expectBodyWidth(WidgetTester tester, String screen, {Finder? list}) {
    collectLayoutErrors(tester, screen);
    expect(layoutErrors, isEmpty, reason: '$screen overflowed at 800 dp: ${layoutErrors.join('\n')}');
    expect(
      tester.getSize(list ?? find.byType(ListView).first).width,
      closeTo(720, 1),
      reason: '$screen body should be 720 wide on an 800 dp screen',
    );
  }

  testWidgets('files keeps its list at 720', (tester) async {
    FakeHost();
    final root = Directory.systemTemp.createTempSync('wide-files-');
    addTearDown(() => root.deleteSync(recursive: true));
    await pumpLook(tester, wide, FilesScreen(agent: newAgent(), root: root.path));
    await settle(tester);
    // The breadcrumbs (and, with entries, the sort bar) are horizontal ListViews too; the file list is the one inside
    // the RefreshIndicator that wraps it.
    expectBodyWidth(
      tester,
      'files',
      list: find.descendant(of: find.byType(RefreshIndicator), matching: find.byType(ListView)).first,
    );
  });

  testWidgets('git keeps its header, list and commit bar at 720', (tester) async {
    final host = FakeHost();
    host.answers['git_status'] = (_) => {
      'repo': true,
      'root': '/tmp/griphub-wide-git',
      'branch': 'main',
      'remote': 'https://github.com/example/site.git',
      'files': [
        {'path': 'app.js', 'code': ' M', 'staged': false, 'unstaged': true, 'untracked': false},
      ],
    };
    host.answers['git_log'] = (_) => const [];
    await pumpLook(tester, wide, GitScreen(agent: newAgent()..cwd = '/tmp/griphub-wide-git'), height: 1000);
    await settle(tester);
    expectBodyWidth(tester, 'git');
    expect(find.text('Commit'), findsOneWidget, reason: 'the bottom bar is still shown');
  });

  testWidgets('network keeps its list at 720', (tester) async {
    FakeHost();
    await pumpLook(tester, wide, NetworkScreen(agent: newAgent()));
    await settle(tester);
    expectBodyWidth(tester, 'network');
  });

  testWidgets('backup keeps its list at 720', (tester) async {
    final host = FakeHost();
    host.answers['auto_backup_status'] = (_) => {'enabled': false, 'backups': [], 'dir': null};
    await pumpLook(tester, wide, BackupScreen(agent: newAgent()));
    await settle(tester);
    expectBodyWidth(tester, 'backup');
  });

  testWidgets('sync keeps its list at 720', (tester) async {
    FakeHost();
    await pumpLook(tester, wide, SyncScreen(agent: newAgent()));
    await settle(tester);
    expectBodyWidth(tester, 'sync');
  });
}
