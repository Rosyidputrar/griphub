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

  /// The verification command running now for the open chat, for the activity line (agent/src/verify.ts);
  /// null when none runs.
  String? verifying;

  /// When the running turn began, by this phone's clock (from the host's count when the app joins a
  /// turn already under way); null between turns. The chat's live clock counts from here.
  DateTime? turnStartedAt;

  /// Plan mode: the agent plans first and changes nothing until approved.
  bool planMode = false;
  String approvalMode = 'ask_risky';

  /// Smart router ("Otomatis (Pintar)") for the open chat.
  SmartRouterState smartRouter = const SmartRouterState();

  /// The open chat's routing decisions, oldest first (loaded with the chat, then added to as they happen).
  List<RoutingDecision> routingLog = const [];

  /// User turns (0-based) whose model the smart router picked: their footers say so.
  Set<int> get autoRoutedTurns => {
    for (final d in routingLog)
      if (d.kind == 'route') d.turn,
  };
}
