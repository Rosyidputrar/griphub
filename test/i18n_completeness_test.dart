// QA-14: i18n_literals_test.dart checks that text in a widget goes through tr(). This checks the other half:
// every literal passed to tr() has an entry in the Indonesian map (or is a brand/technical term that stays as
// written). The gaps found by the audit are listed as known debt so this test fails when a new one is introduced,
// without pretending the current UI is complete.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Brand names, API names and example inputs that are the same in both languages.
const _asWritten = {
  'API key',
  'Brave Search API',
  'Cloudflare',
  'GitHub',
  'GitHub Actions',
  'Google',
  'GripHub',
  'GripHub Router',
  'Model Context Protocol',
  'Regex',
  'SELECT * FROM ...',
  'Tavily',
  'Vercel',
};

/// Real UI strings the audit found without an entry. They are settings/companion copy, not brand names; adding
/// them to lib/ui/i18n.dart is outside this fix wave, so they are frozen here. Remove an entry when translated.
const _knownDebt = {
  'Allow GripHub to display over other apps to show the panel.',
  'Allowed: approvals, finished chats, tasks and updates',
  'Approvals, finished chats, tasks and updates',
  "Couldn't open the panel, so the screen companion was stopped.",
  'Not UTF-8 text; opened read-only, saving is disabled.',
  'Off: tap to allow them in Android settings',
  'Open settings',
  'Per request to the agent, all its pictures together. Above it you are asked first, with the cost.',
  'The agent is working. Stop it before changing the container.',
  'Too large to send: {name} ({size}).',
  '{name} is too large to read as a picture ({size}); it was sent as a file.',
};

final _mapEntry = RegExp(r'''^\s*(?:'((?:\\.|[^'\\])*)'|"((?:\\.|[^"\\])*)")\s*:''', multiLine: true);
final _trCall = RegExp(r'''\btr\(\s*(?:'((?:\\.|[^'\\])*)'|"((?:\\.|[^"\\])*)")\s*[,)]''');

String _unescape(String s) => s
    .replaceAll(r"\'", "'")
    .replaceAll(r'\"', '"')
    .replaceAll(r'\n', '\n')
    .replaceAll(r'\\', r'\');

Set<String> _keys() {
  final source = File('lib/ui/i18n.dart').readAsStringSync();
  final start = source.indexOf('const _id');
  expect(start, greaterThan(-1), reason: 'the Indonesian map moved; update this test with it');
  final keys = <String>{};
  for (final m in _mapEntry.allMatches(source.substring(start))) {
    keys.add(_unescape(m[1] ?? m[2]!));
  }
  return keys;
}

Set<String> _calls() {
  final calls = <String>{};
  for (final file in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
    if (file.path.endsWith('lib/ui/i18n.dart')) continue;
    for (final m in _trCall.allMatches(file.readAsStringSync())) {
      final key = _unescape(m[1] ?? m[2]!);
      // A key built at runtime (a $ interpolation) is not a static UI string; nothing to translate up front.
      if (key.contains(r'$')) continue;
      calls.add(key);
    }
  }
  return calls;
}

void main() {
  test('the Indonesian map parses as the expected flat key/value table', () {
    final keys = _keys();
    expect(keys, hasLength(greaterThan(1000)));
    expect(keys, contains('GripHub AI Agent is locked'));
  });

  test('every tr() literal has an entry, a brand allowance, or a frozen known gap', () {
    final missing = _calls().difference(_keys()).difference(_asWritten).difference(_knownDebt).toList()..sort();
    expect(missing, isEmpty, reason: 'add these to lib/ui/i18n.dart (or, for a brand term, to _asWritten):\n${missing.join('\n')}');
  });

  test('the known-gap list does not rot: every entry is still used and still missing', () {
    final calls = _calls();
    final keys = _keys();
    final stale = _knownDebt.where((s) => !calls.contains(s) || keys.contains(s)).toList()..sort();
    expect(stale, isEmpty, reason: 'translated or removed; drop it from _knownDebt:\n${stale.join('\n')}');
  });
}
