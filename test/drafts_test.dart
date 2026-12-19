import 'dart:convert';
import 'dart:io';

import 'package:griphub_agent/agent/drafts.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  final drafts = Drafts.instance;

  setUpAll(() {
    root = Directory.systemTemp.createTempSync('drafts');
    // A draft saved by the text-only version.
    File('${root.path}/drafts.json').writeAsStringSync(jsonEncode({'old': 'from before'}));
    Drafts.root = root.path;
  });

  tearDownAll(() => root.deleteSync(recursive: true));

  test('reads text-only drafts from the previous format', () {
    expect(drafts.get('old'), 'from before');
    expect(drafts.files('old'), isEmpty);
  });

  test('keeps a draft per chat and drops it when emptied', () {
    drafts.set('a', 'half a thought');
    drafts.set('b', 'other chat');
    expect(drafts.get('a'), 'half a thought');
    expect(drafts.get('b'), 'other chat');
    drafts.set('a', '   ');
    expect(drafts.get('a'), '');
    expect(drafts.get(null), '');
  });

  test('copies attachments so they outlive the picker cache', () async {
    final picked = File('${root.path}/cache_photo.jpg')..writeAsStringSync('jpeg bytes');
    await drafts.setFiles('c', [(path: picked.path, name: 'photo.jpg', mime: 'image/jpeg')]);
    picked.deleteSync();
    final files = drafts.files('c');
    expect(files, hasLength(1));
    expect(files.single.name, 'photo.jpg');
    expect(files.single.path, startsWith('${root.path}/draft-files/'));
    expect(File(files.single.path).readAsStringSync(), 'jpeg bytes');
    // Saving the copies again does not copy them a second time.
    await drafts.setFiles('c', files);
    expect(drafts.files('c').single.path, files.single.path);
  });

  test('a draft with only attachments is kept, and removing them clears it', () async {
    final f = File('${root.path}/doc.pdf')..writeAsStringSync('pdf');
    await drafts.setFiles('d', [(path: f.path, name: 'doc.pdf', mime: null)]);
    expect(drafts.files('d'), hasLength(1));
    await drafts.setFiles('d', const []);
    expect(drafts.files('d'), isEmpty);
  });

  test('a later change wins over a slower earlier copy', () async {
    final f = File('${root.path}/big.bin')..writeAsBytesSync(List.filled(1 << 20, 7));
    final slow = drafts.setFiles('e', [(path: f.path, name: 'big.bin', mime: null)]);
    await drafts.setFiles('e', const []);
    await slow;
    expect(drafts.files('e'), isEmpty);
  });

  test('keeps only the newest 50 drafts', () async {
    for (var i = 0; i < 60; i++) {
      drafts.set('chat$i', 'draft $i');
    }
    expect(drafts.get('chat0'), '');
    expect(drafts.get('chat9'), '');
    expect(drafts.get('chat10'), 'draft 10');
    expect(drafts.get('chat59'), 'draft 59');
    await drafts.flush();
    final saved = jsonDecode(File('${root.path}/drafts.json').readAsStringSync()) as Map;
    expect((saved['chat59'] as Map)['text'], 'draft 59');
  });

  test('a huge draft does not make every save rewrite megabytes', () async {
    for (var i = 0; i < 20; i++) {
      drafts.set('big$i', 'x' * (100 * 1024));
    }
    await drafts.flush(); // the write itself is off the UI thread
    final file = File('${root.path}/drafts.json');
    expect(file.lengthSync(), lessThanOrEqualTo(512 * 1024));
    final saved = jsonDecode(file.readAsStringSync()) as Map;
    expect(saved.keys, contains('big19'), reason: 'the newest drafts stay');
    expect(saved.keys, isNot(contains('big0')), reason: 'the oldest are dropped to fit');
    // In memory nothing is lost: only what is written is bounded.
    expect(drafts.get('big0'), hasLength(100 * 1024));
  });

  test('one draft longer than the file allows keeps the other drafts and their attachments', () async {
    final picked = File('${root.path}/keep.jpg')..writeAsStringSync('jpeg bytes');
    await drafts.setFiles('with-file', [(path: picked.path, name: 'keep.jpg', mime: 'image/jpeg')]);
    drafts.set('small', 'a short draft');
    drafts.set('huge', 'y' * (600 * 1024));
    await drafts.flush();
    final saved = jsonDecode(File('${root.path}/drafts.json').readAsStringSync()) as Map;
    expect(saved.keys, containsAll(['with-file', 'small', 'huge']), reason: 'nothing is dropped for one long draft');
    expect((saved['small'] as Map)['text'], 'a short draft');
    expect((saved['with-file'] as Map)['files'], hasLength(1));
    expect(((saved['huge'] as Map)['text'] as String).length, lessThan(600 * 1024), reason: 'only its text is cut');
    expect(File('${root.path}/drafts.json').lengthSync(), lessThanOrEqualTo(512 * 1024));
    expect(drafts.get('huge'), hasLength(600 * 1024), reason: 'the copy in memory is whole');
  });
}
