// The Git screen's "Commit all changes" row ran off the edge on narrow phones and with large text (UI audit).
// The checkbox and the "Create pull request" button share a line while both labels fit; when they do not, the button
// moves to its own right-aligned line. No goldens here: these looks only have to lay out without overflowing.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/ui/git_screen.dart';
import 'package:griphub_agent/ui/kit.dart';

import 'golden/harness.dart';

/// Fails the test when the layout overflowed while it was pumped.
void expectNoOverflow(String where) => expect(
  layoutErrors,
  isEmpty,
  reason: '$where overflowed: ${layoutErrors.join('\n')}',
);

void main() {
  setUpAll(loadAppFonts);
  setUp(() => layoutErrors.clear());

  Future<FakeHost> pumpGit(WidgetTester tester, Look look, {double height = 900}) async {
    final host = FakeHost();
    host.answers['git_status'] = (_) => {
      'repo': true,
      'root': '/tmp/griphub-git-layout',
      'branch': 'main',
      'remote': 'https://github.com/example/site.git',
      'files': [
        {
          'path': 'app.js',
          'code': ' M',
          'staged': false,
          'unstaged': true,
          'untracked': false,
        },
      ],
    };
    host.answers['git_log'] = (_) => const [];
    host.answers['git_commit'] = (_) => {'commit': 'abcdef0123456789'};
    await tester.runAsync(() async {
      await pumpLook(
        tester,
        look,
        GitScreen(agent: newAgent()..cwd = '/tmp/griphub-git-layout'),
        height: height,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump(const Duration(milliseconds: 100));
    return host;
  }

  String commitAll(Look look) =>
      look.language == 'id' ? 'Commit semua perubahan' : 'Commit all changes';
  String createPr(Look look) =>
      look.language == 'id' ? 'Buat pull request' : 'Create pull request';

  const looks = [
    Look(width: 320, textScale: 2.0),
    Look(width: 320),
    Look(width: 360),
    Look(width: 360, textScale: 1.3),
    Look(width: 390, textScale: 1.3),
    Look(language: 'id', width: 320, textScale: 1.3),
  ];

  for (final look in looks) {
    testWidgets('the commit row fits ${look.name}', (tester) async {
      await pumpGit(tester, look);
      collectLayoutErrors(tester, 'git ${look.name}');
      expectNoOverflow('the commit row');
      expect(find.text(commitAll(look)), findsOneWidget);
      expect(find.text(createPr(look)), findsOneWidget);
    });
  }

  testWidgets(
    'at 390 dp / 1.0 the checkbox is on the left and the PR button on the right, on one line',
    (tester) async {
      await pumpGit(tester, const Look());
      final checkbox = tester.getCenter(find.text(commitAll(const Look())));
      final pr = tester.getCenter(find.text(createPr(const Look())));
      expect(pr.dy, closeTo(checkbox.dy, 1), reason: 'they share a line');
      expect(checkbox.dx, lessThan(pr.dx));
      final button = tester.getRect(
        find.widgetWithText(TextButton, createPr(const Look())),
      );
      expect(
        button.right,
        closeTo(390 - 16, 1),
        reason: 'the button sits at the right edge',
      );
      final ink = tester.getRect(
        find.widgetWithText(InkWell, commitAll(const Look())),
      );
      expect(
        ink.left,
        closeTo(16, 1),
        reason: 'the checkbox starts at the left edge',
      );
    },
  );

  testWidgets(
    'at 320 dp / 2.0 the PR button moves to its own right-aligned line',
    (tester) async {
      const look = Look(width: 320, textScale: 2.0);
      await pumpGit(tester, look);
      final checkbox = tester.getCenter(find.text(commitAll(look)));
      final pr = tester.getCenter(find.text(createPr(look)));
      expect(
        pr.dy,
        greaterThan(checkbox.dy),
        reason: 'the button is on its own line',
      );
      final button = tester.getRect(
        find.widgetWithText(TextButton, createPr(look)),
      );
      expect(
        button.right,
        closeTo(320 - 16, 1),
        reason: 'the button is right-aligned',
      );
      expect(
        tester.getRect(find.widgetWithText(InkWell, commitAll(look))).left,
        closeTo(16, 1),
      );
    },
  );

  testWidgets('at 390 dp / 2.2x on a tall phone the Commit button is visible without scrolling', (tester) async {
    const look = Look(width: 390, textScale: 2.2);
    await pumpGit(tester, look, height: 844);
    collectLayoutErrors(tester, 'git tall 2.2');
    expectNoOverflow('the commit form on a tall phone');
    final commit = tester.getRect(find.byType(PrimaryButton));
    expect(commit.bottom, lessThanOrEqualTo(844), reason: 'the form leaves room for the primary action');
  });

  for (final (look, height) in const [
    (Look(width: 320, textScale: 1.3), 568.0),
    (Look(width: 320, textScale: 2.0), 568.0),
    (Look(width: 844), 390.0),
  ]) {
    testWidgets(
      'the commit form scrolls instead of clipping on ${look.name} at ${height.toInt()} dp high',
      (tester) async {
        await pumpGit(tester, look, height: height);
        collectLayoutErrors(tester, 'git short ${look.name}');
        expectNoOverflow('the commit form on a short screen');
        expect(find.text('Commit'), findsOneWidget, reason: 'the commit form is still there');
        expect(find.byType(SingleChildScrollView), findsWidgets, reason: 'the form can scroll when it does not fit');
        await tester.scrollUntilVisible(find.text('Commit'), 100, scrollable: find.byType(Scrollable).last);
        final label = tester.getRect(find.text('Commit'));
        expect(label.top, greaterThanOrEqualTo(0));
        expect(label.bottom, lessThanOrEqualTo(height), reason: 'the Commit label is fully reachable');
      },
    );
  }

  testWidgets('the Commit button still commits, with the message typed', (
    tester,
  ) async {
    const look = Look(width: 320, textScale: 2.0);
    final host = await pumpGit(tester, look);
    await tester.tap(find.text(commitAll(look)));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Fix the commit row');
    await tester.pump();
    // At 2x the commit form scrolls inside its half of the body; bring the primary button into view first.
    await tester.scrollUntilVisible(find.text('Commit'), 100, scrollable: find.byType(Scrollable).last);
    await tester.tap(find.text('Commit'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    collectLayoutErrors(tester, 'git commit');
    expectNoOverflow('the commit row while committing');
    final sent = host.sent('git_commit');
    expect(sent, hasLength(1));
    expect(sent.single['message'], 'Fix the commit row');
    expect(sent.single['all'], isTrue);
  });
}
