// ARS-04: the server switch must keep pointing the client and the files at the server (or the phone)
// and restart the agent exactly when the choice changes. These cases run against the public
// `agent.remote` API, so they lock the behavior before and after RemoteMode stops knowing the
// controller.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_backend.dart';
import 'package:griphub_agent/agent/agent_client.dart';
import 'package:griphub_agent/agent/agent_controller.dart';
import 'package:griphub_agent/agent/agent_fs.dart';
import 'package:griphub_agent/agent/remote_profile.dart';
import 'package:griphub_agent/agent/remote_fs.dart';

import 'support/fake_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      PlatformBackend.method,
      (call) async => null,
    );
  });

  late Directory tmp;
  late RemoteSetup setup;
  late RemoteProfileStore store;
  late FakeBackend backend;
  late AgentController agent;

  RemoteProfile profile({bool active = false}) => RemoteProfile(
    host: 'agent.example.com',
    port: 2222,
    user: 'me',
    hostKey: 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA',
    active: active,
  );

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('gh-remote-behavior-');
    setup = RemoteSetup(home: '${tmp.path}/home', ssh: 'ssh');
    store = RemoteProfileStore(File('${setup.home}/.griphub/remote.json'));
    backend = FakeBackend()
      ..onCommand = (c) => switch (c['type']) {
        'hello' || 'state' => {'sessionId': 's', 'sessionFile': 's.jsonl', 'cwd': '/w', 'isStreaming': false},
        'messages' || 'providers' || 'models' || 'subagent_list' || 'job_list' => const [],
        'backup_restore_server' => {'restored': 1},
        _ => <String, dynamic>{},
      };
    agent = AgentController(AgentClient(backend: backend)..backoff = ((_) => const Duration(milliseconds: 20)));
  });

  tearDown(() async {
    await agent.client.stop();
    agent.dispose();
    tmp.deleteSync(recursive: true);
  });

  Future<void> boot() async {
    await agent.boot();
    expect(agent.status, BootStatus.ready, reason: agent.bootError);
    // Let the refreshes started by boot settle before a restart.
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }

  test('a saved server in use points the client and the files at it, without a restart', () {
    store.save(profile(active: true));
    agent.remote.configure(setup: setup, store: store);

    expect(agent.remote.active, isTrue);
    expect(agent.client.isRemote, isTrue);
    expect(agent.client.remote!.argv, contains('griphub-vps'));
    expect(agent.fs, isA<RemoteFs>());
    expect(agent.fs.isLocal, isFalse);
    expect(backend.starts, 0);

    // And the other way, still without a start.
    store.save(profile());
    agent.remote.configure(setup: setup, store: store);
    expect(agent.remote.active, isFalse);
    expect(agent.client.isRemote, isFalse);
    expect(agent.fs, isA<LocalFs>());
    expect(backend.starts, 0, reason: 'reading the saved choice never starts the agent');
  });

  test('switching to the phone and back changes the client and the files, one restart each time', () async {
    store.save(profile(active: true));
    agent.remote.configure(setup: setup, store: store);
    await boot();
    expect(backend.starts, 1, reason: 'one start for the boot');

    await agent.remote.use(false);
    expect(agent.remote.active, isFalse);
    expect(agent.client.isRemote, isFalse);
    expect(agent.fs, isA<LocalFs>());
    expect(backend.starts, 2, reason: 'switching to the phone restarts once');
    expect(agent.status, BootStatus.ready, reason: agent.bootError);

    await agent.remote.use(true);
    expect(agent.remote.active, isTrue);
    expect(agent.client.isRemote, isTrue);
    expect(agent.fs, isA<RemoteFs>());
    expect(backend.starts, 3, reason: 'switching to the server restarts once');
    expect(agent.status, BootStatus.ready, reason: agent.bootError);

    // The same choice again is a no-op, not another restart.
    await agent.remote.use(true);
    expect(backend.starts, 3, reason: 'the same choice again is a no-op');
  });

  test('a key unlock that finishes after the choice changed does not bring the old server back', () async {
    final vault = _GatedVault();
    store.save(profile(active: true).copyWith(backupKeySealed: 'sealed:${'a' * 64}'));
    store.vault = vault;
    agent.remote.configure(setup: setup, store: store);
    expect(agent.remote.active, isTrue);

    // The key is still opening while the user goes back to the phone.
    await agent.remote.use(false);
    expect(agent.remote.active, isFalse);
    expect(agent.client.isRemote, isFalse);
    expect(agent.fs, isA<LocalFs>());

    vault.opened.complete('a' * 64);
    await pumpEventQueue();

    expect(agent.remote.active, isFalse, reason: 'the choice made while the key was opening stands');
    expect(agent.client.isRemote, isFalse);
    expect(agent.fs, isA<LocalFs>());
    expect(store.load()!.active, isFalse);
  });

  test('saving a new server while one is in use goes back to the phone and restarts', () async {
    store.save(profile(active: true));
    agent.remote.configure(setup: setup, store: store);
    await boot();
    expect(backend.starts, 1, reason: 'one start for the boot');

    final code =
        'griphub1:${_setupCode(host: 'new.example.com', port: 2200, user: 'new', key: 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA')}';
    final saved = agent.remote.saveCode(code);
    expect(saved.host, 'new.example.com');
    expect(agent.remote.profile!.host, 'new.example.com');
    expect(agent.remote.active, isFalse, reason: 'the new server is tested before it is used');
    expect(agent.client.isRemote, isFalse);
    expect(agent.fs, isA<LocalFs>());
    // saveCode starts the restart without waiting (the terminal keeps working while the agent restarts).
    for (var i = 0; i < 200 && backend.starts < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(backend.starts, 2, reason: 'the active server was let go: restart once');
  });

  test('saving a new server while none is in use does not restart the agent', () async {
    store.save(profile());
    agent.remote.configure(setup: setup, store: store);
    await boot();
    expect(backend.starts, 1, reason: 'one start for the boot');

    final code =
        'griphub1:${_setupCode(host: 'new.example.com', port: 2200, user: 'new', key: 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA')}';
    final saved = agent.remote.saveCode(code);
    expect(saved.host, 'new.example.com');
    expect(agent.remote.active, isFalse);
    expect(agent.client.isRemote, isFalse);
    expect(agent.fs, isA<LocalFs>());
    // There was no server to let go, so nothing may start a restart; wait long enough to catch one.
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(backend.starts, 1, reason: 'saving a server that is not in use does not restart');
  });

  test('forgetting the server in use goes back to the phone and restarts', () async {
    store.save(profile(active: true));
    agent.remote.configure(setup: setup, store: store);
    await boot();
    expect(backend.starts, 1, reason: 'one start for the boot');

    await agent.remote.forget();
    expect(agent.remote.configured, isFalse);
    expect(agent.client.isRemote, isFalse);
    expect(agent.fs, isA<LocalFs>());
    expect(backend.starts, 2, reason: 'forgetting the server in use restarts once');
    expect(File(setup.keyPath).existsSync(), isFalse);
    expect(File(setup.configPath).existsSync(), isFalse);
  });

  test('forgetting an unused server clears it without a restart', () async {
    store.save(profile());
    agent.remote.configure(setup: setup, store: store);
    await boot();
    expect(backend.starts, 1, reason: 'one start for the boot');

    await agent.remote.forget();
    expect(agent.remote.configured, isFalse);
    expect(agent.remote.active, isFalse);
    expect(agent.client.isRemote, isFalse);
    expect(agent.fs, isA<LocalFs>());
    expect(backend.starts, 1, reason: 'there was no server in use to restart for');
    expect(File(setup.keyPath).existsSync(), isFalse);
    expect(File(setup.configPath).existsSync(), isFalse);
  });

  test('restoring a server backup on the phone asks the host, then restarts the agent', () async {
    store.save(profile());
    agent.remote.configure(setup: setup, store: store);
    await boot();
    expect(backend.starts, 1, reason: 'one start for the boot');
    // The host restores with the key; the profile here already has it in the clear.
    agent.remote.profile = agent.remote.profile!.copyWith(backupKey: 'a' * 64);

    final r = await agent.remote.restoreOnPhone(File('${tmp.path}/auto-1.ghs'));
    expect(r['restored'], 1);
    expect(backend.starts, 2, reason: 'reading the restored state restarts once');
    expect(agent.status, BootStatus.ready, reason: agent.bootError);
  });

  test('a zip backup from the server is fetched through the files the controller uses now', () async {
    store.save(profile(active: true));
    agent.remote.configure(setup: setup, store: store);
    await boot();

    final source = File('${tmp.path}/auto-1700000000000.ghb')..writeAsStringSync('backup');
    backend.onCommand = (c) => switch (c['type']) {
      'auto_backup_status' => {
        'enabled': true,
        'backups': [
          {'name': 'auto-1700000000000.ghb', 'path': source.path, 'size': source.lengthSync()},
        ],
      },
      _ => <String, dynamic>{},
    };
    // The screen may replace the files independently of the remote setting; the pull must see that.
    agent.fs = const LocalFs();

    final got = await agent.remote.pullLatestBackup();
    expect(got, isNotNull);
    expect(got!.path, '${agent.remote.backupsDir.path}/auto-1700000000000.ghb');
    expect(got.readAsStringSync(), 'backup');
    expect(agent.remote.backupPullError, isNull);
  });
}

/// A setup code with the base64 JSON the server script prints.
String _setupCode({required String host, required int port, required String user, required String key}) {
  final json = '{"v":1,"host":"$host","port":$port,"user":"$user","hostKey":"$key"}';
  return base64Encode(utf8.encode(json));
}

/// Holds the sealed key open until the test lets it finish, to put the unlock after a choice change.
class _GatedVault implements BackupKeyVault {
  final opened = Completer<String?>();

  @override
  Future<String> seal(String key) async => 'sealed:$key';

  @override
  Future<String?> open(String sealed) => opened.future;
}
