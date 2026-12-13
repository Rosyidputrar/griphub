// UI-04: the file/folder action menu must be translated, not English labels in the Indonesian UI.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_client.dart';
import 'package:griphub_agent/agent/agent_controller.dart';
import 'package:griphub_agent/ui/files_screen.dart';
import 'package:griphub_agent/ui/theme.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// Real file I/O only completes inside runAsync; the screen chains listings after it.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  test('UI-08: the black image viewer asks for light status bar icons', () {
    final src = File('lib/ui/files_screen.dart').readAsStringSync();
    final viewer = src.indexOf('class _ImageViewer');
    expect(viewer, greaterThanOrEqualTo(0));
    final blackAppBar = src.indexOf('backgroundColor: Colors.black', viewer);
    final overlay = src.indexOf('systemOverlayStyle: SystemUiOverlayStyle.light', viewer);
    expect(blackAppBar, greaterThan(viewer), reason: 'the viewer still has its black bar');
    expect(overlay, greaterThan(blackAppBar), reason: 'the light theme drew dark status icons on the black bar');
  });

  testWidgets('the file menu is in Indonesian', (tester) async {
    final dir = Directory.systemTemp.createTempSync('files_menu_i18n_');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/a.html').writeAsStringSync('<p>a</p>');

    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      const EventChannel('griphub/agent/events'),
      MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
    );
    messenger.setMockMethodCallHandler(const MethodChannel('griphub/agent'), (
      call,
    ) async {
      if (call.method == 'storageAccess') {
        return {
          'available': true,
          'granted': false,
          'root': '/storage/emulated/0',
        };
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockStreamHandler(
        const EventChannel('griphub/agent/events'),
        null,
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel('griphub/agent'),
        null,
      );
    });

    final agent = AgentController(AgentClient())
      ..info = {'workspace': dir.path};
    Appearance.instance.language = 'id';
    addTearDown(() => Appearance.instance.language = 'en');

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: FilesScreen(agent: agent, root: dir.path),
      ),
    );
    await settle(tester);

    await tester.tap(find.byIcon(LucideIcons.ellipsisVertical));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    for (final label in [
      'Ubah',
      'Ganti nama',
      'Duplikat',
      'Salin path',
      'Bagikan',
      'Simpan ke Download',
      'Hapus',
    ]) {
      expect(
        find.text(label),
        findsOneWidget,
        reason: 'menu item "$label" is missing',
      );
    }
  });
}
