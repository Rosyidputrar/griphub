import 'dart:io';

import 'package:griphub_agent/agent/agent_fs.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fs_contract.dart';

void main() {
  fsContract('LocalFs', () async {
    final root = Directory.systemTemp.createTempSync('local_fs_');
    return (fs: const LocalFs(), root: root.path, close: () async => root.deleteSync(recursive: true));
  });

  group('LocalFs specifics', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('local_fs_extra_'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('toPhoneFile is the path itself, since the files are already on the phone', () async {
      File('${dir.path}/a.txt').writeAsStringSync('x');
      expect(await const LocalFs().toPhoneFile('${dir.path}/a.txt'), '${dir.path}/a.txt');
    });

    test('the conflict message names the file', () {
      expect(const FsConflictException('/a/b/notes.md').toString(), 'notes.md changed since it was opened');
    });

    test('a folder bigger than the cap lists only the cap', () async {
      for (var i = 0; i < LocalFs.maxEntries + 3; i++) {
        File('${dir.path}/f$i.txt').writeAsStringSync('');
      }
      final entries = await const LocalFs().list(dir.path);
      expect(entries, hasLength(LocalFs.maxEntries));
    });

    test('stats a folder in a batch and still reports types, sizes and .git', () async {
      for (var i = 0; i < 40; i++) {
        File('${dir.path}/f$i.txt').writeAsStringSync('x');
      }
      Directory('${dir.path}/sub/.git').createSync(recursive: true);
      final entries = await const LocalFs().list(dir.path, detectGit: true);
      expect(entries, hasLength(41));
      expect(entries.where((e) => e.isDir).single.path, '${dir.path}/sub');
      expect(entries.where((e) => e.isDir).single.isGit, isTrue);
      expect(entries.where((e) => !e.isDir).map((e) => e.size), everyElement(1));
    });
  });

  group('path helpers', () {
    test('baseName', () {
      expect(baseName('/a/b/c.txt'), 'c.txt');
      expect(baseName('/a/b/'), 'b');
      expect(baseName('/'), '', reason: 'the root has no name; callers show "/" themselves');
      expect(baseName('plain'), 'plain');
    });

    test('parentPath', () {
      expect(parentPath('/a/b/c.txt'), '/a/b');
      expect(parentPath('/a/b/'), '/a');
      expect(parentPath('/a'), '/');
      expect(parentPath('/'), '/');
      expect(parentPath('plain'), '.');
    });

    test('joinPath', () {
      expect(joinPath('/a', 'b'), '/a/b');
      expect(joinPath('/a/', 'b'), '/a/b');
      expect(joinPath('/', 'b'), '/b');
    });

    test('decodeLenient never throws on bad UTF-8', () {
      expect(decodeLenient([104, 105]), 'hi');
      expect(decodeLenient([104, 0xff, 105]), contains('h'));
    });

    test('isValidUtf8 is strict, and a UTF-8 BOM still counts', () {
      expect(isValidUtf8([104, 105]), isTrue);
      expect(isValidUtf8([0xEF, 0xBB, 0xBF, 104, 105]), isTrue);
      expect(isValidUtf8([0x63, 0x61, 0x66, 0xE9]), isFalse, reason: 'Latin-1 é is not UTF-8');
      expect(isValidUtf8([0xFF, 0xFE, 0x00, 0x41]), isFalse, reason: 'UTF-16 is not UTF-8');
    });
  });
}
