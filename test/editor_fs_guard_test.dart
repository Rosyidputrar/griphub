// The editor asks the file system how big a file is before reading it (FUNC-B-01): a file over the editable limit is
// shown read-only from its beginning only, and one past the file system's own read limit says so instead of crashing.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_client.dart';
import 'package:griphub_agent/agent/agent_controller.dart';
import 'package:griphub_agent/agent/agent_fs.dart';
import 'package:griphub_agent/ui/editor_screen.dart';
import 'package:griphub_agent/ui/theme.dart';
import 'package:re_editor/re_editor.dart';

/// Counts what the editor asks for, and can pretend a path is bigger than any file this machine wants to make.
class _RecordingFs extends LocalFs {
  _RecordingFs({this.reportedSize, this.maxRead = 1 << 62});

  final int? reportedSize;
  final int maxRead;

  int stats = 0;
  int reads = 0;
  int heads = 0;

  @override
  int get maxReadBytes => maxRead;

  @override
  Future<FsStat> stat(String path) async {
    stats++;
    final reported = reportedSize;
    if (reported != null) return FsStat(type: FsType.file, size: reported, modified: DateTime.now());
    return super.stat(path);
  }

  @override
  Future<Uint8List> read(String path) {
    reads++;
    return super.read(path);
  }

  @override
  Future<Uint8List> readHead(String path, int length) {
    heads++;
    return super.readHead(path, length);
  }
}

/// Writes the agent's version, then refuses the write once: what a write racing an agent write looks like (the bytes
/// check passed just before, so only the file system's own [expectModified] check can catch it).
class _ConflictOnWriteFs extends LocalFs {
  _ConflictOnWriteFs(this.pathOfFile);

  final String pathOfFile;
  bool conflict = true;
  DateTime? expected;

  @override
  Future<FsStat> write(String path, Uint8List data, {DateTime? expectModified}) async {
    expected = expectModified;
    if (conflict) {
      conflict = false;
      await File(pathOfFile).writeAsString('the agent was here');
      throw FsConflictException(path);
    }
    return super.write(path, data);
  }
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> show(WidgetTester tester, String path, AgentFs fs) async {
  // The app's event channel has no plugin in a widget test; an unanswered listen would be a test failure.
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const events = EventChannel('griphub/agent/events');
  messenger.setMockStreamHandler(events, MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}));
  addTearDown(() => messenger.setMockStreamHandler(events, null));

  final agent = AgentController(AgentClient())..fs = fs;
  addTearDown(agent.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.light),
      home: EditorScreen(agent: agent, path: path),
    ),
  );
  await settle(tester);
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('editor_guard_'));
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  testWidgets('a file over the editable limit is stat-ed first, then only its head is read', (tester) async {
    final file = File('${dir.path}/big.txt')..writeAsBytesSync(List.filled(2 * 1024 * 1024, 0x61));
    final fs = _RecordingFs();
    await show(tester, file.path, fs);

    expect(fs.stats, greaterThan(0), reason: 'the size is known before anything is read');
    expect(fs.reads, 0, reason: 'the whole file is never loaded');
    expect(fs.heads, 1);

    final controller = tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!;
    expect(controller.text.length, lessThanOrEqualTo(16 * 1024));
    expect(find.textContaining('opened read-only'), findsOneWidget);
    expect(find.byTooltip('Save'), findsNothing);
  });

  testWidgets('a file past the file system read limit says "too large" and reads nothing', (tester) async {
    final fs = _RecordingFs(reportedSize: 65 * 1024 * 1024, maxRead: 64 * 1024 * 1024);
    await show(tester, '/server/huge.bin', fs);

    expect(fs.reads, 0);
    expect(fs.heads, 0);
    expect(find.textContaining('too large'), findsOneWidget);
    expect(find.textContaining('Something went wrong'), findsNothing);
  });

  testWidgets('a write that races the agent is refused atomically and asks before overwriting', (tester) async {
    final file = File('${dir.path}/race.txt')..writeAsStringSync('original');
    final fs = _ConflictOnWriteFs(file.path);
    await show(tester, file.path, fs);

    final controller = tester.widget<CodeEditor>(find.byType(CodeEditor)).controller!;
    controller.text = 'my edit';
    await settle(tester);
    await tester.tap(find.byTooltip('Save'));
    await settle(tester);

    expect(fs.expected, isNotNull, reason: 'the save carries the modification time it last saw');
    expect(find.text('File changed on disk'), findsOneWidget);
    expect(file.readAsStringSync(), 'the agent was here', reason: 'the agent\'s write survived the save');
    expect(controller.text, 'my edit', reason: 'the edits are still on screen');

    await tester.tap(find.text('Overwrite'));
    await settle(tester);
    expect(file.readAsStringSync(), 'my edit');
    expect(find.text('File changed on disk'), findsNothing);
  });
}
