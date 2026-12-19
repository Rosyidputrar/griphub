import 'dart:io';
import 'dart:typed_data';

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

  group('safeFileName', () {
    test('keeps one plain segment and takes the basename of anything with a folder part', () {
      expect(safeFileName('notes.txt'), 'notes.txt');
      expect(safeFileName('/tmp/photo.jpg'), 'photo.jpg');
      expect(safeFileName('../../etc/passwd'), 'passwd', reason: 'only the last segment may become a target');
      expect(safeFileName(r'C:\Users\me\secret.txt'), 'secret.txt');
    });

    test('refuses empty, dot names and control characters', () {
      for (final bad in [null, '', '   ', '.', '..', 'a\u0000b', 'line\nbreak']) {
        expect(safeFileName(bad), isNull, reason: '$bad');
      }
    });
  });

  group('LocalFs fence and no-overwrite', () {
    test('a link that leads out of the root is not listed, read or followed, while an unfenced LocalFs still sees it', () async {
      final root = Directory.systemTemp.createTempSync('fence_root_');
      final outside = Directory.systemTemp.createTempSync('fence_out_');
      addTearDown(() {
        root.deleteSync(recursive: true);
        outside.deleteSync(recursive: true);
      });
      File('${outside.path}/secret.txt').writeAsStringSync('secret');
      Link('${root.path}/dir-link').createSync(outside.path);
      Link('${root.path}/file-link').createSync('${outside.path}/secret.txt');
      File('${root.path}/inside.txt').writeAsStringSync('inside');

      final fenced = LocalFs(root: root.path);
      final entries = {for (final e in await fenced.list(root.path)) e.name: e};
      expect(entries['dir-link']!.type, FsType.missing, reason: 'the target type is not leaked');
      expect(entries['file-link']!.type, FsType.missing);
      expect(entries['inside.txt']!.type, FsType.file);
      expect(await fenced.exists('${root.path}/file-link'), isFalse);
      expect((await fenced.stat('${root.path}/file-link')).exists, isFalse);
      await expectLater(fenced.read('${root.path}/file-link'), throwsA(isA<FileSystemException>()));
      await expectLater(fenced.readString('${root.path}/dir-link/secret.txt'), throwsA(isA<FileSystemException>()));
      await expectLater(fenced.write('${root.path}/file-link', Uint8List.fromList([1])), throwsA(isA<FileSystemException>()));
      expect(File('${outside.path}/secret.txt').readAsStringSync(), 'secret');

      // The folder picker uses the unfenced form: browsing a folder the user chose must still work.
      final open = const LocalFs();
      final raw = {for (final e in await open.list(root.path)) e.name: e};
      expect(raw['file-link']!.type, FsType.file);
      expect(await open.readString('${root.path}/file-link'), 'secret');
    });

    test('a dangling link whose parent leads out, or a chain of dangling links, is refused', () async {
      final root = Directory.systemTemp.createTempSync('fence_dangling_');
      final outside = Directory.systemTemp.createTempSync('fence_dangling_out_');
      addTearDown(() {
        root.deleteSync(recursive: true);
        outside.deleteSync(recursive: true);
      });
      Link('${root.path}/dirlink').createSync(outside.path);
      Link('${root.path}/dirlink/x').createSync('evil');
      Link('${root.path}/chain1').createSync('chain2');
      Link('${root.path}/chain2').createSync('${outside.path}/chain-target');
      Link('${root.path}/escape').createSync('../outside-escape');

      final fenced = LocalFs(root: root.path);
      for (final path in ['${root.path}/dirlink/x', '${root.path}/chain1', '${root.path}/escape']) {
        await expectLater(fenced.write(path, Uint8List.fromList([1])), throwsA(isA<FileSystemException>()), reason: path);
      }
      expect(File('${outside.path}/evil').existsSync(), isFalse);
      expect(File('${outside.path}/chain-target').existsSync(), isFalse);

      // A dangling link whose target stays inside the root is still usable.
      Link('${root.path}/inside-link').createSync('new.txt');
      await fenced.write('${root.path}/inside-link', Uint8List.fromList([1]));
      expect(File('${root.path}/new.txt').existsSync(), isTrue);
    });

    test('rename and copy refuse a name that already exists instead of replacing it', () async {
      final dir = Directory.systemTemp.createTempSync('no_overwrite_');
      addTearDown(() => dir.deleteSync(recursive: true));
      File('${dir.path}/a.txt').writeAsStringSync('A');
      File('${dir.path}/b.txt').writeAsStringSync('B');
      await expectLater(const LocalFs().rename('${dir.path}/a.txt', '${dir.path}/b.txt'), throwsA(isA<FileSystemException>()));
      await expectLater(const LocalFs().copy('${dir.path}/a.txt', '${dir.path}/b.txt'), throwsA(isA<FileSystemException>()));
      expect(File('${dir.path}/a.txt').readAsStringSync(), 'A');
      expect(File('${dir.path}/b.txt').readAsStringSync(), 'B');
    });
  });
}
