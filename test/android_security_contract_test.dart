// QA-06: the security-critical Kotlin side (SecureKey.kt, Updater.kt) has no instrumented tests, and this
// checkout has no Android emulator/Gradle test task, so the checks below are a static contract over the exact
// source the APK ships. They are not a substitute for instrumentation (they cannot run AES-GCM or hash a file);
// they fail when a refactor drops a property that the native security argument depends on. The residual gap is
// documented in README.md ("Testing").
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) {
  final file = File(path);
  expect(file.existsSync(), isTrue, reason: '$path is part of the shipped Android security boundary');
  return file.readAsStringSync();
}

void main() {
  test('SecureKey uses AES-GCM with a 256-bit Keystore key and a 12-byte IV in front', () {
    final key = _read('android/app/src/main/kotlin/id/griphub/agent/SecureKey.kt');
    expect(key, contains('Cipher.getInstance("AES/GCM/NoPadding")'));
    expect(key, contains('KeyGenParameterSpec.Builder'));
    expect(key, contains('KeyProperties.BLOCK_MODE_GCM'));
    expect(key, contains('KeyProperties.ENCRYPTION_PADDING_NONE'));
    expect(key, contains('setKeySize(256)'));
    // The IV is the GCM default 12 bytes, read back with a 128-bit tag at offset 0.
    expect(key, contains('GCMParameterSpec(128, bytes, 0, 12)'));
    expect(key, contains('cipher.doFinal(bytes, 12, bytes.size - 12)'));
    expect(key, contains('require(bytes.size > 12)'), reason: 'a sealed value shorter than IV+tag is refused');
    expect(key, isNot(contains('setRandomizedEncryptionRequired(false)')));
  });

  test('Updater refuses a download with no digest and compares the SHA-256 before installing', () {
    final updater = _read('android/app/src/main/kotlin/id/griphub/agent/Updater.kt');
    expect(updater, contains('return "missing_digest"'));
    expect(updater, contains('if (sha256(file) != expected)'));
    expect(updater, contains('MessageDigest.getInstance("SHA-256")'));
    expect(updater, contains('joinToString("") { "%02x".format(it) }'));
    expect(updater, contains('.putString("sha256", sha256?.lowercase())'));
  });

  test('this checkout has no instrumented Android test harness (residual QA-06 gap)', () {
    final androidTests = Directory('android/app/src')
        .listSync(recursive: true)
        .whereType<Directory>()
        .where((d) => d.path.endsWith('/androidTest') || d.path.endsWith('/test'))
        .toList();
    // When one is added, this test must be deleted together with the README note, not kept as a false guard.
    expect(androidTests, isEmpty, reason: 'instrumentation would replace this static contract');
  });
}
