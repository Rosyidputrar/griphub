// FUNC-A-03 and FUNC-A-04: an edit or fork names the message's own session entry (not its place in a compacted
// transcript), and puts back the pictures/files the message was sent with instead of only its words.
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/models.dart';
import 'package:griphub_agent/ui/chat_screen.dart';
import 'package:griphub_agent/ui/message_views.dart' show UserBubble;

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

  late FakeHost host;
  late List<Map<String, dynamic>> sent;

  /// Opens the long-press menu of [entry] and picks Edit & resend, through its "Go back and edit" confirmation.
  Future<void> edit(WidgetTester tester, UserEntry entry) async {
    host = FakeHost();
    // A compacted chat: the file's oldest turns are still fork points, but this message is not the first visible one.
    host.answers['fork_points'] = (_) => [
      {'entryId': 'lama-1', 'text': 'pesan yang sudah diringkas'},
      {'entryId': 'lama-2', 'text': 'pesan lama lain'},
    ];
    host.answers['edit_message'] = (_) => {'text': entry.text};
    host.answers['messages'] = (_) => <Object>[];
    final agent = newAgent();
    agent.entries
      ..add(CompactionEntry(running: false))
      ..add(entry)
      ..add(AssistantEntry());
    await pumpLook(tester, const Look(), ChatScreen(agent: agent), height: 900);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.longPress(
      find.descendant(
        of: find.byType(UserBubble),
        matching: find.text(entry.text.split('\n').first),
      ),
    );
    await frames(tester);
    await tester.tap(find.text('Edit & resend'));
    await frames(tester);
    await tester.tap(find.text('Go back and edit'));
    await frames(tester);
    sent = host.commands;
  }

  testWidgets(
    'the message after a summary sends its own entry id, not an ordinal over the file',
    (tester) async {
      await edit(tester, UserEntry('pesan kedua', entryId: 'entry-kedua'));
      final calls = sent.where((c) => c['type'] == 'edit_message').toList();
      expect(calls, hasLength(1));
      expect(calls.single['entryId'], 'entry-kedua');
      expect(
        sent.where((c) => c['type'] == 'fork_points'),
        isEmpty,
        reason: 'the host already said which entry it is',
      );
    },
  );

  testWidgets('edit puts the original attachments back in the composer', (
    tester,
  ) async {
    const file = (
      path: '/tmp/griphub-test/catatan.txt',
      name: 'catatan.txt',
      mime: null,
      size: 12,
    );
    final entry = UserEntry(
      'lihat berkas',
      entryId: 'entry-berkas',
      attachments: const [file],
    );
    host = FakeHost();
    host.answers['fork_points'] = (_) => const [];
    host.answers['edit_message'] = (_) => {
      'text':
          'lihat berkas\n\nAttached files:\n- /tmp/griphub-test/catatan.txt',
    };
    host.answers['messages'] = (_) => <Object>[];
    final agent = newAgent();
    agent.entries
      ..add(entry)
      ..add(AssistantEntry());
    await pumpLook(tester, const Look(), ChatScreen(agent: agent), height: 900);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.longPress(
      find.descendant(
        of: find.byType(UserBubble),
        matching: find.text('lihat berkas'),
      ),
    );
    await frames(tester);
    await tester.tap(find.text('Edit & resend'));
    await frames(tester);
    await tester.tap(find.text('Go back and edit'));
    await frames(tester);
    // The file is back as a chip in the composer; the machine note is not typed into the field.
    expect(find.text('catatan.txt'), findsOneWidget);
    expect(find.textContaining('Attached files:'), findsNothing);
  });
}
