import 'models.dart';

/// The open chat's identity, status and per-chat mode: the fields the controller used to keep
/// loose. It is a plain state object; AgentController remains the ChangeNotifier and delegates its
/// public fields here so screens and tests keep the same API.
class SessionStore {
  String? id;
  String? name;
  String? file;
  String cwd = '';

  /// A plain conversation (agent/src/chatmode.ts): few tools, no project, no plan mode.
  bool isChat = false;

  /// Set when the current model is billed differently than the user may expect.
  String? billingNotice;

  bool busy = false;

  /// The verification command running now for the open chat; null when none runs.
  String? verifying;

  /// When the running turn began, by this phone's clock; null between turns.
  DateTime? turnStartedAt;

  bool planMode = false;
  String approvalMode = 'ask_risky';
  SmartRouterState smartRouter = const SmartRouterState();

  /// The open chat's routing decisions, oldest first.
  List<RoutingDecision> routingLog = const [];

  /// User turns (0-based) whose model the smart router picked: their footers say so.
  Set<int> get autoRoutedTurns => {
    for (final d in routingLog)
      if (d.kind == 'route') d.turn,
  };
}
