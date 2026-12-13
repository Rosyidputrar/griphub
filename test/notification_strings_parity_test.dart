// ARS-10: notification texts exist twice, with nothing keeping them in step: Kotlin's
// `Notifications.t(context, "English", "Indonesia")` in the native side, and the `_id` map behind `tr()` in
// lib/ui/i18n.dart. This is the parity guard over the strings the two actually share.
//
// The native side also has strings the Flutter UI never shows (the panel bubble, the update prompt) and the channel
// names created in Notifications.ensureChannels, which Android shows on its own settings screen; those have no Dart
// counterpart and are not compared. The check here is one-way: every English key the Dart map translates must carry
// the same Indonesian text the native side uses for it (a native screen may offer a synonym, so the values are a set).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final _kotlinCall = RegExp(
  r'Notifications\.t\(\s*[^,]+,\s*"((?:\\.|[^"\\])*)"\s*,\s*"((?:\\.|[^"\\])*)"',
);
final _dartEntry = RegExp(r"^\s*'((?:\\.|[^'\\])*)': '((?:\\.|[^'\\])*)',", multiLine: true);

String _unescape(String s) => s
    .replaceAll(r"\'", "'")
    .replaceAll(r'\"', '"')
    .replaceAll(r'\n', '\n')
    .replaceAll(r'\\', r'\');

/// English -> every Indonesian text the native notifications use for it, and the number of call sites read.
(Map<String, Set<String>>, int) _kotlinTexts() {
  final byKey = <String, Set<String>>{};
  var calls = 0;
  final dir = Directory('android/app/src/main/kotlin/id/griphub/agent');
  expect(dir.existsSync(), isTrue, reason: 'the Android notification sources moved; update this test with them');
  for (final file in dir.listSync().whereType<File>().where((f) => f.path.endsWith('.kt'))) {
    for (final m in _kotlinCall.allMatches(file.readAsStringSync())) {
      calls++;
      final en = _unescape(m[1]!);
      // "$version" and the like are built at run time; nothing static to compare.
      if (en.contains(r'$')) continue;
      byKey.putIfAbsent(en, () => <String>{}).add(_unescape(m[2]!));
    }
  }
  return (byKey, calls);
}

Map<String, String> _dartTexts() {
  final source = File('lib/ui/i18n.dart').readAsStringSync();
  final start = source.indexOf('const _id');
  expect(start, greaterThan(-1), reason: 'the Indonesian map moved; update this test with it');
  return {
    for (final m in _dartEntry.allMatches(source.substring(start))) _unescape(m[1]!): _unescape(m[2]!),
  };
}

void main() {
  test('every notification text the app also translates says the same thing in both places', () {
    final (native, _) = _kotlinTexts();
    final app = _dartTexts();
    final shared = native.keys.where(app.containsKey).toList()..sort();

    expect(shared, isNotEmpty, reason: 'the shared wording was renamed on one side; this guard would be blind');
    for (final key in shared) {
      expect(native[key], contains(app[key]), reason: 'Kotlin and Dart disagree on "$key"');
    }
  });

  test('the native notification pairs are complete', () {
    final (native, calls) = _kotlinTexts();
    // 16 call sites today (the audit counted ±22 including the channel labels). A drop means a string was removed or
    // moved to a helper this test cannot see; check it against the UI wording again before lowering this number.
    expect(calls, greaterThanOrEqualTo(16));
    for (final entry in native.entries) {
      expect(entry.key.trim(), isNotEmpty);
      for (final id in entry.value) {
        expect(id.trim(), isNotEmpty, reason: '"${entry.key}" has an empty Indonesian text');
      }
    }
  });
}
