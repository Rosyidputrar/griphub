import 'dart:convert';
import 'dart:io';

import 'package:griphub_agent/agent/agent_controller.dart';
import 'package:griphub_agent/ui/editor_screen.dart';
import 'package:griphub_agent/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:re_editor/re_editor.dart';

import 'files_ui_suite.dart';

/// The code editor, per [FsVariant]: saving, and above all not overwriting a file that changed underneath it.
void editorUiSuite(FsVariant variant) {
  late Directory dir;
  late AgentController agent;

  setUp(() => dir = variant.makeDir());
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  String p(String rel) => '${dir.path}/$rel';

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<CodeLineEditingController> open(WidgetTester tester, String name) async {
    agent = await variant.makeAgent(tester, dir);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: EditorScreen(agent: agent, path: p(name)),
      ),
    );
    await settle(tester);
    return tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!;
  }

  /// Something else (the agent, say) changes the file underneath the editor.
  void changeBehindTheEditor(String name, String text) => File(p(name)).writeAsStringSync(text);

  /// The dialog about a file changed underneath ("on disk" on the phone, "on the server" there).
  final conflict = find.textContaining(RegExp(r'^File changed on (disk|the server)$'));

  /// Taps Save and waits for the save to end, however long the file system takes (over ssh on a slow machine, more
  /// than [settle]'s fixed wait): saved (the button has nothing left to save), the dialog about a file changed
  /// underneath, or an error said in a snackbar.
  Future<void> tapSave(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Save'));
    final end = DateTime.now().add(const Duration(seconds: 10));
    bool ended() =>
        tester.widget<IconButton>(find.widgetWithIcon(IconButton, LucideIcons.save).hitTestable()).onPressed == null ||
        conflict.evaluate().isNotEmpty ||
        find.byType(SnackBar).evaluate().isNotEmpty;
    do {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 50));
    } while (!_safe(ended) && DateTime.now().isBefore(end));
    await settle(tester);
  }

  // GripHub's editor keeps the bytes it read or wrote last and compares the file with them before saving (its own
  // design, kept over CoderRa's modification-time check): a file changed underneath is never overwritten silently.
  group('EditorScreen', () {
    testWidgets('opens a file, saves an edit, and saves again without quarrelling with its own earlier save', (
      tester,
    ) async {
      File(p('a.txt')).writeAsStringSync('one');
      final c = await open(tester, 'a.txt');
      expect(c.text, 'one');

      c.text = 'two';
      await settle(tester);
      await tapSave(tester);
      expect(File(p('a.txt')).readAsStringSync(), 'two');
      expect(conflict, findsNothing);

      c.text = 'three';
      await settle(tester);
      await tapSave(tester);
      expect(File(p('a.txt')).readAsStringSync(), 'three', reason: 'the second save follows the first');
      expect(conflict, findsNothing);
    });

    testWidgets('a file changed underneath is not overwritten: it asks, and "Cancel" writes nothing', (tester) async {
      File(p('a.txt')).writeAsStringSync('original');
      final c = await open(tester, 'a.txt');
      c.text = 'my edit';
      await settle(tester);
      changeBehindTheEditor('a.txt', 'the agent was here');

      await tapSave(tester);
      expect(conflict, findsOneWidget);
      expect(
        File(p('a.txt')).readAsStringSync(),
        'the agent was here',
        reason: 'nothing written while the dialog is up',
      );

      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(File(p('a.txt')).readAsStringSync(), 'the agent was here');
      expect(c.text, 'my edit', reason: 'the edits are still on screen');
    });

    testWidgets('my edits can be copied before choosing, and the title says where the file changed', (tester) async {
      String? clipboard;
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') clipboard = (call.arguments as Map)['text'] as String?;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      File(p('a.txt')).writeAsStringSync('original');
      final c = await open(tester, 'a.txt');
      c.text = 'my careful edit';
      await settle(tester);
      changeBehindTheEditor('a.txt', 'the agent was here');
      await tapSave(tester);
      expect(find.text(agent.fs.isLocal ? 'File changed on disk' : 'File changed on the server'), findsOneWidget);
      await tester.tap(find.text('Copy my edits'));
      await settle(tester);
      expect(clipboard, 'my careful edit');
      expect(find.text('Copied'), findsOneWidget);
      expect(conflict, findsOneWidget, reason: 'the choice is still to be made');
      await tester.tap(find.text('Cancel'));
      await settle(tester);
    });

    testWidgets('"Overwrite" writes my version', (tester) async {
      File(p('a.txt')).writeAsStringSync('original');
      final c = await open(tester, 'a.txt');
      c.text = 'my edit';
      await settle(tester);
      changeBehindTheEditor('a.txt', 'the agent was here');
      await tapSave(tester);
      await tester.tap(find.text('Overwrite'));
      await settle(tester);
      expect(File(p('a.txt')).readAsStringSync(), 'my edit');
      expect(conflict, findsNothing);

      // Saving again follows my own write, without asking.
      c.text = 'my second edit';
      await settle(tester);
      await tapSave(tester);
      expect(conflict, findsNothing);
      expect(File(p('a.txt')).readAsStringSync(), 'my second edit');
    });

    testWidgets('"Reload" drops my edits and shows the new content; saving then works from it', (tester) async {
      File(p('a.txt')).writeAsStringSync('original');
      final c = await open(tester, 'a.txt');
      c.text = 'my edit';
      await settle(tester);
      changeBehindTheEditor('a.txt', 'the agent was here');
      await tapSave(tester);
      await tester.tap(find.text('Reload'));
      await settle(tester);
      expect(c.text, 'the agent was here');
      expect(File(p('a.txt')).readAsStringSync(), 'the agent was here');
      expect(find.byType(CodeEditor), findsOneWidget, reason: 'the editor is back');

      c.text = 'after reload';
      await settle(tester);
      await tapSave(tester);
      expect(conflict, findsNothing);
      expect(File(p('a.txt')).readAsStringSync(), 'after reload');
    });

    testWidgets('a file deleted underneath is written again from the edits', (tester) async {
      File(p('a.txt')).writeAsStringSync('original');
      final c = await open(tester, 'a.txt');
      c.text = 'my edit';
      await settle(tester);
      File(p('a.txt')).deleteSync();

      await tapSave(tester);
      expect(conflict, findsNothing);
      expect(File(p('a.txt')).readAsStringSync(), 'my edit');
    });

    testWidgets('a file with Windows line endings keeps them through an edit', (tester) async {
      File(p('w.txt')).writeAsStringSync('one\r\ntwo\r\n');
      final c = await open(tester, 'w.txt');
      expect(find.byTooltip('Save'), findsOneWidget);
      c.text = 'one\ntwo\nthree\n';
      await settle(tester);
      await tapSave(tester);
      expect(File(p('w.txt')).readAsStringSync(), 'one\r\ntwo\r\nthree\r\n');
    });

    testWidgets('a UTF-8 BOM and Windows line endings survive a save', (tester) async {
      File(p('bom.txt')).writeAsBytesSync([0xEF, 0xBB, 0xBF, ...utf8.encode('one\r\ntwo\r\n')]);
      final c = await open(tester, 'bom.txt');
      expect(c.text, 'one\ntwo\n', reason: 'the BOM is not text to edit');

      c.text = 'one\ntwo\nthree\n';
      await settle(tester);
      await tapSave(tester);

      final bytes = File(p('bom.txt')).readAsBytesSync();
      expect(bytes.sublist(0, 3), [0xEF, 0xBB, 0xBF], reason: 'the BOM is put back');
      expect(utf8.decode(bytes.sublist(3)), 'one\r\ntwo\r\nthree\r\n', reason: 'CRLF is put back');
      expect(conflict, findsNothing);
    });

    testWidgets('a file that is not UTF-8 opens read-only and its bytes are never rewritten', (tester) async {
      final original = [0x63, 0x61, 0x66, 0xE9, 0x0A]; // "café\n" in Latin-1
      File(p('latin.txt')).writeAsBytesSync(original);
      final c = await open(tester, 'latin.txt');

      expect(c.text, 'caf\uFFFD\n', reason: 'it can be looked at, with the bad byte marked');
      expect(find.textContaining('UTF-8'), findsOneWidget);
      expect(find.byTooltip('Save'), findsNothing, reason: 'there is no way to write it back lossily');

      // Even if the buffer could be changed, saving is refused before any write.
      c.text = 'edited';
      await settle(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
      await settle(tester);
      expect(File(p('latin.txt')).readAsBytesSync(), original);
    });

    testWidgets('a valid UTF-8 file full of control bytes opens as binary, not as editable text', (tester) async {
      // Every other byte is 0x01, which is valid UTF-8: the old NUL-only check would have loaded it as text.
      final original = List<int>.generate(200, (i) => i.isEven ? 0x61 : 0x01);
      File(p('bin.dat')).writeAsBytesSync(original);
      agent = await variant.makeAgent(tester, dir);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: EditorScreen(agent: agent, path: p('bin.dat')),
        ),
      );
      await settle(tester);

      expect(find.text('Binary file'), findsOneWidget);
      expect(find.byTooltip('Save'), findsNothing);
      expect(File(p('bin.dat')).readAsBytesSync(), original);
    });
  });
}

/// [check], or false while what it looks for is not on screen (the Save icon is a spinner while it writes).
bool _safe(bool Function() check) {
  try {
    return check();
  } catch (_) {
    return false;
  }
}
