import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_backend.dart';
import 'package:griphub_agent/agent/agent_client.dart';
import 'package:griphub_agent/agent/remote_profile.dart';

import 'support/fake_backup_key_vault.dart';

/// SECR-02: the key to the server's automatic backups is sealed with the phone's Keystore before it reaches
/// `remote.json`, and a plaintext key left by an older version is moved there on the first read.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const vault = FakeBackupKeyVault();
  final key = 'ab' * 32;

  RemoteProfile profileWith(String? backupKey) =>
      RemoteProfile(host: 'vps.example.com', port: 22, user: 'griphub', hostKey: 'ssh-ed25519 AAAA', active: true, backupKey: backupKey);

  late Directory home;
  setUp(() => home = Directory.systemTemp.createTempSync('gh-backup-key-'));
  tearDown(() => home.deleteSync(recursive: true));

  File file() => File('${home.path}/.griphub/remote.json');

  test('a key saved from memory is sealed on disk and comes back after a restart', () async {
    final store = RemoteProfileStore(file(), vault: vault);
    final saved = await store.save(profileWith(key));
    expect(saved.backupKeySealed, isNotNull);

    final written = file().readAsStringSync();
    expect(written.contains(key), isFalse, reason: 'the plain key is not in remote.json');
    expect(jsonDecode(written)['backupKey'], isNull, reason: 'the old plaintext field is not written at all');
    expect(jsonDecode(written)['backupKeySealed'], isNotEmpty);

    // A fresh store, as after the app restarts: the sealed copy is opened into memory.
    final back = await RemoteProfileStore(file(), vault: vault).loadSecured();
    expect(back!.backupKey, key);
    expect(back.backupKeySealed, isNotNull);
    expect(back.active, isTrue);
    expect(back.host, 'vps.example.com');
  });

  test('an old plaintext key is sealed and removed from the file on the first read', () async {
    file().parent.createSync(recursive: true);
    file().writeAsStringSync(
      jsonEncode({
        'host': 'vps.example.com',
        'port': 22,
        'user': 'griphub',
        'hostKey': 'ssh-ed25519 AAAA',
        'active': true,
        'backupKey': key,
      }),
    );

    final store = RemoteProfileStore(file(), vault: vault);
    final migrated = await store.loadSecured();
    expect(migrated!.backupKey, key);
    expect(migrated.backupKeySealed, isNotNull, reason: 'the key was sealed');
    final written = file().readAsStringSync();
    expect(written.contains(key), isFalse, reason: 'the plaintext field is gone from remote.json');
    expect(jsonDecode(written).containsKey('backupKey'), isFalse);
    expect(jsonDecode(written)['backupKeySealed'], isNotEmpty);

    // And it still opens later, without another migration.
    final again = await RemoteProfileStore(file(), vault: vault).loadSecured();
    expect(again!.backupKey, key);
  });

  test('without a Keystore the key is not written in plaintext', () async {
    final store = RemoteProfileStore(file());
    await expectLater(store.save(profileWith(key)), throwsA(isA<StateError>()));
    expect(file().existsSync(), isFalse, reason: 'nothing was written rather than the key in the clear');
  });

  test('a sealed key that cannot be opened leaves the server usable without it', () async {
    final store = RemoteProfileStore(file(), vault: vault);
    await store.save(profileWith(key));

    final back = await RemoteProfileStore(file(), vault: const _BrokenVault()).loadSecured();
    expect(back!.backupKey, isNull, reason: 'not readable on this device');
    expect(back.hasBackupKey, isTrue, reason: 'but its sealed copy is still there');
    expect(back.host, 'vps.example.com');
    expect(back.active, isTrue);
  });

  test('the method channel seals and opens the key (the Kotlin side is not run here)', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final called = <String>[];
    messenger.setMockMethodCallHandler(PlatformBackend.method, (call) async {
      called.add(call.method);
      final args = (call.arguments as Map).cast<String, Object?>();
      switch (call.method) {
        case 'sealBackupKey':
          return vault.seal(args['key'] as String);
        case 'openBackupKey':
          return vault.open(args['sealed'] as String);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(PlatformBackend.method, null));

    const keystore = KeystoreBackupKeyVault();
    final sealed = await keystore.seal(key);
    expect(sealed, isNot(key));
    expect(sealed.contains(key), isFalse);
    expect(await keystore.open(sealed), key);
    expect(called, ['sealBackupKey', 'openBackupKey']);
  });
}

/// A vault whose sealed copies cannot be opened: what an invalidated Keystore key looks like to the app.
class _BrokenVault implements BackupKeyVault {
  const _BrokenVault();

  @override
  Future<String> seal(String key) async => 'sealed:made-elsewhere';

  @override
  Future<String?> open(String sealed) async => null;
}
