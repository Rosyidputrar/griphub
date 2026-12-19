// ARS-03 phase 17: document scanning, the vision consent stack and verification output.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/models.dart';
import 'package:griphub_agent/agent/vision_service.dart';

void main() {
  late List<Map<String, dynamic>> calls;
  late List<(String, bool)> notices;
  late VisionService vision;
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('gh-vision-');
    calls = [];
    notices = [];
    vision = VisionService(
      call: (type, args) async {
        calls.add({'type': type, ...args});
        return switch (type) {
          'scan_document' when calls.length == 1 => {
            'visionConsent': {'model': 'vision', 'modelName': 'Vision'},
          },
          'scan_document' => {'text': 'Read text', 'name': 'page.png', 'credits': 0.5},
          'verify_output' => {'output': 'ALL OUTPUT'},
          _ => const {},
        };
      },
      addNotice: (text, {error = false}) => notices.add((text, error)),
      translate: (text) => text,
    );
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  File photo() => File('${tmp.path}/page.png')..writeAsBytesSync([1, 2, 3]);

  test('with no chat on screen the question is refused and said in the chat', () async {
    expect(await vision.confirm(VisionAsk({'model': 'm'})), isFalse);
    expect(notices.single.$1, contains('open the chat'));
    expect(notices.single.$2, isTrue);
  });

  test('the newest chat screen asks; removing it leaves the one under it', () async {
    final asked = <String>[];
    Future<bool> a(VisionAsk _) async {
      asked.add('a');
      return true;
    }

    Future<bool> b(VisionAsk _) async {
      asked.add('b');
      return false;
    }

    vision
      ..addConfirmer(a)
      ..addConfirmer(b);
    expect(await vision.confirm(VisionAsk({'model': 'm'})), isFalse);
    expect(asked, ['b']);

    vision.removeConfirmer(b);
    expect(await vision.confirm(VisionAsk({'model': 'm'})), isTrue);
    expect(asked, ['b', 'a']);
  });

  test('scanDocument asks first, then reads with consent', () async {
    await expectLater(vision.scanDocument(photo()), throwsA(isA<ScanNeedsConsent>()));
    final scan = await vision.scanDocument(photo(), consent: true);
    expect(scan?.text, 'Read text');
    expect(scan?.name, 'page.png');
    expect(scan?.credits, 0.5);
    expect(calls.last['visionConsent'], isTrue);
  });

  test('an empty read is null, and verifyOutput returns the whole output', () async {
    vision = VisionService(
      call: (type, args) async => type == 'scan_document' ? {'text': '   '} : {'output': 'ALL OUTPUT'},
      addNotice: (text, {error = false}) {},
      translate: (text) => text,
    );
    expect(await vision.scanDocument(photo()), isNull);
    expect(await vision.verifyOutput('run-1'), 'ALL OUTPUT');
  });
}
