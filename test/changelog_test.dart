import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/changelog.dart';

/// CHANGELOG.md as the changelog screen reads it (lib/agent/changelog.dart).
void main() {
  const sample = '''
# Riwayat Perubahan GripHub

Intro, and a list that is not a version:

- **Baru**: fitur.

---

## Belum dirilis

### Baru
- Not in any APK's list yet.

---

## v1.0.119 (1 November 2026)

### Ditingkatkan
- **Edit & kirim ulang** bertanya dulu.
- Tawaran batas harian:
  - 10, 25, 50 atau 100 kredit;
  - atau tanpa batas.

  Lalu sebuah paragraf.

### Keamanan
- Satu hal.

## v1.0.105 (31 Oktober 2026)

- Rilis pemeliharaan.

## v1.0.13 (26 Oktober 2026)

### Fixed
- English heading.

---

# Build awal

Penjelasan.

## v1.0.13 (25 Oktober 2026)

### Baru
- Build pertama.
''';

  test('versions in order, groups by kind, nested lines kept with their bullet', () {
    final v = parseChangelog(sample);
    expect(v.map((x) => x.key), ['1.0.119', '1.0.105', '1.0.13', 'early-1.0.13']);
    expect(v.first.date, '1 November 2026');
    expect(v.first.groups.map((g) => g.kind), [ChangeKind.improved, ChangeKind.security]);
    expect(v.first.groups.first.items, [
      '**Edit & kirim ulang** bertanya dulu.',
      'Tawaran batas harian:\n- 10, 25, 50 atau 100 kredit;\n- atau tanpa batas.\n\nLalu sebuah paragraf.',
    ]);
    expect(v[1].groups.single.kind, ChangeKind.other, reason: 'bullets without a group');
    expect(v[1].groups.single.heading, '');
    expect(v[2].groups.single.kind, ChangeKind.fixed);
    expect(v[3].early, isTrue);
    expect(v[2].early, isFalse);
  });

  test('the unreleased section and the intro are never listed', () {
    final all = parseChangelog(sample).expand((x) => x.groups).expand((g) => g.items).join('\n');
    expect(all, isNot(contains('Not in any APK')));
    expect(all, isNot(contains('fitur.')));
  });

  test('opens on the installed version, the release before it, or the newest', () {
    final v = parseChangelog(sample);
    expect(initialIndex(v, '1.0.105'), 1);
    expect(initialIndex(v, '1.0.13'), 2, reason: 'the public release, not the early build');
    expect(initialIndex(v, '1.0.110'), 1, reason: 'a build between releases');
    expect(initialIndex(v, '1.0.120'), 0);
    expect(initialIndex(v, ''), 0);
    expect(initialIndex(const [], '1.0.1'), 0);
    expect(compareDotted('1.0.119', '1.0.99'), 1);
  });

  test('a broken file gives what it can, never throws', () {
    expect(parseChangelog(''), isEmpty);
    expect(parseChangelog('## v1.0.1\n'), isEmpty, reason: 'a version with nothing in it');
    expect(parseChangelog('## v1.0.1\n### Baru\n- a\n## vbad\n- b')[0].groups.single.items, ['a']);
  });

  test('the real CHANGELOG.md: every version has something, nothing names the repository', () {
    final text = File('CHANGELOG.md').readAsStringSync();
    final v = parseChangelog(text);
    expect(v.length, greaterThanOrEqualTo(30));
    expect(v.where((x) => x.early), isNotEmpty);
    for (final x in v) {
      expect(x.groups, isNotEmpty, reason: x.key);
      expect(x.date, isNotEmpty, reason: x.key);
    }
    expect(v.map((x) => x.key).toSet().length, v.length, reason: 'keys are unique');
    // Releases already published stay listed, back to back and newest first. A release adds versions above them,
    // so the check finds the stretch instead of pinning the top of the file (which every release moves).
    final keys = v.map((x) => x.key).toList();
    const published = ['1.0.131', '1.0.128', '1.0.126', '1.0.119'];
    final at = keys.indexOf(published.first);
    expect(at, greaterThanOrEqualTo(0), reason: 'v${published.first} is still listed');
    expect(keys.skip(at).take(published.length), published);
    // Public releases run newest first, all the way down (early builds have their own list and share numbers).
    final releases = v.where((x) => !x.early).map((x) => x.version).toList();
    for (var i = 0; i + 1 < releases.length; i++) {
      expect(compareDotted(releases[i], releases[i + 1]), 1, reason: '${releases[i]} before ${releases[i + 1]}');
    }
    // What is waiting for the next release is not in the list until it has a version.
    expect(text, contains('## Belum dirilis'));
    // Users read this inside the app: no repository, account, link or commit.
    expect(text, isNot(matches(RegExp(r'github\.com|seseegy|rosyid|pull request|PR #|\b[0-9a-f]{7,40}\b|[\u200b-\u200f\u2060\ufeff]', caseSensitive: false))));
  });

  test('the English CHANGELOG has the same versions, all with something in them', () {
    final text = File('CHANGELOG.en.md').readAsStringSync();
    final english = parseChangelog(text);
    final indonesian = parseChangelog(File('CHANGELOG.md').readAsStringSync());
    expect(english.map((v) => v.key), indonesian.map((v) => v.key), reason: 'no version is missing from either copy');
    for (final v in english) {
      expect(v.groups, isNotEmpty, reason: v.key);
      expect(v.date, isNotEmpty, reason: v.key);
    }
    expect(text, isNot(matches(RegExp(r'github\.com|seseegy|rosyid|pull request|PR #|\b[0-9a-f]{7,40}\b', caseSensitive: false))));
  });
}
