// UI-15: animations ignored the system's "remove animations" setting outside a few files. Every animation's duration
// now goes through Motion.of (no time at all when animations are off); this keeps it that way.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// file:line text that may keep a fixed duration: not animations of the screen (a snackbar's time on screen), or ones
/// that already stop when animations are off (they check Motion.reduced themselves).
const _allowed = {
  'task_log.dart': ['duration: const Duration(seconds: 8)'], // a snackbar's time on screen
  'preview_open.dart': ['duration: const Duration(seconds: 8)'], // a snackbar's time on screen
  'terminal_screen.dart': ['duration: const Duration(seconds: 1)'], // a snackbar's time on screen
  'chat_screen.dart': [
    'scroll.animateTo(target, duration: const Duration(milliseconds: 250)', // jumps when reduced
    "replaceAll('{chat}', chat)), duration: const Duration(seconds: 3)", // a snackbar's time on screen
  ],
  'read_only_chat.dart': ['AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))'], // stops when reduced
  'message_views.dart': ['AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))'], // stops when reduced
  'live_clock.dart': ['AnimationController(vsync: this, duration: const Duration(milliseconds: 1600))'], // stops when reduced
};

int _indent(String line) => line.length - line.trimLeft().length;

/// A [SnackBar]'s `duration` is how long the message stays on screen, not an animation: it must keep its time even
/// with animations off (a Motion.of there would take the message away at once). It is recognized by the enclosing
/// `SnackBar(` (same line, or the constructor line above the arguments at a smaller indent), so any other literal
/// duration is still reported.
bool _isSnackBarTime(List<String> lines, int index) {
  final line = lines[index];
  if (line.contains('SnackBar(')) return true;
  final base = _indent(line);
  for (var i = index - 1; i >= 0 && index - i <= 12; i--) {
    final l = lines[i];
    final t = l.trimLeft();
    if (t.isEmpty || t.startsWith('//')) continue;
    // Arguments of the constructor are indented deeper than its `SnackBar(` line.
    if (_indent(l) >= base) continue;
    return t.contains('SnackBar(');
  }
  return false;
}

void main() {
  test('every fixed animation duration in the app goes through Motion.of, or is on the list', () {
    final found = <String>[];
    final files = [...Directory('lib/ui').listSync().whereType<File>(), File('lib/main.dart')].where((f) => f.path.endsWith('.dart'));
    for (final f in files) {
      final name = f.uri.pathSegments.last;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final l = lines[i];
        // `duration:` (and `transitionDuration:` / `reverseTransitionDuration:`, which a case-sensitive
        // substring check used to miss) with a literal time, unless it is already gated by Motion.of.
        final literal = RegExp(r'(?:transitionDuration|reverseTransitionDuration|duration): const Duration\(').hasMatch(l);
        if (!literal || l.contains('Motion.of(')) continue;
        if (_isSnackBarTime(lines, i)) continue;
        if ((_allowed[name] ?? const []).any(l.contains)) continue;
        found.add('$name:${i + 1}: ${l.trim()}');
      }
    }
    expect(found, isEmpty, reason: 'durations that ignore "remove animations":\n${found.join('\n')}');
  });

  test('a snackbar keeps its time on screen, but an animation duration is still reported', () {
    const snackBar = [
      '        ScaffoldMessenger.of(context).showSnackBar(',
      '          SnackBar(',
      '            content: Text(tr(\'Message cancelled\')),',
      '            duration: const Duration(seconds: 6),',
      '          ),',
      '        );',
    ];
    expect(_isSnackBarTime(snackBar, 3), isTrue, reason: 'the message stays 6 s, animations off or not');
    expect(_isSnackBarTime(['SnackBar(content: x, duration: const Duration(seconds: 6))'], 0), isTrue);

    // Not a snackbar: reported as before, even at six seconds or right after a closed one.
    const animation = ['AnimationController(vsync: this, duration: const Duration(seconds: 6)),'];
    expect(_isSnackBarTime(animation, 0), isFalse);
    const afterSnackBar = [
      '    SnackBar(content: x),',
      '    AnimationController(vsync: this, duration: const Duration(seconds: 6)),',
    ];
    expect(_isSnackBarTime(afterSnackBar, 1), isFalse, reason: 'the closed snackbar above is not this duration\'s');
  });
}
