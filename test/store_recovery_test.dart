import 'dart:convert';
import 'dart:io';

import 'package:griphub_agent/agent/drafts.dart';
import 'package:griphub_agent/agent/offline_prompts.dart';
import 'package:griphub_agent/agent/sent_attachments.dart';
import 'package:flutter_test/flutter_test.dart';

/// BUG-03/BUG-08: drafts, sent attachments and the writes that keep them. Each test file runs in its own isolate, so
/// the singletons here start from this temporary root exactly as they would on a fresh app start.
void main() {
  late Directory root;

  setUpAll(() {
    root = Directory.systemTemp.createTempSync('store_recovery');
    Drafts.root = root.path;
  });

  tearDownAll(() => root.deleteSync(recursive: true));

  test('a corrupt drafts.json is kept aside and its attachments are not pruned', () async {
    final files = Directory('${root.path}/draft-files')..createSync();
    final photo = File('${files.path}/photo.jpg')..writeAsStringSync('jpeg');
    File('${root.path}/drafts.json').writeAsStringSync('{"chat":{"text":"half');

    expect(Drafts.instance.get('chat'), '');
    expect(photo.existsSync(), isTrue, reason: 'an unreadable file is not proof that no draft uses it');

    final quarantined = root
        .listSync()
        .whereType<File>()
        .where((f) => f.path.contains('drafts.json.corrupt-'))
        .toList();
    expect(quarantined, hasLength(1));
    expect(quarantined.single.readAsStringSync(), '{"chat":{"text":"half');
  });

  test('a save is atomic and leaves no temporary file behind', () async {
    Drafts.instance.set('after', 'a later draft');
    await Drafts.instance.flush();
    final saved = File('${root.path}/drafts.json');
    expect(jsonDecode(saved.readAsStringSync()), {'after': {'text': 'a later draft'}});
    expect(File('${saved.path}.tmp').existsSync(), isFalse);
  });

  test('a corrupt sent-attachments.json is kept aside, not replaced by an empty one', () {
    File('${root.path}/sent-attachments.json').writeAsStringSync('[not json');
    expect(SentAttachments.instance.forMessage('chat', 0), isEmpty);
    final quarantined = root
        .listSync()
        .whereType<File>()
        .where((f) => f.path.contains('sent-attachments.json.corrupt-'))
        .toList();
    expect(quarantined, hasLength(1));
    expect(quarantined.single.readAsStringSync(), '[not json');

    const a = (path: '/x/photo.jpg', name: 'photo.jpg', mime: 'image/jpeg', size: 42);
    SentAttachments.instance.record('chat', 0, [a]);
    expect(jsonDecode(File('${root.path}/sent-attachments.json').readAsStringSync()), {
      'chat': {
        '0': [
          {'path': '/x/photo.jpg', 'name': 'photo.jpg', 'mime': 'image/jpeg', 'size': 42},
        ],
      },
    });
    expect(File('${root.path}/sent-attachments.json.tmp').existsSync(), isFalse);
  });

  test('a corrupt offline queue is kept aside instead of being overwritten', () {
    File('${root.path}/offline-prompts.json').writeAsStringSync('{"not":"a list"}');
    expect(OfflinePromptStore.instance.load(), isEmpty);
    final quarantined = root
        .listSync()
        .whereType<File>()
        .where((f) => f.path.contains('offline-prompts.json.corrupt-'))
        .toList();
    expect(quarantined, hasLength(1));
    expect(quarantined.single.readAsStringSync(), '{"not":"a list"}');
  });
}
