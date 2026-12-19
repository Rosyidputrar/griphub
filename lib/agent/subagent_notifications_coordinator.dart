import 'dart:async';

import 'integrations.dart';
import 'subagent_notifications.dart';
import 'subagents.dart';

/// Decides which subagent events deserve a notification and drives [SubagentNotifier].
///
/// The controller still owns the stores and event routing; this object owns the privacy rule
/// (only subagents whose chat is not on screen, or while the app is in the background) and the
/// settings fallback.
class SubagentNotifications {
  SubagentNotifications({
    required this.store,
    required this.sessionFile,
    required this.sessionId,
    required this.inBackground,
    required this.settings,
    required this.refreshSettings,
    required SubagentNotifyFn notify,
    required SubagentCancelFn cancel,
    required String Function(String) translate,
  }) : _notifier = SubagentNotifier(notify: notify, cancel: cancel, translate: translate);

  final SubagentStore store;
  final String? Function() sessionFile;
  final String? Function() sessionId;
  final bool Function() inBackground;
  final AppSettings? Function() settings;
  final Future<AppSettings?> Function() refreshSettings;
  final SubagentNotifier _notifier;

  /// Whether [s] belongs to the open chat.
  bool _isOpen(SubagentState s) => s.parentSessionFile == sessionFile() || s.parentSessionFile == sessionId();

  /// Whether nobody is looking at [s]'s card right now.
  bool _unseen(SubagentState s) => inBackground() || !_isOpen(s);

  /// Settings drive the notification toggles. They are loaded at boot, but a record can arrive
  /// first; then they are fetched before deciding.
  Future<AppSettings?> _settings() async =>
      settings() ?? await refreshSettings().then<AppSettings?>((s) => s).catchError((_) => null);

  /// Keeps the running notification in step with the active subagents nobody is looking at.
  Future<void> syncRunning() async {
    final current = await _settings();
    await _notifier.syncRunning(
      store.all.where((s) => s.isActive && _unseen(s)).toList()..sort((a, b) => a.createdAt.compareTo(b.createdAt)),
      enabled: current?.subagentNotifyRunning ?? true,
    );
  }

  /// Drives notifications from a subagent record. Only subagents nobody is looking at notify; an
  /// open chat in the foreground already shows its cards. [answeredApproval] is the request the
  /// record ended (if any).
  Future<void> syncRecord(Map<String, dynamic> record, String? answeredApproval) async {
    if (answeredApproval != null) unawaited(_notifier.cancelApproval(answeredApproval));
    switch (record['type']) {
      // Membership changes only: tool events stream far too often to re-post a notification for,
      // and they never change the set.
      case 'subagent_started' || 'subagent_status' || 'subagent_queued':
        await syncRunning();
      case 'subagent_finished':
        final s = store[(record['subagent'] as Map)['id'] as String? ?? ''];
        await syncRunning();
        if (s != null && _unseen(s)) {
          final current = await _settings();
          await _notifier.notifyFinished(
            s,
            notifyDone: current?.subagentNotifyDone ?? true,
            notifyFailed: current?.subagentNotifyFailed ?? true,
          );
        }
      case 'subagent_approval_request':
        final s = store[record['subagentId'] as String? ?? ''];
        final ap = s?.approval;
        if (s != null && ap != null && _unseen(s)) {
          final current = await _settings();
          // Still pending after the settings round-trip?
          if (s.approval?.approvalId != ap.approvalId) return;
          await _notifier.notifyApproval(s, ap, enabled: current?.subagentNotifyApproval ?? true);
        }
    }
  }
}
