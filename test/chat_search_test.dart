// FUNC-A-05: the search box said "Search anything" but only looked at titles and folders. The words inside a chat are
// searched on the host now, and the row says the line that matched.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/ui/home_shell.dart';
import 'package:griphub_agent/ui/i18n.dart';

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
    'typing words that are only inside a chat finds it, with the matching line',
    (tester) async {
      final host = FakeHost();
      host.answers['sessions'] = (_) => [
        {
          'path': '/s/a.jsonl',
          'id': 'a',
          'name': 'Catatan belanja',
          'cwd': '/ws/.chats',
          'chatMode': 'chat',
          'messageCount': 3,
          'modified': 1761900000000,
        },
      ];
      host.answers['session_search'] = (c) => c['query'] == 'alfabetrahasia'
          ? [
              {
                'path': '/s/a.jsonl',
                'snippet': '…Ada alfabetrahasia di pesan kedua…',
              },
            ]
          : <Object>[];
      final agent = newAgent()..info = {'workspace': '/ws'};
      await pumpLook(
        tester,
        const Look(),
        HomeShell(agent: agent),
        height: 900,
      );
      await frames(tester);
      await tester.tap(find.bySemanticsLabel(RegExp('^${tr('Chats')}')).first);
      await frames(tester, 12);

      final field = find.byWidgetPredicate(
        (w) =>
            w is TextField && w.decoration?.hintText == tr('Search anything'),
      );
      expect(field, findsOneWidget);
      await tester.enterText(field, 'alfabetrahasia');
      await frames(tester, 12);

      expect(host.sent('session_search').single['query'], 'alfabetrahasia');
      expect(find.text('Catatan belanja'), findsOneWidget);
      expect(find.text('…Ada alfabetrahasia di pesan kedua…'), findsOneWidget);
      expect(layoutErrors, isEmpty);
    },
  );
}
