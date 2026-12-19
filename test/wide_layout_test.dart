// UI-13: on a tablet the main list screens keep their body at 720 dp instead of stretching every row edge to edge.
// Below 720 ContentWidth changes nothing, so phone layouts stay as they were (test/golden pins those).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/ui/backup_screen.dart';
import 'package:griphub_agent/ui/files_screen.dart';
import 'package:griphub_agent/ui/git_screen.dart';
import 'package:griphub_agent/ui/kit.dart';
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
    final rect = tester.getRect(list ?? find.byType(ListView).first);
    expect(rect.width, closeTo(720, 1), reason: '$screen body should be 720 wide on an 800 dp screen');
    expect(rect.left, closeTo(40, 1), reason: '$screen body should be centred (40 dp inset)');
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
    final commit = tester.getRect(find.byType(PrimaryButton));
    expect(commit.left, closeTo(56, 1), reason: 'the commit bar shares the 720 column');
    expect(commit.right, closeTo(744, 1));
  });

  testWidgets('crossing the 720 breakpoint keeps the list position', (tester) async {
    FakeHost();
    await pumpLook(tester, wide, NetworkScreen(agent: newAgent()), height: 900);
    await settle(tester);
    final before = tester.state<ScrollableState>(find.byType(Scrollable).first);
    before.position.jumpTo(300);
    await tester.pump();
    tester.view.physicalSize = const Size(700 * 2, 900 * 2);
    await tester.pump();
    final after = tester.state<ScrollableState>(find.byType(Scrollable).first);
    expect(identical(before, after), isTrue, reason: 'the same scrollable survives the 720 crossing');
    expect(after.position.pixels, closeTo(300, 0.5), reason: 'the list keeps its place');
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
