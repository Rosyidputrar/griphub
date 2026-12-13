// Thumbnails decode at the size they are drawn, not at the picture's own (PERF-01), and the History grid decodes
// each tile at the tile's width and builds only the tiles on screen (PERF-03). A camera picture is 4000 px wide;
// warning: this test inspects the Image provider each widget draws, so a thumbnail that loses its cacheWidth fails
// here even though it would still look right on screen.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_fs.dart';
import 'package:griphub_agent/ui/attachment_viewer.dart';
import 'package:griphub_agent/ui/chat_extras.dart';
import 'package:griphub_agent/ui/image_gen_screen.dart';
import 'package:griphub_agent/ui/theme.dart';

import 'golden/harness.dart';

/// A 1×1 PNG: enough for a provider, never decoded to anything big.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

/// The width a picture on screen is decoded at, or null when it decodes at its own size.
int? decodeWidth(WidgetTester tester, Finder finder) {
  final image = tester.widget<Image>(finder);
  final provider = image.image;
  return provider is ResizeImage ? provider.width : null;
}

void main() {
  testWidgets('an attachment strip picture decodes at 56 dp · dpr', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(800, 400);
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('thumb-strip-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/photo.png')..writeAsBytesSync(_png);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: AttachmentStrip(items: [Attachment(file.path, 'photo.png')], onRemove: (_) {}),
        ),
      ),
    );
    // 56 dp at dpr 2, not the picture's own width.
    expect(decodeWidth(tester, find.byType(Image)), 112);
  });

  testWidgets('a 160 dp bubble picture decodes at 160 dp · dpr', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(800, 400);
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('thumb-bubble-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/photo.png')..writeAsBytesSync(_png);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: AgentImage(
            fs: const LocalFs(),
            path: file.path,
            maxBytes: AttachmentViewerScreen.maxImageBytes,
            width: 160,
            height: 160,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          ),
        ),
      ),
    );
    expect(decodeWidth(tester, find.byType(Image)), 320);
  });

  testWidgets('an AgentImage with no width stays full size, for the viewer', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(800, 400);
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('thumb-viewer-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/photo.png')..writeAsBytesSync(_png);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: AgentImage(
            fs: const LocalFs(),
            path: file.path,
            maxBytes: AttachmentViewerScreen.maxImageBytes,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          ),
        ),
      ),
    );
    expect(tester.widget<Image>(find.byType(Image)).image, isNot(isA<ResizeImage>()));
  });

  testWidgets('the History grid decodes tiles at the tile width and builds lazily', (tester) async {
    FakeHost();
    final dir = Directory.systemTemp.createTempSync('history-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final images = Directory('${dir.path}/images')..createSync(recursive: true);
    final index = <Map<String, Object>>[];
    for (var i = 0; i < 30; i++) {
      File('${images.path}/$i.png').writeAsBytesSync(_png);
      index.add({'file': '$i.png', 'prompt': 'prompt $i', 'model': 'gpt-image', 'size': '1024x1024', 'created': 1000 - i});
    }
    File('${images.path}/index.json').writeAsStringSync(jsonEncode(index));
    final agent = newAgent();
    agent.info = {'agentDir': dir.path};
    await pumpLook(tester, const Look(), ImageGenScreen(agent: agent));
    // The index is read off the phone's disk, outside the test's fake clock: one await lands per real-time step.
    for (var i = 0; i < 80; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pump();

    // Lazy: with the History grid still below the fold, not one tile is built. The shrink-wrapped grid this
    // replaced built (and decoded) all 30 here.
    expect(find.byType(Image), findsNothing);

    await tester.drag(find.byType(Scrollable).first, const Offset(0, -900));
    await tester.pump();

    final tiles = find.byType(Image).evaluate().toList();
    expect(tiles, isNotEmpty);
    // A 390 dp phone, 20 dp padding each side and two 8 dp gaps: tile = (390 - 40 - 16) / 3 dp, at dpr 2.
    final expected = ((350 - 16) / 3 * 2).round();
    for (final tile in tiles) {
      final provider = (tile.widget as Image).image;
      expect(provider, isA<ResizeImage>(), reason: 'a History tile must decode at its own width');
      expect((provider as ResizeImage).width, expected);
    }
    expect(tiles.length, lessThan(30), reason: 'the grid builds only what is on screen, not all 30 tiles');
  });
}
