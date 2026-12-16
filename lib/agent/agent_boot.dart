import 'package:flutter/foundation.dart';

import 'agent_client.dart';

enum BootStatus { starting, ready, failed }

/// The agent's start/stop lifecycle: the status the root watches, the failure text the server boot screen
/// shows, the hello state and the retry count.
///
/// It knows only the client, how to apply the host's state, how to notify, and what to load once the host
/// is up. The controller remains the ChangeNotifier and the place where the rest of the app state lives.
class AgentBoot {
  AgentBoot({required this.client, required this.applyState, required this.notify, required this.onReady});

  final AgentClient client;

  /// Applies the host's `hello` state (the controller's `_applyState`).
  final void Function(Map<String, dynamic> state) applyState;

  final void Function() notify;

  /// Loads what the screens need once the host is up (providers, history, settings, offline prompts).
  final Future<void> Function() onReady;

  /// The root listens only to boot status changes: streaming notifications must not rebuild the whole app (PERF-04).
  final bootStatus = ValueNotifier<BootStatus>(BootStatus.starting);
  BootStatus _status = BootStatus.starting;
  BootStatus get status => _status;
  set status(BootStatus value) {
    _status = value;
    // A late boot can finish after the app is gone: never touch a disposed notifier.
    if (!_disposed && bootStatus.value != value) bootStatus.value = value;
  }

  bool _disposed = false;
  String? bootError;

  /// Failed starts in a row (0 once one works): how long the server boot screen waits before trying again.
  int bootFailures = 0;

  /// The boot under way, so a second one joins it (see [boot]).
  Future<void>? _booting;

  Map<String, dynamic> info = const {};

  /// One boot at a time: a second "Try again" during the first joins it instead of racing its start (and its
  /// `ready`) and leaving one of the two waiting out the timeout.
  Future<void> boot() {
    if (_disposed) return Future.value();
    final running = _booting;
    if (running != null) return running;
    final done = _boot();
    _booting = done;
    done.whenComplete(() {
      if (identical(_booting, done)) _booting = null;
    }).ignore();
    return done;
  }

  Future<void> _boot() async {
    if (_disposed) return;
    status = BootStatus.starting;
    bootError = null;
    notify();
    try {
      await client.start();
      if (_disposed) return;
      info = await client.call<Map<String, dynamic>>('hello');
      if (_disposed) return;
      applyState(info);
      // Home can appear now: the transcript and the model list load while it is on screen (PERF-06). A long chat no
      // longer holds the first frame, and its pictures stay encoded until a card shows them (PERF-02).
      status = BootStatus.ready;
      bootFailures = 0;
      notify();
      await onReady();
    } catch (e) {
      if (_disposed) return;
      status = BootStatus.failed;
      bootFailures++;
      final tail = client.stderrTail;
      bootError = [
        e.toString(),
        if (tail.isNotEmpty) tail.skip(tail.length > 20 ? tail.length - 20 : 0).join('\n'),
      ].join('\n\n');
    }
    if (_disposed) return;
    notify();
  }

  Future<void> restart() async {
    if (_disposed) return;
    status = BootStatus.starting;
    notify();
    await client.stop();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await boot();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    bootStatus.dispose();
  }
}
