import 'package:flutter/services.dart';

/// The Android channels' names, declared once (ARS-07): the Dart side and tests all go through these, so a rename
/// cannot leave one caller (or one mock) on the old name. [PlatformBackend] owns the transport; UI code asks
/// [AgentClient] (or the backend) rather than opening a channel of its own.
abstract final class PlatformChannels {
  /// `start`, `send`, `stop`, `notify`, the companion's calls, and the rest of BridgeActivity's methods.
  static const agent = MethodChannel('griphub/agent');

  /// `{kind: stdout|stderr|exit|launch}` from the running host.
  static const events = EventChannel('griphub/agent/events');
}
