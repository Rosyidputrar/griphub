// ARS-04: RemoteMode gets the link, the files and the restart from the app that owns it, not from
// AgentController itself. These cases construct it with plain callbacks, which is the point of the
// seam: the dependency goes one way.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_backend.dart';
import 'package:griphub_agent/agent/agent_client.dart';
import 'package:griphub_agent/agent/agent_fs.dart';
import 'package:griphub_agent/agent/remote_mode.dart';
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
  late AgentClient client;

  RemoteProfile profile({bool active = false}) => RemoteProfile(
    host: 'agent.example.com',
    port: 2222,
    user: 'me',
    hostKey: 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA',
    active: active,
  );

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('gh-remote-ports-');
    setup = RemoteSetup(home: '${tmp.path}/home', ssh: 'ssh');
    store = RemoteProfileStore(File('${setup.home}/.griphub/remote.json'));
    client = AgentClient(backend: FakeBackend());
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  test('the ports point the client and the files at the chosen agent, and restart only on a change', () async {
    store.save(profile(active: true));
    AgentFs fs = const LocalFs();
    var restarts = 0;
    final mode = RemoteMode(client: client, fs: () => fs, setFs: (next) => fs = next, restart: () async => restarts++);
    addTearDown(mode.dispose);

    mode.configure(setup: setup, store: store);
    expect(mode.active, isTrue);
    expect(client.isRemote, isTrue);
    expect(fs, isA<RemoteFs>());
    expect(restarts, 0, reason: 'reading the saved choice does not restart');

    await mode.use(false);
    expect(mode.active, isFalse);
    expect(client.isRemote, isFalse);
    expect(fs, isA<LocalFs>());
    expect(restarts, 1);

    await mode.use(false);
    expect(restarts, 1, reason: 'the same choice again is a no-op');
  });

  test('RemoteMode does not know the controller', () {
    final source = File('lib/agent/remote_mode.dart').readAsStringSync();
    final imports = RegExp(
      r'''^\s*import\s+['"]([^'"]+)['"]''',
      multiLine: true,
    ).allMatches(source).map((m) => m.group(1)!);
    expect(
      imports.where((i) => i == 'agent_controller.dart' || i.endsWith('/agent_controller.dart')),
      isEmpty,
      reason: 'any import form of the controller would bring the cycle back',
    );
    expect(source, isNot(contains('AgentController')));
  });
}
