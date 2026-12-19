import 'dart:async';

import 'chat_events.dart';
import 'features.dart';
import 'follow_up_queue.dart';
import 'host_messages.dart';
import 'jobs.dart';
import 'memory_store.dart';
import 'model_store.dart';
import 'models.dart';
import 'subagent_notifications_coordinator.dart';
import 'subagents.dart';
import 'transcript_store.dart';

/// The host's non-turn records: subagents, jobs, auth, memory, verification, routing, state, notices,
/// reconnects and the host process ending.
///
/// It dispatches; the controller supplies the stores and the few state hooks. The live chat event
/// stream itself is [ChatEvents].
class HostRecords {
  HostRecords({
    required this.events,
    required this.subagents,
    required this.subagentNotifications,
    required this.models,
    required this.jobs,
    required this.features,
    required this.followUps,
    required this.memory,
    required this.transcript,
    required this.sessionId,
    required this.setTurnDone,
    required this.translate,
    required this.scheduleNotify,
    required this.notify,
    required this.addNotice,
    required this.applyState,
    required this.setVerifying,
    required this.addRouting,
    required this.fillEntryIds,
    required this.refreshProviders,
    required this.resync,
    required this.flushOffline,
    required this.isRemote,
    required this.isReady,
    required this.failHost,
  });

  final ChatEvents events;
  final SubagentStore subagents;
  final SubagentNotifications subagentNotifications;
  final ModelStore models;
  final JobStore jobs;
  final Features features;
  final FollowUpQueue followUps;
  final MemoryStore memory;
  final TranscriptStore transcript;
  final String? Function() sessionId;
  final void Function() setTurnDone;

  final String Function(String) translate;
  final void Function() scheduleNotify;
  final void Function() notify;
  final void Function(String text, {bool error}) addNotice;
  final void Function(Map<String, dynamic> state) applyState;
  final void Function(String? command) setVerifying;
  final void Function(RoutingDecision decision, Map? router) addRouting;
  final Future<void> Function() fillEntryIds;
  final Future<void> Function() refreshProviders;
  final Future<void> Function() resync;
  final Future<void> Function() flushOffline;

  final bool Function() isRemote;
  final bool Function() isReady;
  final void Function(int code) failHost;

  void apply(Map<String, dynamic> record) {
    switch (record['type']) {
      case 'event':
        events.apply((record['event'] as Map).cast<String, dynamic>());
      case 'subagent_started' ||
          'subagent_finished' ||
          'subagent_event' ||
          'subagent_status' ||
          'subagent_queued' ||
          'subagent_approval_request' ||
          'subagent_approval_dismiss':
        // The request this record ends, read before the store forgets it.
        final subId = record['subagentId'] as String? ?? ((record['subagent'] as Map?)?['id'] as String?);
        final before = subagents[subId ?? '']?.approval?.approvalId;
        subagents.applyRecord(record);
        final after = subagents[subId ?? '']?.approval?.approvalId;
        final answered = record['type'] == 'subagent_approval_dismiss'
            ? record['approvalId'] as String? ?? before
            : (before != null && before != after ? before : null);
        unawaited(subagentNotifications.syncRecord(record, answered));
        scheduleNotify();
      case 'auth_prompt' || 'auth_event' || 'auth_dismiss':
        models.addAuthRecord(record);
      case 'job':
        jobs.apply((record['job'] as Map).cast<String, dynamic>());
        features.setJobsRunning(jobs.running);
        scheduleNotify();
      // The turn is over: its last reply shows how long it took.
      case 'agent_done' when record['turnMs'] is num && record['retrying'] != true:
        transcript.setLastTurnMs((record['turnMs'] as num).toInt());
        setTurnDone();
        scheduleNotify();
        // A message heard live has no entry id yet: the host says them now that the turn is saved.
        unawaited(fillEntryIds());
      // GripHub's model list changed on its daily refresh: reload the picker.
      case 'models_changed':
        unawaited(refreshProviders().catchError((_) {}));
      case 'notice':
        // Startup hints ("no models") are covered by the empty state; the rest
        // (model fallback, triggers) are worth showing.
        final message = record['message'] as String? ?? '';
        // A request ended by a limit (the daily budget, the tool-call cap) is a stop the person has to act on, not a hint.
        if (!message.startsWith('No models available')) addNotice(message, error: limitStopOf(message) != null);
      // The host changed session state on its own (e.g. a fallback model).
      case 'prompt_queue':
        followUps.apply(record);
      case 'state':
        applyState((record['state'] as Map).cast<String, dynamic>());
        notify();
      // A memory proposal was made or decided (agent/src/memory.ts).
      case 'memory_proposal':
        final p = MemoryProposal((record['proposal'] as Map).cast<String, dynamic>());
        memory.put(p);
        notify();
      // "ingat ini": kept at once, or refused (a secret, not a fact): said quietly in the chat.
      case 'memory_saved':
        final entry = (record['entry'] as Map?)?['text'] as String? ?? '';
        addNotice(translate('Remembered: {fact}').replaceAll('{fact}', entry));
      case 'memory_refused':
        addNotice('${translate('Not remembered')}: ${translate(record['reason'] as String? ?? '')}');
      // Self-verification's check started or ended (agent/src/verify.ts).
      case 'verify' when record['sessionId'] == null || record['sessionId'] == sessionId():
        setVerifying(record['phase'] == 'running' ? record['command'] as String? : null);
        notify();
      // A routing decision of the open chat, as it happened (agent/src/smartrouter.ts).
      case 'routing' when record['sessionId'] == sessionId():
        addRouting(
          RoutingDecision((record['decision'] as Map).cast<String, dynamic>()),
          record['smartRouter'] is Map ? record['smartRouter'] as Map : null,
        );
        notify();
      case 'error':
        addNotice(readableError(record['message'] as String? ?? 'Error'), error: true);
      // A server link that could not replay what it missed: reload instead.
      case 'resync':
        unawaited(resync());
      // Back without a gap: what was typed meanwhile goes now. After a gap, resync sends it once the chat is reloaded.
      case 'reconnected' when record['resync'] != true:
        unawaited(flushOffline());
      // On a server agent an exit is the link dropping, not the host: the client reconnects by itself.
      case 'exit' when isRemote():
        break;
      case 'exit':
        if (isReady()) failHost(record['code'] as int? ?? -1);
    }
  }
}
