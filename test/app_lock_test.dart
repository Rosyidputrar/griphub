// QA-05: the app lock is a security control, so its gate is tested at the seams a user meets: a phone with no
// screen lock (never lock the user out), a declined or failed unlock, and the lifecycle guard around a resume.
// The 2-minute relock itself uses DateTime.now directly; a widget test cannot move the wall clock, so the constant
// is asserted and the lifecycle path is exercised without waiting (see the comment on the last test).
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/ui/app_lock.dart';
import 'package:griphub_agent/ui/theme.dart';
import 'package:local_auth_platform_interface/local_auth_platform_interface.dart';

import 'golden/harness.dart';

class _FakeAuth extends LocalAuthPlatform {
  bool supported = true;
  bool result = true;
  Object? error;
  int calls = 0;

  @override
  Future<bool> isDeviceSupported() async => supported;

  @override
  Future<bool> authenticate({
    required String localizedReason,
    required Iterable<AuthMessages> authMessages,
    AuthenticationOptions options = const AuthenticationOptions(),
  }) async {
    calls++;
    if (error != null) throw error!;
    return result;
  }
}

void main() {
  late _FakeAuth auth;
  late LocalAuthPlatform original;
  late List<MethodCall> channelCalls;

  setUp(() {
    original = LocalAuthPlatform.instance;
    auth = _FakeAuth();
    LocalAuthPlatform.instance = auth;
    channelCalls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('griphub/agent'),
      (call) async {
        channelCalls.add(call);
        return null;
      },
    );
    Appearance.instance.appLock = false;
  });

  tearDown(() {
    LocalAuthPlatform.instance = original;
    Appearance.instance.appLock = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('griphub/agent'),
      null,
    );
  });

  Future<void> pumpGate(WidgetTester tester) async {
    await pumpLook(
      tester,
      const Look(),
      const AppLockGate(child: Text('the app')),
    );
    // The unlock prompt starts in a post-frame callback and answers asynchronously.
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('a phone with no screen lock is let in instead of being locked out', (tester) async {
    Appearance.instance.appLock = true;
    auth.supported = false;
    await pumpGate(tester);
    expect(find.text('GripHub AI Agent is locked'), findsNothing);
    expect(find.text('Unlock'), findsNothing);
    expect(auth.calls, 0, reason: 'nothing to ask when the device cannot check');
  });

  testWidgets('a declined unlock keeps the lock screen, with the button to try again', (tester) async {
    Appearance.instance.appLock = true;
    auth.result = false;
    await pumpGate(tester);
    expect(find.text('GripHub AI Agent is locked'), findsOneWidget);
    expect(find.text('Unlock'), findsOneWidget);
    expect(find.text('the app'), findsOneWidget, reason: 'the app stays mounted under the lock');
  });

  testWidgets('an unlock that fails says what happened and stays locked', (tester) async {
    Appearance.instance.appLock = true;
    auth.error = Exception('boom');
    await pumpGate(tester);
    expect(find.text('GripHub AI Agent is locked'), findsOneWidget);
    expect(find.text('boom'), findsOneWidget);
  });

  testWidgets('FLAG_SECURE follows the setting from the first frame', (tester) async {
    Appearance.instance.appLock = true;
    await pumpGate(tester);
    expect(channelCalls.where((c) => c.method == 'setSecure').last.arguments, isTrue);
  });

  testWidgets('with app lock off, FLAG_SECURE is cleared on the same first frame', (tester) async {
    Appearance.instance.appLock = false;
    await pumpGate(tester);
    expect(channelCalls.where((c) => c.method == 'setSecure').last.arguments, isFalse);
  });

  testWidgets('the relock threshold is two minutes, and a short resume does not re-lock an open app', (tester) async {
    expect(AppLockGate.relockAfter, const Duration(minutes: 2));

    Appearance.instance.appLock = true;
    auth.result = true;
    await pumpGate(tester);
    expect(find.text('GripHub AI Agent is locked'), findsNothing, reason: 'the first unlock succeeded');

    // A pause and an immediate resume: less than relockAfter, so the open app stays open.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('GripHub AI Agent is locked'), findsNothing);
    // The full elapse of AppLockGate.relockAfter cannot be simulated here: the gate reads DateTime.now, not a
    // test clock. The threshold is asserted above; the pause/resume wiring is exercised here.
  });

  testWidgets('a resume while already locked does not fire a second prompt', (tester) async {
    Appearance.instance.appLock = true;
    auth.result = false;
    await pumpGate(tester);
    final before = auth.calls;

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 300));
    expect(auth.calls, before);
    expect(find.text('GripHub AI Agent is locked'), findsOneWidget);
  });
}
