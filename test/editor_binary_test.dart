// FUNC-B-09: binary detection must not rely on a NUL in the first 8 KiB only. These are files that are valid UTF-8
// but are not text, so the old NUL-scan (and the UTF-8 check alone) would have loaded them for editing.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/ui/editor_screen.dart';

void main() {
  test('looksBinaryContent catches binary that is valid UTF-8', () {
    expect(looksBinaryContent(utf8.encode('hello\nworld\n')), isFalse);
    expect(looksBinaryContent(utf8.encode('a\tb\r\nc')), isFalse);
    expect(looksBinaryContent([...List<int>.filled(9000, 0x61), 0]), isTrue, reason: 'a NUL after the old 8 KiB sample');
    expect(looksBinaryContent([0x61, 0x00, ...utf8.encode('text')]), isTrue);
    expect(looksBinaryContent([0xFF, 0xFE, 0x61, 0x00]), isTrue, reason: 'UTF-16 is not edited as UTF-8');
    expect(looksBinaryContent(List<int>.generate(200, (i) => i.isEven ? 0x61 : 0x01)), isTrue);
    expect(looksBinaryContent(const []), isFalse);
  });
}
