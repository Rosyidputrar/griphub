import 'models.dart';
import 'sent_attachments.dart';

/// The open chat's transcript: entries, tool runs, the assistant message being streamed and the
/// attachment batches waiting for their echoed user message.
///
/// SessionStore owns the chat identity and the controller owns event routing; this object owns the
/// transcript mutation rules (history append, deltas, reset, notices) and can be driven in tests.
class TranscriptStore {
  TranscriptStore({required this.sessionId, required this.notify});

  /// The chat the transcript belongs to (for sent-attachment records).
  final String? Function() sessionId;
  final void Function() notify;

  final entries = <ChatEntry>[];
  final tools = <String, ToolRun>{};

  /// Bumped whenever the transcript's structure or a turn's final reply changes, so expensive
  /// derived views (the turn footers) can cache per version instead of rescanning every frame.
  int version = 0;

  /// Bumped only when the transcript is replaced/reset (a chat switch, history reload, rewind/fork),
  /// not on every append. Async fills use this to detect a stale reply.
  int generation = 0;

  AssistantEntry? _streaming;
  final _pendingAttachments = <List<SentAttachment>>[];

  void bump() => version++;

  void clearStreaming() => _streaming = null;

  /// Starts a tool run (a live event), replacing any run already under that id.
  ToolRun startTool(String id) {
    final run = ToolRun(id);
    tools[id] = run;
    return run;
  }

  /// The tool run for [id], making one if the event arrived without a start.
  ToolRun tool(String id) => tools.putIfAbsent(id, () => ToolRun(id));

  /// Adds a transcript entry that is not a host message (the compaction line) and bumps the version.
  void addEntry(ChatEntry entry) {
    entries.add(entry);
    version++;
  }

  /// Puts the host's turn duration on the last assistant entry and bumps the version.
  void setLastTurnMs(int ms) {
    final last = entries.lastWhere((e) => e is AssistantEntry, orElse: () => NoticeEntry(''));
    if (last is AssistantEntry) last.turnMs = ms;
    version++;
  }

  void queueAttachments(List<SentAttachment> files) {
    if (files.isNotEmpty) _pendingAttachments.add(files);
  }

  /// Drops a queued batch that never reached the transcript (refused send).
  void retractAttachments(List<SentAttachment> files) {
    for (var i = _pendingAttachments.length - 1; i >= 0; i--) {
      if (identical(_pendingAttachments[i], files)) {
        _pendingAttachments.removeAt(i);
        return;
      }
    }
  }

  /// Adds a message heard live, or one read from history.
  void addMessage(Map<String, dynamic> m, {bool fromHistory = false}) {
    version++;
    switch (m['role']) {
      case 'user' when fromHistory:
        // The ordinal among user messages is assigned here, at append time, so it always matches
        // the transcript order — including history reloads and rewind-and-resend (which reuses it).
        final ordinal = entries.whereType<UserEntry>().length;
        addSavedMessage(
          m,
          entries,
          tools,
          attached: SentAttachments.instance.forMessage(sessionId(), ordinal),
        );
      case 'user':
        final ordinal = entries.whereType<UserEntry>().length;
        final attached = _pendingAttachments.isNotEmpty ? _pendingAttachments.removeAt(0) : const <SentAttachment>[];
        if (attached.isNotEmpty) SentAttachments.instance.record(sessionId(), ordinal, attached);
        addSavedMessage(m, entries, tools, attached: attached);
      case 'assistant' when !fromHistory:
        final entry = AssistantEntry();
        if ((m['content'] as List?)?.isNotEmpty == true) entry.applyMessage(m);
        entry.streaming = true;
        entries.add(entry);
        _streaming = entry;
      default:
        addSavedMessage(m, entries, tools);
    }
  }

  /// The host's final assistant message for the streamed one.
  void finishAssistant(Map<String, dynamic> message) {
    (_streaming ?? lastAssistant())?.applyMessage(message);
    _streaming = null;
    version++;
  }

