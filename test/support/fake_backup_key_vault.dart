import 'dart:convert';

import 'package:griphub_agent/agent/remote_profile.dart';

/// A test stand-in for the phone's Keystore (SecureKey.kt): seals reversibly, so the tests can check that the plain
/// key is not on disk and that opening the sealed copy gives it back, without an Android device.
class FakeBackupKeyVault implements BackupKeyVault {
  const FakeBackupKeyVault();

  static const _prefix = 'fake-sealed:';

  @override
  Future<String> seal(String key) async => '$_prefix${base64.encode(utf8.encode(key))}';

  @override
  Future<String?> open(String sealed) async {
    if (!sealed.startsWith(_prefix)) return null;
    try {
      return utf8.decode(base64.decode(sealed.substring(_prefix.length)));
    } on FormatException {
      return null;
    }
  }
}
