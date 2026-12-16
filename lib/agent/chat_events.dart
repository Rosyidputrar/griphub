import 'clock.dart';
import 'models.dart';
import 'transcript_store.dart';

/// The chat's live event stream: a turn starts/ends, messages stream in, tools run, older turns are
/// compacted, and the host changes the chat's name or thinking level.
///
/// Owns the event switch and the transcript mutation it implies. The controller supplies the turn
/// state accessors and the notification hooks, so this stays a plain coordinator.
class ChatEvents {
  ChatEvents({
    required this.transcript,
    required this.turnStartedAt,
    required this.setTurnStartedAt,
    required this.onBusy,
    required this.onRunningTool,
    required this.refreshStateQuietly,
    required this.scheduleNotify,
    required this.onSessionName,
    required this.onThinkingLevel,
  });

  final TranscriptStore transcript;
  final DateTime? Function() turnStartedAt;
  final void Function(DateTime? value) setTurnStartedAt;
  final void Function(bool value) onBusy;
  final void Function(String? tool) onRunningTool;
  final void Function() refreshStateQuietly;
  final void Function() scheduleNotify;
  final void Function(String? name) onSessionName;
  final void Function(String? level) onThinkingLevel;

  void apply(Map<String, dynamic> e) {
    switch (e['type']) {
      case 'agent_start':
        if (turnStartedAt() == null) setTurnStartedAt(clock());
        onBusy(true);
      case 'agent_settled':
        onBusy(false);
        onRunningTool(null);
        transcript.clearStreaming();
        refreshStateQuietly();
      case 'message_start':
        transcript.addMessage((e['message'] as Map).cast<String, dynamic>());
      case 'message_update':
        transcript.applyDelta((e['assistantMessageEvent'] as Map).cast<String, dynamic>());
      case 'message_end':
        final message = (e['message'] as Map).cast<String, dynamic>();
        if (message['role'] == 'assistant') transcript.finishAssistant(message);
      case 'tool_execution_start':
        transcript.startTool(e['toolCallId'] as String);
        onRunningTool(e['toolName'] as String?);
      case 'tool_execution_update':
        final run = transcript.tool(e['toolCallId'] as String);
        run.output = contentText((e['partialResult'] as Map?)?['content']);
        run.imageJob = ImageJob.fromDetails((e['partialResult'] as Map?)?['details']) ?? run.imageJob;
      case 'tool_execution_end':
        final run = transcript.tool(e['toolCallId'] as String);
        run.output = contentText((e['result'] as Map?)?['content']);
        run.images = contentImageData((e['result'] as Map?)?['content']);
        run.imageJob = ImageJob.fromDetails((e['result'] as Map?)?['details']) ?? run.imageJob;
        run.details = ((e['result'] as Map?)?['details'] as Map?)?.cast<String, dynamic>();
        run.status = e['isError'] == true ? ToolStatus.failed : ToolStatus.done;
        onRunningTool(null);
      // The older turns are being summarized; the line it adds runs a clock until compaction_end says how it went.
      case 'compaction_start':
        transcript.addEntry(
          CompactionEntry(startedAt: clock(), limit: e['reason'] == 'limit' ? (e['limit'] as num?)?.toInt() : null),
        );
      case 'compaction_end':
        final c = transcript.entries.whereType<CompactionEntry>().where((c) => c.running).lastOrNull;
        if (c != null) {
          final result = (e['result'] as Map?)?.cast<String, dynamic>();
          c
            ..running = false
            ..took = c.startedAt == null ? null : clock().difference(c.startedAt!)
            ..aborted = e['aborted'] == true
            ..error = e['errorMessage'] as String?
            ..tokensBefore = (result?['tokensBefore'] as num?)?.toInt()
            ..tokensAfter = (result?['estimatedTokensAfter'] as num?)?.toInt()
            ..credits = TranscriptStore.creditsOf(result?['griphubCost']);
          transcript.bump();
        }
      case 'session_info_changed':
        onSessionName(e['name'] as String?);
      case 'thinking_level_changed':
        onThinkingLevel(e['level'] as String?);
      default:
        return;
    }
    scheduleNotify();
  }
}