  /// Adds a message as the chat's file keeps it to [entries] (and a tool's result to [tools]):
  /// history, or the turns a summary replaced ([summarizedTurns]). [attached]: the files sent with
  /// a user message.
  static void addSavedMessage(
    Map<String, dynamic> m,
    List<ChatEntry> entries,
    Map<String, ToolRun> tools, {
    List<SentAttachment> attached = const [],
  }) {
    switch (m['role']) {
      case 'user':
        final (text, reads) = splitVisionReads(contentText(m['content']));
        entries.add(UserEntry(
          text,
          images: contentImages(m['content']),
          attachments: attached,
          visionReads: reads,
          entryId: m['griphubEntryId'] as String?,
        ));
      case 'assistant':
        entries.add(
          AssistantEntry()
            ..applyMessage(m)
            ..streaming = false,
        );
      case 'toolResult':
        final run = tools.putIfAbsent(m['toolCallId'] as String, () => ToolRun(m['toolCallId'] as String));
        run.output = contentText(m['content']);
        run.images = contentImageData(m['content']);
        run.imageJob = ImageJob.fromDetails(m['details']);
        run.details = (m['details'] as Map?)?.cast<String, dynamic>();
        run.status = m['isError'] == true ? ToolStatus.failed : ToolStatus.done;
      case 'bashExecution':
        entries.add(NoticeEntry('\$ ${m['command']}\n${m['output']}'));
      case 'compactionSummary':
        entries.add(
          CompactionEntry(running: false, tokensBefore: (m['tokensBefore'] as num?)?.toInt())
            ..credits = creditsOf(m['griphubCost']),
        );
      // A background job's result: the host's message to the agent, shown as a notice of the job's end.
      case 'custom' when m['customType'] == 'griphub_job':
        final job = (m['details'] as Map?)?['job'];
        if (job is Map) entries.add(JobEntry(job.cast<String, dynamic>()));
      case 'custom' when m['customType'] == 'griphub_verify':
        final details = m['details'];
        if (details is Map) entries.add(VerifyEntry(details.cast<String, dynamic>()));
    }
  }

  /// The credits of a host cost estimate (`griphubCost`), or null.
  static double? creditsOf(Object? cost) => cost is Map ? (cost['credits'] as num?)?.toDouble() : null;

  void applyDelta(Map<String, dynamic> d) {
    final entry = _streaming ??= lastAssistant();
    if (entry == null) return;
    final index = d['contentIndex'] as int? ?? 0;
    switch (d['type']) {
      case 'text_start':
        entry.block(index, BlockKind.text);
      case 'text_delta':
        entry.block(index, BlockKind.text).buffer.write(d['delta'] ?? '');
      case 'text_end':
        entry.block(index, BlockKind.text).text = d['content'] as String? ?? '';
      case 'thinking_start':
        entry.block(index, BlockKind.thinking);
      case 'thinking_delta':
        entry.block(index, BlockKind.thinking).buffer.write(d['delta'] ?? '');
      case 'thinking_end':
        entry.block(index, BlockKind.thinking).text = d['content'] as String? ?? '';
      case 'toolcall_start':
        entry.block(index, BlockKind.toolCall)
          ..toolCallId = d['id'] as String?
          ..toolName = d['toolName'] as String?;
      case 'toolcall_delta':
        final block = entry.block(index, BlockKind.toolCall);
        block.toolCallId ??= d['id'] as String?;
        block.toolName ??= d['toolName'] as String?;
        block.buffer.write(d['delta'] ?? '');
      case 'toolcall_end':
        final call = (d['toolCall'] as Map?)?.cast<String, dynamic>();
        if (call != null) {
          entry.block(index, BlockKind.toolCall)
            ..toolCallId = call['id'] as String?
            ..toolName = call['name'] as String?
            ..args = (call['arguments'] as Map?)?.cast<String, dynamic>();
        }
    }
  }

  AssistantEntry? lastAssistant() {
    for (final e in entries.reversed) {
      if (e is AssistantEntry) return e.streaming ? e : null;
    }
    return null;
  }

  void addNotice(String text, {bool error = false}) {
    entries.add(NoticeEntry(text, error: error));
    version++;
    notify();
  }

  void reset() {
    version++;
    generation++;
    entries.clear();
    tools.clear();
    _streaming = null;
    _pendingAttachments.clear();
  }
}
