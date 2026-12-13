// UI-05: a failed refresh in Projects used to leave the empty state on screen ("no projects"), which read as if the
// account had none. It now says what went wrong and offers a retry.
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/ui/home_shell.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'golden/harness.dart';

Future<void> frames(WidgetTester tester, [int n = 10]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    applyLook(const Look());
    layoutErrors.clear();
  });

  testWidgets(
    'a refresh that fails shows the error and retries, not the empty state',
    (tester) async {
      final host = FakeHost();
      var fail = true;
      host.answers['projects'] = (_) => fail
          ? const HostError('The server did not answer.')
          : [
              {'name': 'toko', 'path': '/ws/toko', 'git': true},
            ];
      host.answers['sessions'] = (_) => <Object>[];
      final agent = newAgent()..info = {'workspace': '/ws'};
      await pumpLook(
        tester,
        const Look(),
        HomeShell(agent: agent),
        height: 900,
      );
      await frames(tester);
      await tester.tap(find.byIcon(LucideIcons.folders).first);
      await frames(tester, 12);

      expect(find.text('Try again'), findsOneWidget);
      expect(
        find.text('Projects you create or clone appear here.'),
        findsNothing,
      );
      expect(layoutErrors, isEmpty);

      fail = false;
      await tester.tap(find.text('Try again'));
      await frames(tester, 12);
      expect(find.text('toko'), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
      expect(
        find.text('Projects you create or clone appear here.'),
        findsNothing,
      );
    },
  );

  testWidgets(
    'a folder outside the workspace opened from a session shows as a project',
    (tester) async {
      final host = FakeHost();
      host.answers['projects'] = (_) => <Object>[];
      host.answers['sessions'] = (_) => [
        {
          'path': '/home/me/other/chat.jsonl',
          'id': 'chat.jsonl',
          'name': 'chat',
          'modified': 1,
          'messageCount': 2,
          'firstMessage': 'hello',
          'cwd': '/home/me/other',
        },
      ];
      final agent = newAgent()..info = {'workspace': '/ws'};
      await pumpLook(
        tester,
        const Look(),
        HomeShell(agent: agent),
        height: 900,
      );
      await frames(tester);
      await tester.tap(find.byIcon(LucideIcons.folders).first);
      await frames(tester, 12);

      expect(find.text('other'), findsOneWidget);
      expect(layoutErrors, isEmpty);
    },
  );
}
