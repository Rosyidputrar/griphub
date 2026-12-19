// QA-09, QA-12, QA-13: checks over the files that ship with a release (or link to it from the store). They run
// in the same `flutter test` gate that release.yml runs before building, so an empty release note, a stale
// fastlane changelog or a desktop-only artboard path stops the release instead of reaching users.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) {
  final file = File(path);
  expect(file.existsSync(), isTrue, reason: '$path is missing');
  return file.readAsStringSync();
}

String get _buildNumber {
  final version = RegExp(r'^version:\s*[0-9.]+(?:\+([0-9]+))?\s*$', multiLine: true).firstMatch(_read('pubspec.yaml'));
  return version?.group(1) ?? '1';
}

void main() {
  test('QA-13: the release notes and both changelogs stay in step through the release cycle', () {
    // Before a release the notes and the unreleased sections hold the same news. The release job versions the
    // changelogs before it runs these tests (tool/release_notes.py stamp), so there the news sits in the newest version;
    // after a release the notes are emptied (reset) and the unreleased sections are empty too. All three states pass.
    final bullet = RegExp(r'^-\s+\S', multiLine: true);
    final notes = _read('RELEASE_NOTES.md');
    expect(notes, contains('## Bahasa Indonesia'));
    expect(notes, contains('## English'));

    String section(String text, String heading) {
      final start = text.indexOf('\n$heading\n');
      expect(start, greaterThan(-1), reason: 'no "$heading" section');
      final rest = text.substring(start + 1);
      final end = RegExp(r'\n(?:## |---)').firstMatch(rest.substring(heading.length));
      return end == null ? rest : rest.substring(0, heading.length + end.start);
    }

    String newestVersion(String text) {
      final start = RegExp(r'^## v\d', multiLine: true).firstMatch(text)!.start;
      final rest = text.substring(start);
      final end = RegExp(r'\n(?:## |---)').firstMatch(rest.substring(3));
      return end == null ? rest : rest.substring(0, 3 + end.start);
    }

    final id = _read('CHANGELOG.md');
    final en = _read('CHANGELOG.en.md');
    final waitingId = section(id, '## Belum dirilis');
    final waitingEn = section(en, '## Unreleased');
    // The "nothing yet" line only ever stands alone.
    if (bullet.hasMatch(waitingId)) expect(waitingId, isNot(contains('_Belum ada perubahan._')));
    if (bullet.hasMatch(waitingEn)) expect(waitingEn, isNot(contains('_Nothing yet._')));
    expect(bullet.hasMatch(waitingEn), bullet.hasMatch(waitingId),
        reason: 'the English changelog waits for the same release as the Indonesian one');
    if (bullet.hasMatch(notes)) {
      expect(bullet.hasMatch(waitingId) || bullet.hasMatch(newestVersion(id)), isTrue,
          reason: 'the release notes have entries the APK changelog does not');
    }
  });

  test('QA-09: the privacy policy discloses the GitHub update check in English and Indonesian', () {
    final privacy = _read('docs/privacy.html');
    expect(privacy, contains('GitHub releases API (api.github.com)'));
    expect(privacy, contains('API rilis GitHub (api.github.com)'));
    for (final phrase in ['Only the app version', 'Hanya versi aplikasi']) {
      expect(privacy, contains(phrase), reason: 'the update row must say what is (not) sent');
    }
    expect(privacy, contains('No chat, file, account'));
    expect(privacy, contains('Tidak ada chat, file, akun'));
  });

  test('QA-12: fastlane has a changelog for the build number in pubspec.yaml', () {
    final build = _buildNumber;
    for (final locale in ['en-US', 'id']) {
      final path = 'fastlane/metadata/android/$locale/changelogs/$build.txt';
      expect(File(path).existsSync(), isTrue, reason: 'add $path for build $build');
      expect(_read(path).trim(), isNotEmpty);
    }
  });

  test('QA-12: the store artboards use repository-relative assets, not a desktop path', () {
    final offenders = <String>[];
    for (final file in Directory('store').listSync().whereType<File>().where((f) => f.path.endsWith('.html'))) {
      final text = file.readAsStringSync();
      if (text.contains('file:///')) offenders.add('${file.path}: file:///');
      for (final m in RegExp(r'''(?:src|url)\(?['"]?([^'")\s]+\.(?:png|ttf))''').allMatches(text)) {
        final path = m[1]!;
        if (path.startsWith('data:') || path.startsWith('http')) continue;
        final resolved = File('${file.parent.path}/$path');
        if (!resolved.existsSync()) offenders.add('${file.path}: $path');
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });
}
