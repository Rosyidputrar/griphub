import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../agent/agent_controller.dart';
import '../agent/drafts.dart';
import '../agent/companion.dart';
import '../agent/models.dart';
import '../agent/panel.dart';
import '../agent/pricing.dart';
import '../agent/features.dart';
import '../agent/sent_attachments.dart';
import 'companion_screen.dart' show isCompanionStep;
import 'i18n.dart';
import 'chat_extras.dart';
import 'deploy_sheet.dart';
import 'errors.dart';
import 'rewind_confirm.dart';
import 'message_menu.dart';
import 'message_views.dart';

import 'package:simple_icons/simple_icons.dart';

import 'repos_screen.dart';
import 'kit.dart';
import 'panel_screen.dart' show PanelHandoff;
import 'read_only_chat.dart';
import 'verify_view.dart';
import 'smart_router_screen.dart' show SmartRouterMark;
import 'live_clock.dart';
import 'illustration.dart';
import 'mesh.dart';
import 'model_sheet.dart';
import 'review_screen.dart';
import 'sheet.dart';
import 'tasks_screen.dart';
import 'terminal_screen.dart';
import 'server_screen.dart';
import 'settings_screen.dart';
import 'folder_picker.dart';
import 'subagent_card.dart';
import 'summarized_turns_screen.dart';
import 'theme.dart';
import 'usage_screen.dart';
import 'transfer_dialog.dart';
import 'todo_views.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.agent,
    this.initialPrompt,
    this.initialAttachments = const [],
    this.listenOnOpen = false,
    this.panel = false,
  });
  final AgentController agent;

  /// Shown in the floating panel (Fitur 4): the panel draws its own header; there are no project tools, and anything
  /// that needs approval or a coding chat is handed to the app with one tap instead of being done here.
  final bool panel;

  /// Pre-filled into the composer (quick starts, shares), for the user to finish.
  final String? initialPrompt;
  final List<Attachment> initialAttachments;

  /// Start voice input right away (the widget's Voice button).
  final bool listenOnOpen;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final scroll = ScrollController();
  final input = TextEditingController();
  final focus = FocusNode();
  bool followBottom = true;

  /// The user's finger is on the list (or it is still flinging from it);
  /// auto-follow must not fight them.
  bool dragging = false;
  int lastCount = 0;

  /// Footers of finished turns, kept per transcript version: a streaming frame must not rescan and copy every turn's
  /// final answer (PERF-05).
  final _footerCache = TurnFooterCache();
  final attachments = <Attachment>[];
  List<SlashCommand>? slash;

  /// Projects whose `.attachments` folder was already made and kept out of git this run: one round trip each.
  final _attachmentsReady = <String>{};

  /// Uncommitted files after the agent's last turn here (the review banner), and whether it was closed.
  int _changedFiles = 0;
  bool _reviewClosed = false;
  bool _wasBusy = false;

  /// The @ list: files matching what is typed after the @ at the cursor, and the query they answer.
  List<String> mentionFiles = const [];
  String? mentionQuery;

  /// The text when Back closed the suggestions: they stay closed until it changes.
  String? _suggestionsClosedFor;
  Timer? _mentionTimer;
  int _mentionAsk = 0;

  /// The chat whose draft the input holds.
  String? draftChat;

  /// The clipboard holds a picture: the field's menu offers "Paste image". Checked when the field gains focus and when
  /// the app comes back (the user copied it in another app).
  bool _clipboardImage = false;
  late final AppLifecycleListener _lifecycle = AppLifecycleListener(onResume: _checkClipboard);

  AgentController get agent => widget.agent;

  /// "/par" while typing a command name; null otherwise. A plain conversation has no commands (they are the skills and
  /// templates of the coding agent).
  String? get _slashQuery {
    if (agent.isChat) return null;
    final t = input.text;
    if (t == _suggestionsClosedFor) return null;
    if (!t.startsWith('/') || t.contains(' ') || t.contains('\n')) return null;
    return t.substring(1);
  }

  @override
  void initState() {
    super.initState();
    _lifecycle;
    focus.addListener(() {
      if (focus.hasFocus) _checkClipboard();
    });
    agent.addListener(_onAgentChanged);
    agent.addVisionConfirmer(_confirmVisionReading);
    _finished = agent.viewFinished.stream.listen(_onViewFinished);
    draftChat = _chatKey;
    final prompt = widget.initialPrompt ?? Drafts.instance.get(draftChat);
    if (prompt.isNotEmpty) {
      input.text = prompt;
      input.selection = TextSelection.collapsed(offset: prompt.length);
      WidgetsBinding.instance.addPostFrameCallback((_) => focus.requestFocus());
    }
    scroll.addListener(() {
      if (!scroll.hasClients || dragging) return;
      if (_atBottom != followBottom) setState(() => followBottom = _atBottom);
    });
    // A prompt the screen was opened with (a share, a selection) is a draft from the start: it was set before this
    // listener, and a chat that waits read-only for the agent must still have it when it opens for real.
    if (widget.initialPrompt != null && widget.initialPrompt!.isNotEmpty) Drafts.instance.set(draftChat, input.text);
    input.addListener(() {
      Drafts.instance.set(draftChat, input.text);
      if (_slashQuery != null && slash == null) _loadSlash();
      _findMention();
      setState(() {});
    });
    if (widget.initialAttachments.isNotEmpty) {
      attachments.addAll(widget.initialAttachments);
      _saveFiles();
    } else {
      attachments.addAll(_draftFiles());
    }
    if (widget.listenOnOpen) WidgetsBinding.instance.addPostFrameCallback((_) => _voice());
    // History may have loaded before this screen existed.
    lastCount = agent.entries.length;
    _jumpToBottom();
  }

  @override
  void dispose() {
    agent.removeListener(_onAgentChanged);
    agent.removeVisionConfirmer(_confirmVisionReading);
    _finished?.cancel();
    _mentionTimer?.cancel();
    _lifecycle.dispose();
    Drafts.instance.flush();
    scroll.dispose();
    input.dispose();
    focus.dispose();
    super.dispose();
  }

  bool get _atBottom => scroll.position.pixels >= scroll.position.maxScrollExtent - 80;

  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0) return false;
    if (n is ScrollStartNotification && n.dragDetails != null) {
      dragging = true;
      if (followBottom) setState(() => followBottom = false);
    } else if (n is ScrollEndNotification && dragging) {
      dragging = false;
      // Landing back at the bottom re-arms following.
      if (scroll.hasClients && _atBottom != followBottom) setState(() => followBottom = _atBottom);
    }
    return false;
  }

  /// The chat on screen, for its draft: the one shown read-only while another works, else the open one.
  String? get _chatKey => agent.viewing?.key ?? agent.sessionId;

  StreamSubscription<String>? _finished;

  /// The chat at work ended while another was on screen: said once, quietly, and that chat's composer opens.
  void _onViewFinished(String chat) {
    if (!mounted) return;
    HapticFeedback.lightImpact();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(tr('The agent is done in {chat}').replaceAll('{chat}', chat)), duration: const Duration(seconds: 3)),
    );
  }

  void _onAgentChanged() {
    // Another chat on screen (opened, new, the open one deleted, or one shown read-only): bring its draft along.
    if (_chatKey != draftChat) {
      draftChat = _chatKey;
      final draft = Drafts.instance.get(draftChat);
      input.value = TextEditingValue(
        text: draft,
        selection: TextSelection.collapsed(offset: draft.length),
      );
      setState(() {
        attachments
          ..clear()
          ..addAll(_draftFiles());
      });
    }
    // A turn just ended: did it leave changes to commit?
    if (_wasBusy && !agent.busy) {
      _reviewClosed = false;
      unawaited(_checkChanges());
    }
    _wasBusy = agent.busy;
    final grew = agent.entries.length != lastCount;
    lastCount = agent.entries.length;
    if (followBottom || grew && agent.entries.lastOrNull is UserEntry) _jumpToBottom();
  }

  /// Takes a waiting message back: it no longer goes, and its text returns to an empty composer so it isn't lost.
  void _dropOffline(String id) {
    final p = agent.dropOffline(id);
    if (p != null && input.text.trim().isEmpty) _prefill(p.text);
  }

  /// How many files the project has to commit; none when it isn't a repository or the host can't say. A plain
  /// conversation has no project to review.
  Future<void> _checkChanges() async {
    var n = 0;
    if (!agent.isChat) {
      try {
        final st = await agent.features.gitStatus();
        n = st.isRepo ? st.files.length : 0;
      } catch (_) {}
    }
    if (mounted && n != _changedFiles) setState(() => _changedFiles = n);
  }

  Future<void> _openReview() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ReviewScreen(agent: agent)));
    if (mounted) await _checkChanges();
  }

  /// The open chat's saved attachments, still on disk.
  List<Attachment> _draftFiles() => [
    for (final f in Drafts.instance.files(draftChat)) Attachment(f.path, f.name, mime: f.mime),
  ];

  /// Keeps the attachments with the draft (copied into app storage, so they survive the picker's cache).
  void _saveFiles() {
    Drafts.instance.setFiles(draftChat, [for (final a in attachments) (path: a.path, name: a.name, mime: a.mime)]);
  }

  void _jumpToBottom({bool animate = false, int passes = 4}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!scroll.hasClients || dragging) return;
      final target = scroll.position.maxScrollExtent;
      if (animate) {
        if (Motion.reduced(context)) {
          scroll.jumpTo(target);
        } else {
          scroll.animateTo(target, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
        }
        return;
      }
      scroll.jumpTo(target);
      // A lazy list only estimates its extent until the tail is laid out;
      // settle again next frame if landing there revealed more.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (passes > 1 && scroll.hasClients && scroll.position.maxScrollExtent > target + 1) {
          _jumpToBottom(passes: passes - 1);
        }
      });
    });
  }

  /// The "@" being typed at the cursor, if any. A plain conversation has no project files to name.
  ({int start, String query})? get _mention =>
      agent.isChat || !input.selection.isCollapsed ? null : mentionAt(input.text, input.selection.baseOffset);

  /// The error last shown for the @ list or slash commands, so a failing host does not fill the screen with the same
  /// snackbar on every keystroke.
  String? _suggestError;

  /// Says why the @ list or the / list could not be filled, unless there is nothing to look in yet: a chat with no
  /// session (a new chat without a project) has no files to list, and that normal state must not interrupt typing.
  void _showSuggestError(Object error) {
    if (!mounted || agent.sessionId == null) return;
    final message = friendlyError(error);
    final lower = message.toLowerCase();
    if (message.isEmpty || lower.contains('no chat') || lower.contains('no session') || _suggestError == message) return;
    _suggestError = message;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Asks the host for files matching the @ being typed, a moment after the typing stops; an answer for an older query
  /// is dropped. No @ at the cursor (or no project): no list.
  void _findMention() {
    final m = input.text == _suggestionsClosedFor ? null : _mention;
    if (m == null) {
      _mentionTimer?.cancel();
      mentionQuery = null;
      mentionFiles = const [];
      return;
    }
    if (m.query == mentionQuery) return;
    mentionQuery = m.query;
    _mentionTimer?.cancel();
    _mentionTimer = Timer(const Duration(milliseconds: 120), () async {
      final ask = ++_mentionAsk;
      List<String> files;
      try {
        files = await agent.features.findFiles(m.query);
        _suggestError = null;
      } catch (e) {
        files = const [];
        _showSuggestError(e);
      }
      if (mounted && ask == _mentionAsk && mentionQuery == m.query) setState(() => mentionFiles = files);
    });
  }

  void _pickMention(String path) {
    final m = _mention;
    if (m == null) return;
    final r = insertMention(input.text, m.start, input.selection.baseOffset, path);
    input.value = TextEditingValue(text: r.text, selection: TextSelection.collapsed(offset: r.cursor));
    focus.requestFocus();
  }

  Future<void> _loadSlash() async {
    slash = const [];
    try {
      final list = await agent.features.slashCommands();
      _suggestError = null;
      if (mounted) setState(() => slash = list);
    } catch (e) {
      _showSuggestError(e);
    }
  }

  /// A message is on its way to the host: Send shows a spinner and a second tap does nothing, so the same text is
  /// never sent twice.
  bool _sending = false;

  /// "Ask first" (Settings → Vision translator): may a vision model read the picture for this chat's model?
  Future<bool> _confirmVisionReading(VisionAsk ask) async {
    if (!mounted) return false;
    final cost = ask.estimate == null ? '' : tr('about {n}').replaceAll('{n}', '${localNumber(formatCredits(ask.estimate!))} ${tr('credits')}');
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(tr('Read the picture with a vision model?')),
        content: Text(
          [
            tr('This model cannot see pictures. {model} will read it into text for it to answer from.').replaceAll('{model}', ask.modelName),
            if (cost.isNotEmpty) tr('Each reading is a paid request: {cost}.').replaceAll('{cost}', cost),
            tr('Asked once per chat.'),
          ].join(' '),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('Read the picture'))),
        ],
      ),
    );
    return yes ?? false;
  }

  Future<void> _send() async {
    if (_sending) return;
    final text = input.text;
    if (text.trim().isEmpty && attachments.isEmpty) return;
    if (!agent.hasModel) {
      await _connectProvider();
      return;
    }
    setState(() => _sending = true);
    try {
      await _sendNow(text);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _sendNow(String text) async {
    // In the panel with the screen companion on, a message is the next step: the screen goes with it (Fitur 5).
    if (widget.panel && ScreenCompanion.instance.active && attachments.isEmpty) {
      try {
        await ScreenCompanion.instance.step(agent, text);
        input.clear();
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(e))));
      }
      return;
    }
    final files = List<Attachment>.of(attachments);
    // Clear only on success: a refused message (budget, host error) never
    // reaches the transcript, so clearing first would lose it.
    final bool ok;
    if (files.isEmpty) {
      ok = await agent.send(text);
    } else {
      // Files go to the server first when the agent is there; that can take a while, and it can fail (the message
      // and its files then stay where they are, to try again).
      if (_attachmentsReady.add(agent.cwd)) {
        // Once per project: the copies must not show as project changes. Best-effort; the send still works.
        try {
          await agent.features.prepareAttachments();
        } catch (_) {
          _attachmentsReady.remove(agent.cwd);
        }
      }
      if (!mounted) return;
      final prompt = await runTransfer(
        context,
        connection: widget.agent.client.connection,
        title: tr('Sending files'),
        show: !agent.fs.isLocal,
        task: (h) => preparePrompt(
          text,
          files,
          agent.cwd,
          agent.fs,
          onProgress: h.onProgress,
          cancel: h.cancel,
          onFile: (l) => h.label = l,
        ),
      );
      if (prompt == null) return;
      if (mounted && prompt.notices.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(prompt.notices.join('\n')), duration: const Duration(seconds: 6)),
        );
      }
      // The controller queues the files before the call (the host may echo the
      // message before it returns) and drops them on refusal or cancel.
      ok = await agent.sendWith(prompt.text, images: prompt.images, attachments: prompt.files);
    }
    if (!mounted || !ok) return;
    input.clear();
    setState(() => attachments.clear());
    _saveFiles();
    followBottom = true;
  }

  /// Cancels a waiting follow-up; "Edit" puts its text back in the composer.
  Future<void> _cancelQueued(QueuedPrompt q) async {
    HapticFeedback.selectionClick();
    final text = await agent.cancelQueued(q.id);
    if (text == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(tr('Message cancelled')),
        action: SnackBarAction(
          label: tr('Edit'),
          onPressed: () {
            if (input.text.trim().isEmpty) {
              input.text = text;
              input.selection = TextSelection.collapsed(offset: text.length);
            } else {
              _insert('\n$text');
            }
            focus.requestFocus();
          },
        ),
      ),
    );
  }

  /// Long-press on send: hand the task to a background agent instead.
  Future<void> _queue() async {
    final text = input.text.trim();
    if (text.isEmpty) return;
    try {
      await agent.features.enqueue(text);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(e))));
      return;
    }
    input.clear();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(tr('Queued as a background task')),
          action: SnackBarAction(
            label: tr('View'),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => TasksScreen(agent: agent))),
          ),
        ),
      );
    }
  }

  /// A long paste lands as a "Pasted content" attachment; tapping it offers to put it in the field instead.
  void _pasted(String text) {
    final Attachment a;
    try {
      a = pastedAttachment(text);
    } catch (_) {
      // No temp storage: keep the paste as text rather than losing it.
      _insert(text);
      return;
    }
    setState(() => attachments.add(a));
    _saveFiles();
  }

  Future<void> _checkClipboard() async {
    final has = await agent.client.clipboardHasImage();
    if (mounted && has != _clipboardImage) setState(() => _clipboardImage = has);
  }

  /// "Paste image" from the field's menu: the clipboard's picture becomes an attachment.
  Future<void> _pasteImage() async {
    final image = await agent.client.clipboardImage();
    if (!mounted) return;
    if (image == null) {
      setState(() => _clipboardImage = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('The clipboard has no picture to paste'))));
      return;
    }
    setState(() => attachments.add(Attachment(image['path']!, image['name']!, mime: image['mime'])));
    _saveFiles();
  }

  /// A picture the keyboard pasted (Gboard's clipboard, a screenshot, a sticker): attached, never typed as text.
  void _insertedContent(KeyboardInsertedContent content) {
    final bytes = content.data;
    if (bytes == null || bytes.isEmpty || !content.mimeType.startsWith('image/')) return;
    final Attachment a;
    try {
      a = pastedImageAttachment(bytes, content.mimeType);
    } catch (_) {
      return;
    }
    setState(() => attachments.add(a));
    _saveFiles();
  }

  Future<void> _openPasted(Attachment a) async {
    final String text;
    try {
      text = File(a.path).readAsStringSync();
    } catch (_) {
      return;
    }
    final asText = await showPastedSheet(context, text);
    if (asText != true || !mounted || !attachments.remove(a)) return;
    setState(() {});
    _saveFiles();
    _insert(text);
  }

  /// Puts [text] at the cursor (replacing a selection), as a paste would.
  void _insert(String text) {
    final v = input.value;
    final sel = v.selection.isValid ? v.selection : TextSelection.collapsed(offset: v.text.length);
    input.value = TextEditingValue(
      text: v.text.replaceRange(sel.start, sel.end, text),
      selection: TextSelection.collapsed(offset: sel.start + text.length),
    );
  }

  Future<void> _attach() async {
    final picked = await pickAttachments(context, client: agent.client, onScan: _scan);
    if (!mounted) return;
    if (picked.isNotEmpty) {
      setState(() => attachments.addAll(picked));
      _saveFiles();
    }
  }

  /// A photographed document or receipt, read into text by a vision model through the router (agent/src/host.ts
  /// scan_document); the text goes into the composer as context. The photo is deleted once read.
  Future<void> _scan(String path) async {
    final file = File(path);
    // Only a photo that was actually read is deleted: a cancelled consent, a failed reading, or a dialog dismissed
    // leaves the camera's file for another try.
    var read = false;
    try {
      final result = await runWithProgress(context, tr('Reading the document…'), () async {
        try {
          return (await agent.scanDocument(file), null);
        } on ScanNeedsConsent catch (e) {
          return (null, e.ask);
        }
      }).then((r) async {
        if (r == null) return null;
        final (answer, ask) = r;
        if (ask == null || !mounted) return answer;
        // "Ask first": the paid reading waits for a yes, outside the progress dialog.
        if (!await _confirmVisionReading(ask) || !mounted) return null;
        return runWithProgress(context, tr('Reading the document…'), () => agent.scanDocument(file, consent: true));
      });
      if (result == null) return;
      read = true;
      if (!mounted) return;
      final before = input.text.trim();
      final block = '${tr('Text of the scanned document:')}\n---\n${result.text.trim()}\n---\n\n';
      _prefill(before.isEmpty ? block : '$before\n\n$block');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            [
              tr('Picture read by {model}').replaceAll('{model}', result.name),
              if (result.credits != null) '~${localNumber(formatCredits(result.credits!))} ${tr('credits')}',
            ].join(' · '),
          ),
        ),
      );
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(e))));
    } finally {
      if (read) {
        try {
          if (file.existsSync()) file.deleteSync();
        } catch (_) {}
      }
    }
  }

  Future<void> _voice() async {
    try {
      final heard = await agent.client.listen();
      if (!mounted) return;
      if (heard == null || heard.trim().isEmpty) return;
      final current = input.text.trim();
      input.text = current.isEmpty ? heard : '$current $heard';
      input.selection = TextSelection.collapsed(offset: input.text.length);
      focus.requestFocus();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${tr('Voice input')}: ${friendlyError(e)}')));
    }
  }

  void _prefill(String text, {List<SentAttachment>? files}) {
    input.text = text;
    input.selection = TextSelection.collapsed(offset: text.length);
    // An edited or forked message keeps the pictures/files it was sent with: the copies are still on disk. An empty
    // list still replaces whatever the composer held before, so attachments from another message cannot be sent along.
    if (files != null) {
      attachments
        ..clear()
        ..addAll([for (final f in files) Attachment(f.path, f.name, mime: f.mime)]);
      _saveFiles();
    }
    focus.requestFocus();
  }

  /// The attachment paths the composer can read: the copies are on this phone for a phone agent, but on the server for
  /// a server agent. Download those once to the phone cache so sending them again uploads them like any attachment.
  /// Returns the attachments kept, and how many could not be fetched (gone on the server, or offline).
  Future<({List<SentAttachment> files, int lost})> _localAttachments(List<SentAttachment> files) async {
    if (files.isEmpty || agent.fs.isLocal) return (files: files, lost: 0);
    final out = <SentAttachment>[];
    var lost = 0;
    for (final f in files) {
      try {
        final local = await agent.fs.toPhoneFile(f.path);
        out.add((path: local, name: f.name, mime: f.mime, size: f.size));
      } catch (_) {
        // Gone on the server: leave it out rather than put a path the phone cannot read in the composer.
        lost++;
      }
    }
    return (files: out, lost: lost);
  }

  /// Long-press on one of your messages: edit & resend, fork, copy.
  Future<void> _userMenu(BuildContext bubbleContext, UserEntry entry, int userIndex) async {
    final action = await showMessageMenu(
      bubbleContext,
      bubble: UserBubble(entry.text),
      actions: [
        MessageAction('copy', tr('Copy'), LucideIcons.copy),
        MessageAction('select', tr('Select text'), LucideIcons.textCursorInput),
        MessageAction('edit', tr('Edit & resend'), LucideIcons.pencil),
        MessageAction('fork', tr('Fork from here'), LucideIcons.gitFork),
      ],
    );
    if (action == null || !mounted) return;
    if (action == 'copy') {
      await Clipboard.setData(ClipboardData(text: entry.text));
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Copied'))));
      return;
    }
    if (action == 'select') {
      await showSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (context) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: SingleChildScrollView(child: SelectableText(entry.text, style: Theme.of(context).textTheme.bodyLarge)),
        ),
      );
      return;
    }
    if (agent.busy) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Wait for the agent to finish first'))));
      return;
    }
    if (_rewinding != null) return;
    var how = action;
    if (action == 'edit') {
      // Going back takes the rest of the chat out, and the files stay as they are: asked first, with Fork on offer.
      final choice = await confirmRewind(context, messages: messagesAfter(agent.entries, entry));
      if (choice == null || !mounted) return;
      how = choice == RewindChoice.fork ? 'fork' : 'edit';
      if (agent.busy) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Wait for the agent to finish first'))));
        return;
      }
    }
    setState(() => _rewinding = (entry: entry, label: tr(how == 'edit' ? 'Rewinding…' : 'Forking…')));
    try {
      // The message names its own session entry; an ordinal over the transcript only stands in for an older host.
      var entryId = entry.entryId ?? '';
      if (entryId.isEmpty) {
        final points = await agent.features.forkPoints();
        if (userIndex >= points.length) throw tr('This message cannot be edited');
        entryId = points[userIndex].entryId;
      }
      final text = how == 'edit' ? await agent.editMessage(entryId) : await agent.forkAt(entryId);
      final shown = text.isEmpty ? entry.text : text;
      final local = await _localAttachments(entry.attachments);
      if (!mounted) return;
      _prefill(stripAttachedNote(shown), files: local.files);
      if (local.lost > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('{n} attachments could not be loaded').replaceAll('{n}', '${local.lost}'))),
        );
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(e))));
    } finally {
      if (mounted) setState(() => _rewinding = null);
    }
  }

  /// The message an edit or fork is working on, from the tap until the chat has reloaded.
  ({UserEntry entry, String label})? _rewinding;

  Future<void> _connectProvider() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => SettingsScreen(agent: agent)));
  }

  /// With a server set up the bar also holds the connection badge, and on a narrow phone (or with large text) the chat's
  /// title was squeezed to a few letters or nothing: the three tools then go into one menu.
  bool _compactBar(BuildContext context) =>
      agent.remote.configured && MediaQuery.sizeOf(context).width / MediaQuery.textScalerOf(context).scale(1) < 430;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListenableBuilder(
      listenable: Listenable.merge([agent, agent.remote]),
      // Back closes the "/" or "@" suggestions over the input first (the text stays), then leaves the chat.
      builder: (context, _) => agent.viewing != null ? _readOnly(context, agent.viewing!) : BackLayer(
        open: _suggesting,
        onClose: _closeSuggestions,
        child: Scaffold(
        appBar: widget.panel ? null : AppBar(
          leading: Navigator.of(context).canPop()
              ? IconButton(
                  tooltip: tr('Back'),
                  icon: const Icon(LucideIcons.chevronLeft, size: 24),
                  onPressed: () => Navigator.of(context).pop(),
                )
              : null,
          title: _Title(agent: agent),
          actions: [
            // Phone or server, and whether the server can be reached; only once a server is set up.
            ConnectionChip(agent: agent),
            // A plain conversation has no terminal, deploy or project to show.
            if (agent.isChat)
              const SizedBox.shrink()
            else if (_compactBar(context))
              ValueListenableBuilder<bool>(
                valueListenable: deployPreparing,
                builder: (context, preparing, _) => PopupMenuButton<String>(
                  tooltip: tr('More'),
                  icon: const Icon(LucideIcons.ellipsisVertical, size: 20),
                  onSelected: (v) => switch (v) {
                    'terminal' => Navigator.of(context).push(MaterialPageRoute(builder: (_) => TerminalScreen(agent: agent))),
                    'deploy' => showDeploySheet(context, agent),
                    _ => showProjectTools(context, agent, onPrompt: _prefill),
                  },
                  itemBuilder: (context) => [
                    PopupMenuItem(value: 'terminal', child: _MenuLine(LucideIcons.squareTerminal, tr('Terminal'))),
                    PopupMenuItem(
                      value: 'deploy',
                      enabled: !agent.busy && !preparing,
                      child: _MenuLine(LucideIcons.rocket, tr('Deploy')),
                    ),
                    PopupMenuItem(value: 'tools', child: _MenuLine(LucideIcons.layoutGrid, tr('Project tools'))),
                  ],
                ),
              )
            else ...[
            IconButton(
              tooltip: tr('Terminal'),
              icon: const Icon(LucideIcons.squareTerminal, size: 20),
              onPressed: () =>
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => TerminalScreen(agent: agent))),
            ),
            ValueListenableBuilder<bool>(
              valueListenable: deployPreparing,
              builder: (context, preparing, _) => IconButton(
                tooltip: tr('Deploy'),
                icon: preparing ? const BusySpinner(size: 18) : const Icon(LucideIcons.rocket, size: 20),
                onPressed: agent.busy || preparing ? null : () => showDeploySheet(context, agent),
              ),
            ),
            IconButton(
              tooltip: tr('Project tools'),
              icon: const Icon(LucideIcons.layoutGrid, size: 20),
              onPressed: () => showProjectTools(context, agent, onPrompt: _prefill),
            ),
            ],
            const SizedBox(width: 4),
          ],
        ),
        // A readable column on a wide screen; the bar above stays full width.
        body: ContentWidth(
          max: 760,
          child: Column(
          children: [
            ConnectionBanner(agent: agent),
            ServerUpdateBanner(agent: agent),
            Expanded(
              child: Stack(
                children: [
                  // A first message still waiting for the server is the chat's start: show it, not the welcome.
                  // The panel is small: one quiet line instead of the welcome and its quick starts.
                  // With a selection, the actions above are the way in; without one, the field below says it all.
                  agent.entries.isEmpty && agent.offlineForCurrent.isEmpty && widget.panel
                      ? (PanelState.instance.selection?.trim().isNotEmpty == true
                            ? Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: Text(
                                    tr('Ask anything, or pick an action above.'),
                                    textAlign: TextAlign.center,
                                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: context.palette.muted),
                                  ),
                                ),
                              )
                            : const SizedBox.expand())
                      : agent.entries.isEmpty && agent.offlineForCurrent.isEmpty
                      ? _EmptyState(
                          agent: agent,
                          onConnect: _connectProvider,
                          onPrompt: (prompt) {
                            input.text = prompt;
                            input.selection = TextSelection.collapsed(offset: prompt.length);
                            focus.requestFocus();
                          },
                          onClone: () =>
                              Navigator.of(context).push(MaterialPageRoute(builder: (_) => ReposScreen(agent: agent))),
                        )
                      : NotificationListener<TranscriptGrew>(
                          onNotification: (_) {
                            if (followBottom) _jumpToBottom();
                            return true;
                          },
                          // Content can also shrink or reflow on its own (a live
                          // code panel folding away when a tool call lands);
                          // stay pinned to the bottom through that too.
                          child: NotificationListener<ScrollMetricsNotification>(
                            onNotification: (n) {
                              if (followBottom && !dragging && n.metrics.pixels != n.metrics.maxScrollExtent) {
                                _jumpToBottom();
                              }
                              return false;
                            },
                            child: NotificationListener<ScrollNotification>(
                              onNotification: _onScroll,
                              child: _transcript(),
                            ),
                          ),
                        ),
                  if (!followBottom)
                    Positioned(
                      right: 16,
                      bottom: 12,
                      child: _RoundButton(
                        icon: LucideIcons.arrowDown,
                        label: tr('Scroll to bottom'),
                        onTap: () => _jumpToBottom(animate: true),
                      ),
                    ),
                ],
              ),
            ),
            if (!agent.isChat && !widget.panel) DevServerBanner(agent: agent),
            // The panel decides nothing privileged: approvals and coding chats go to the app (one tap).
            if (widget.panel)
              PanelHandoff(agent: agent)
            else
              ApprovalCards(features: agent.features, agent: agent),
            // A plain conversation has nothing to bypass, review or plan: no bars for them.
            if (!agent.isChat) BypassBar(agent: agent),
            if (!agent.isChat && _changedFiles > 0 && !_reviewClosed && !agent.busy)
              ReviewBanner(
                files: _changedFiles,
                onReview: _openReview,
                onClose: () => setState(() => _reviewClosed = true),
              ),
            if (!agent.isChat) PlanBar(agent: agent),
            // The agent's todo list for the task at hand (todo_write).
            if (!agent.isChat && agent.todo != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                child: TodoProgressBar(agent: agent),
              ),
            if (_slashQuery != null && slash != null)
              SlashMenu(commands: slash!, query: _slashQuery!, onPick: (c) => _prefill('/${c.name} '))
            else if (mentionQuery != null && _mention != null && mentionFiles.isNotEmpty && input.text != _suggestionsClosedFor)
              MentionMenu(files: mentionFiles, onPick: _pickMention),
            if (agent.billingNotice != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: Text(
                  agent.billingNotice!,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.muted),
                ),
              ),
            CrossChatBanner(agent: agent),
            _Composer(
              controller: input,
              focus: focus,
              agent: agent,
              onSend: _send,
              sending: _sending,
              onQueue: _queue,
              onAttach: _attach,
              onPaste: _pasted,
              canPasteImage: _clipboardImage,
              onPasteImage: _pasteImage,
              onInsertedContent: _insertedContent,
              onVoice: _voice,
              attachments: attachments,
              onOpenAttachment: (a) => a.isPasted ? _openPasted(a) : null,
              onRemoveAttachment: (a) {
                setState(() => attachments.remove(a));
                _saveFiles();
              },
              onPickModel: () => showModelSheet(context, agent),
            ),
          ],
        ),
        ),
      ),
      ),
    );
  }

  /// Another chat on screen while the open one works (Fitur 8): its messages, still; the pill back to the chat at work;
  /// a composer that keeps the draft and sends nothing. Back returns to the chat at work.
  Widget _readOnly(BuildContext context, ChatView view) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) agent.leaveView();
      },
      child: Scaffold(
        appBar: widget.panel ? null : AppBar(
          leading: IconButton(
            tooltip: tr('Back'),
            icon: const Icon(LucideIcons.chevronLeft, size: 24),
            onPressed: agent.leaveView,
          ),
          // A chat's own title is shown as written; only the stand-in for an untitled chat is in the app's language.
          title: Text(view.untitled ? tr('New chat') : view.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [ConnectionChip(agent: agent), const SizedBox(width: 4)],
        ),
        body: ContentWidth(
          max: 760,
          child: Column(
            children: [
              ConnectionBanner(agent: agent),
              if (agent.busy) WorkingPill(agent: agent),
              Expanded(child: ReadOnlyTranscript(agent: agent, view: view)),
              LockedComposer(agent: agent, draft: input.text),
            ],
          ),
        ),
      ),
    );
  }

  /// The "/" commands or "@" files are showing over the input.
  bool get _suggesting =>
      (_slashQuery != null && slash != null && slash!.any((c) => c.name.toLowerCase().contains(_slashQuery!.toLowerCase()))) ||
      (mentionQuery != null && _mention != null && mentionFiles.isNotEmpty && input.text != _suggestionsClosedFor);

  /// Back on the suggestions: they go, the text stays as typed. They come back with the next keystroke.
  void _closeSuggestions() {
    setState(() {
      _suggestionsClosedFor = input.text;
      mentionQuery = null;
      mentionFiles = const [];
      _mentionTimer?.cancel();
    });
  }

  /// The line under the transcript while the agent works, or null when something on screen
  /// already shows it: the first-token dots, text typing in, thinking streaming, an approval card.
  String? _activity() {
    if (!agent.busy || agent.features.approvals.isNotEmpty) return null;
    final last = agent.entries.lastOrNull;
    if (last is AssistantEntry) {
      final blocks = last.orderedBlocks;
      if (last.streaming && (blocks.isEmpty || blocks.last.kind != BlockKind.toolCall)) return null;
      for (final b in blocks.reversed) {
        if (b.kind != BlockKind.toolCall) continue;
        final run = agent.tools[b.toolCallId];
        // Arguments still streaming: the tool row says "preparing…" itself.
        if (run == null && last.streaming) return null;
        // A running subagent shows its own progress on its card.
        if (run?.status == ToolStatus.running && b.toolName == 'subagent') return null;
        if (run?.status == ToolStatus.running) {
          return tr('Running {tool}…').replaceAll('{tool}', b.toolName ?? 'tool');
        }
        break;
      }
    }
    // The app runs the project's check before the agent may close (agent/src/verify.ts).
    if (agent.verifying != null) return tr('Checking: {command}').replaceAll('{command}', agent.verifying!);
    // Between steps: a tool finished, the model hasn't answered yet.
    return tr('Thinking…');
  }

  /// Whether the turn that entry [i] closes ran on the model the smart router picked for it: the turn is the user's
  /// n-th message (n = the user messages up to [i], from 0), and the footer's model must be the one picked.
  static bool _routedTurn(List<ChatEntry> entries, int i, Map<int, String> routed, String? model) {
    var users = 0;
    for (var k = 0; k <= i; k++) {
      if (entries[k] is UserEntry) users++;
    }
    return users > 0 && model != null && routed[users - 1] == model;
  }

  /// The user message that started the turn entry [i] belongs to.
  static UserEntry? _turnUser(List<ChatEntry> entries, int i) {
    for (var k = i; k >= 0; k--) {
      if (entries[k] is UserEntry) return entries[k] as UserEntry;
    }
    return null;
  }

  Widget _transcript() {
    final entries = agent.entries;
    final placed = placeSubagents(agent);
    final footers = _footerCache.of(entries, busy: agent.busy, version: agent.transcriptVersion);
    // Turns whose model the smart router picked, by the user turn they answer, with the model it picked.
    final routed = {
      for (final d in agent.routingLog)
        if (d.kind == 'route' && d.model != null) d.turn: d.model!,
    };
    final subs = placed.trailing;
    final retry = agent.endsInError;
    final activity = _activity();
    // While the agent works: what it does, and how long the turn has taken (item under the transcript).
    final status = agent.busy && (activity != null || agent.turnStartedAt != null);
    final queued = agent.queuedPrompts;
    final offline = agent.offlineForCurrent;
    return ListView.builder(
      controller: scroll,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      itemCount: entries.length + subs.length + (status ? 1 : 0) + queued.length + offline.length + (retry ? 1 : 0),
      itemBuilder: (context, i) {
        if (i < entries.length) {
          final e = entries[i];
          final child = switch (e) {
            UserEntry() => UserMessageView(
              e,
              onLongPress: _rewinding != null
                  ? null
                  : (bubble) => _userMenu(bubble, e, entries.take(i).whereType<UserEntry>().length),
              fs: agent.fs,
              working: identical(_rewinding?.entry, e) ? _rewinding!.label : null,
            ),
            AssistantEntry() => AssistantMessageView(
              e,
              tools: agent.tools,
              cwd: agent.cwd,
              agent: agent,
              live: agent,
              modelLabel: agent.modelLabel,
              subagentCard: placed.cardFor,
              subagentCost: (id) => switch (agent.subagentStore.all.where((s) => s.toolCallId == id).firstOrNull) {
                final s? => (credits: s.credits),
                null => null,
              },
              footer: footers[i],
              autoRouted: footers[i] != null && routed.isNotEmpty && _routedTurn(entries, i, routed, footers[i]!.model),
              visionReads: footers[i] == null ? const [] : _turnUser(entries, i)?.visionReads ?? const [],
              companionStep: isCompanionStep(_turnUser(entries, i)),
              verified: footers[i] == null ? null : lastVerifyOfTurn(entries, i),
            ),
            NoticeEntry() => NoticeView(
              e,
              onRaiseBudget: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => UsageScreen(agent: agent))),
            ),
            JobEntry() => JobNoticeView(e),
            VerifyEntry() => VerifyEvidenceView(e, agent: agent),
            CompactionEntry() => CompactionView(
              e,
              onShowEarlier: () =>
                  Navigator.of(context)
                      .push(MaterialPageRoute<void>(builder: (_) => SummarizedTurnsScreen(agent: agent))),
            ),
          };
          final gap = i == 0 ? 0.0 : (e is UserEntry ? 28.0 : 14.0);
          return Padding(
            padding: EdgeInsets.only(top: gap),
            child: child,
          );
        }
        final si = i - entries.length;
        if (si < subs.length) {
          return Padding(
            padding: const EdgeInsets.only(top: 14),
            child: SubagentCard(key: ValueKey(subs[si].id), state: subs[si], agent: agent),
          );
        }
        if (status && si == subs.length) {
          final tokens = turnTokensSoFar(entries);
          return Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (activity != null) ...[AgentActivity(label: activity), const SizedBox(height: 8)],
                // The turn's live clock, with the tokens it has used so far.
                LiveClock(
                  label: tr('Working'),
                  startedAt: agent.turnStartedAt,
                  detail: tokens > 0 ? tr('{n} tokens').replaceAll('{n}', localNumber(formatTokens(tokens))) : null,
                ),
              ],
            ),
          );
        }
        // Follow-ups waiting for the current turn to end, oldest first.
        final qi = si - subs.length - (status ? 1 : 0);
        if (qi < queued.length) {
          return Padding(
            padding: EdgeInsets.only(top: qi == 0 ? 28 : 10),
            child: QueuedMessageView(
              key: ValueKey('queued-${queued[qi].id}'),
              prompt: queued[qi],
              onCancel: () => _cancelQueued(queued[qi]),
            ),
          );
        }
        // Typed while the server was out of reach: they go once it is back.
        final oi = qi - queued.length;
        if (oi < offline.length) {
          final o = offline[oi];
          return Padding(
            padding: EdgeInsets.only(top: oi == 0 && queued.isEmpty ? 28 : 10),
            child: QueuedMessageView(
              key: ValueKey('offline-${o.id}'),
              prompt: QueuedPrompt({'id': o.id, 'text': o.text, 'images': o.images.length}),
              status: tr('Waiting for the connection'),
              statusIcon: LucideIcons.wifiOff,
              error: o.error == null ? null : tr(o.error!),
              onRetry: o.error == null ? null : () => agent.retryOffline(o.id),
              onCancel: () => _dropOffline(o.id),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.only(top: 10),
          child: _RetryBar(onRetry: agent.retry, onPickModel: () => showModelSheet(context, agent)),
        );
      },
    );
  }
}

/// Shown under a failed turn: try again, or switch model first.
class _RetryBar extends StatelessWidget {
  const _RetryBar({required this.onRetry, required this.onPickModel});
  final VoidCallback onRetry;
  final VoidCallback onPickModel;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        FilledButton.tonalIcon(
          onPressed: onRetry,
          icon: const Icon(LucideIcons.rotateCcw, size: 16),
          label: Text(tr('Try again')),
        ),
        OutlinedButton.icon(
          onPressed: onPickModel,
          icon: const Icon(LucideIcons.sparkles, size: 16),
          label: Text(tr('Switch model')),
        ),
      ],
    );
  }
}

class _Title extends StatelessWidget {
  const _Title({required this.agent});
  final AgentController agent;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final name = agent.sessionName?.trim();
    final firstUser = agent.entries.whereType<UserEntry>().firstOrNull?.text.split('\n').first;
    final title = (name != null && name.isNotEmpty) ? name : (firstUser ?? tr('New chat'));
    // Sessions inside a project folder show which one.
    final project = sessionFolder(agent.cwd, agent.info['workspace'] as String? ?? '');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        if (project != null || agent.model != null || agent.isChat)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (agent.isChat) ...[
                Icon(LucideIcons.messageCircle, size: 12, color: p.accent),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    agent.model == null ? tr('Chat') : '${tr('Chat')} · ${agent.model!.name}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: p.muted, fontWeight: FontWeight.w500),
                  ),
                ),
              ] else if (project != null) ...[
                Icon(LucideIcons.folderGit2, size: 12, color: p.accent),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    project,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontFamily: mono, fontSize: 11.5, color: p.muted),
                  ),
                ),
              ] else
                Flexible(
                  child: Text(
                    agent.model!.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: p.faint, fontWeight: FontWeight.w500),
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.agent, required this.onConnect, required this.onPrompt, required this.onClone});
  final AgentController agent;
  final VoidCallback onConnect;
  final void Function(String prompt) onPrompt;
  final VoidCallback onClone;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final text = Theme.of(context).textTheme;
    final ready = agent.hasModel;
    final suggestions = agent.isChat
        ? [
            (
              LucideIcons.newspaper,
              const Color(0xFFFF7A1A),
              'Today\'s news',
              'What happened today',
              'What are the most important news today? Give me a short summary with sources.',
            ),
            (
              LucideIcons.lightbulb,
              const Color(0xFF3B82F6),
              'Explain something',
              'In plain words',
              'Explain this in simple words, with an example: ',
            ),
            (
              LucideIcons.penLine,
              const Color(0xFF14B8A6),
              'Help me write',
              'A message, email or post',
              'Help me write this message: ',
            ),
            (
              LucideIcons.languages,
              const Color(0xFF8E4EC6),
              'Translate',
              'Between any two languages',
              'Translate this to English: ',
            ),
          ]
        : [
      // Same names, blurbs and colours as the quick starts on Home.
      (
        LucideIcons.layoutTemplate,
        const Color(0xFFFF7A1A),
        'Build a web app',
        'A site or app, ready to deploy',
        'Build me a polished, mobile-first web app: ',
      ),
      // p.text, not Home's slate: this soft tile tints the icon with its own colour.
      (SimpleIcons.github, p.text, 'Clone a GitHub repo', 'Pick up an existing project', null),
      (
        SimpleIcons.python,
        const Color(0xFF3B82F6),
        'Python in Linux',
        'Scripts in a real Linux container',
        'Set up a Python environment in the Linux container with requests and rich, then write a hello script.',
      ),
      (
        LucideIcons.folderSearch,
        const Color(0xFF14B8A6),
        'Explore workspace',
        'Summarize what is on this device',
        'Look around the workspace and give me a short tour of what is there.',
      ),
    ];
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 16),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight - 40),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // In a pastel tile like the Home cards; on the bare page its white panels look like a pasted box.
              const SizedBox(
                width: 236,
                height: 196,
                child: MeshArt(
                  seed: 'hello',
                  radius: Radii.xl,
                  child: Padding(padding: EdgeInsets.all(12), child: Illustration('ai', height: 172)),
                ),
              ),
              const SizedBox(height: 24),
              Text(
                tr(ready ? (agent.isChat ? 'How can I help?' : 'What should we build?') : 'Connect a model to begin'),
                style: text.displaySmall?.copyWith(fontSize: 26),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 10),
              Text(
                ready
                    ? tr(
                        agent.isChat
                            ? 'Ask a question, look something up, or get help with writing. For building apps, start a Coding chat.'
                            : 'The agent codes, runs commands, installs packages and deploys, right here on your phone.',
                      )
                    : tr('The agent runs on your phone. Sign in to a provider or add an API key to choose its model.'),
                style: text.bodyMedium?.copyWith(color: p.muted),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 28),
              if (!ready)
                SizedBox(
                  width: 260,
                  child: PrimaryButton(label: tr('Connect a model'), icon: LucideIcons.sparkles, onPressed: onConnect),
                )
              else
                // Two cards a row, each row as tall as its taller card. A grid with a fixed aspect ratio cut the blurb off
                // (and drew overflow stripes) on a 360 dp phone at the default text size.
                for (var i = 0; i < suggestions.length; i += 2) ...[
                  if (i > 0) const SizedBox(height: 10),
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final (j, (icon, color, title, blurb, prompt)) in suggestions.skip(i).take(2).indexed) ...[
                          if (j > 0) const SizedBox(width: 10),
                          Expanded(
                            child: SurfaceCard(
                              padding: const EdgeInsets.all(14),
                              onTap: prompt == null ? onClone : () => onPrompt(tr(prompt)),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconTile(icon: icon, color: color, size: 32),
                                  // Text from the top, so titles line up across a row whatever the blurb length.
                                  const SizedBox(height: 14),
                                  Text(tr(title), style: text.titleSmall),
                                  const SizedBox(height: 2),
                                  Text(tr(blurb), maxLines: 3, overflow: TextOverflow.ellipsis, style: text.bodySmall),
                                ],
                              ),
                            ),
                          ),
                        ],
                        // An odd one out keeps half the width.
                        if (suggestions.length - i == 1) ...[const SizedBox(width: 10), const Expanded(child: SizedBox())],
                      ],
                    ),
                  ),
                ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Runs what a control does and says so when it fails (the link is down, the host refused). A failure nobody caught
/// used to end as an unhandled async error and a tap that looked like it did nothing.
Future<void> tellFailure(BuildContext context, Future<void> Function() call, {String? done}) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await call();
    if (done != null) messenger.showSnackBar(SnackBar(content: Text(done)));
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(friendlyError(e))));
  }
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.focus,
    required this.agent,
    required this.onSend,
    this.sending = false,
    required this.onQueue,
    required this.onAttach,
    required this.onPaste,
    this.canPasteImage = false,
    this.onPasteImage,
    this.onInsertedContent,
    required this.onVoice,
    required this.attachments,
    required this.onOpenAttachment,
    required this.onRemoveAttachment,
    required this.onPickModel,
  });

  final TextEditingController controller;
  final FocusNode focus;
  final AgentController agent;
  final VoidCallback onSend;

  /// Stop. With a server agent and the link down it cannot reach the host: it says so instead of looking like it worked.
  Future<void> _stop(BuildContext context) {
    if (!agent.client.connection.value.connected) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr("Offline: can't stop it from here. It stops by itself when it finishes; reconnect to stop it now."))),
      );
      return Future.value();
    }
    return tellFailure(context, agent.abort, done: tr('Stopping…'));
  }

  /// The last message is still on its way: Send spins and is off.
  final bool sending;
  final VoidCallback onQueue;
  final VoidCallback onAttach;

  /// Called instead of inserting a long paste (see LongPasteFormatter).
  final void Function(String text) onPaste;

  /// The clipboard holds a picture: the field's menu offers [onPasteImage].
  final bool canPasteImage;
  final VoidCallback? onPasteImage;

  /// A picture the keyboard pasted.
  final void Function(KeyboardInsertedContent content)? onInsertedContent;
  final VoidCallback onVoice;
  final List<Attachment> attachments;
  final void Function(Attachment) onOpenAttachment;
  final void Function(Attachment) onRemoveAttachment;
  final VoidCallback onPickModel;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final hasText = controller.text.trim().isNotEmpty || attachments.isNotEmpty;
    final busy = agent.busy;

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
        child: ListenableBuilder(
          listenable: focus,
          builder: (context, child) => AnimatedContainer(
            duration: Motion.of(context, const Duration(milliseconds: 180)),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(Radii.xl),
              border: Border.all(color: focus.hasFocus ? p.accent.withValues(alpha: 0.55) : p.border),
              boxShadow: [
                BoxShadow(
                  color: (focus.hasFocus ? p.accent : Colors.black).withValues(alpha: focus.hasFocus ? 0.18 : 0.12),
                  blurRadius: 24,
                  offset: const Offset(0, 8),
                  spreadRadius: -8,
                ),
              ],
            ),
            child: child,
          ),
          child: Column(
            children: [
              if (attachments.isNotEmpty)
                AttachmentStrip(items: attachments, onOpen: onOpenAttachment, onRemove: onRemoveAttachment),
              TextField(
                controller: controller,
                focusNode: focus,
                inputFormatters: [LongPasteFormatter(onPaste)],
                contentInsertionConfiguration: onInsertedContent == null
                    ? null
                    : ContentInsertionConfiguration(
                        allowedMimeTypes: pasteImageTypes,
                        onContentInserted: onInsertedContent!,
                      ),
                contextMenuBuilder: (context, editable) => AdaptiveTextSelectionToolbar.buttonItems(
                  anchors: editable.contextMenuAnchors,
                  buttonItems: [
                    ...editable.contextMenuButtonItems,
                    if (canPasteImage && onPasteImage != null)
                      ContextMenuButtonItem(
                        label: tr('Paste image'),
                        onPressed: () {
                          editable.hideToolbar();
                          onPasteImage!();
                        },
                      ),
                  ],
                ),
                minLines: 1,
                maxLines: 8,
                textCapitalization: TextCapitalization.sentences,
                style: Theme.of(context).textTheme.bodyLarge,
                decoration: InputDecoration(
                  hintText: busy
                      ? tr('Queue a follow-up…')
                      : tr(agent.isChat ? 'Ask anything…' : 'Ask the agent to build, fix or deploy…'),
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  // 48 dp tall with one line, like the controls under it.
                  contentPadding: const EdgeInsets.fromLTRB(18, 16, 18, 7),
                ),
              ),
              Padding(
                // Less inset than the look suggests: the controls' touch boxes reach past what they draw.
                padding: const EdgeInsets.fromLTRB(3, 0, 5, 3),
                child: Row(
                  children: [
                    // Each control's 48 dp touch box carries its own margin: no gaps between them.
                    _IconChip(icon: LucideIcons.plus, label: tr('Attach'), onTap: onAttach),
                    // The chips share what the buttons on the right leave; the model chip shrinks first,
                    // and the buttons stay flush right however short the model name is.
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: _Chip(
                              leading: agent.model == null ? null : BrandTile(id: agent.model!.provider, model: agent.model!.id, size: 20),
                              label: agent.model?.name ?? tr('Choose model'),
                              auto: agent.smartRouter.auto && agent.model != null,
                              icon: LucideIcons.chevronsUpDown,
                              onTap: onPickModel,
                            ),
                          ),
                          if (agent.thinkingLevels.length > 1) ...[
                            const SizedBox(width: 6),
                            _ThinkingChip(agent: agent),
                          ],
                          if (!agent.isChat)
                            _IconChip(
                              icon: LucideIcons.listChecks,
                              label: tr(agent.planMode ? 'Plan mode on' : 'Plan mode'),
                              active: agent.planMode,
                              onTap: () => tellFailure(context, () => agent.setPlanMode(!agent.planMode)),
                            ),
                        ],
                      ),
                    ),
                    // While the agent works, Stop stays reachable; typed text adds Send (queues a follow-up).
                    if (busy)
                      _RoundButton(icon: LucideIcons.square, label: tr('Stop'), filled: !hasText, onTap: () => _stop(context)),
                    if (hasText || sending)
                      _RoundButton(
                        onLongPress: sending ? null : onQueue,
                        icon: LucideIcons.arrowUp,
                        label: tr(sending ? 'Sending…' : 'Send'),
                        filled: true,
                        busy: sending,
                        onTap: sending ? null : onSend,
                      )
                    else if (!busy)
                      _RoundButton(icon: LucideIcons.mic, label: tr('Voice'), filled: false, onTap: onVoice),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A round icon-only chip for composer actions.
class _IconChip extends StatelessWidget {
  const _IconChip({required this.icon, required this.label, required this.onTap, this.active = false});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        child: TapTarget(
          onTap: onTap,
          child: Material(
            color: active ? p.accent : p.raised,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onTap,
              child: SizedBox.square(dimension: 34, child: Icon(icon, size: 17, color: active ? p.onAccent : p.text)),
            ),
          ),
        ),
      ),
    );
  }
}

class _ThinkingChip extends StatelessWidget {
  const _ThinkingChip({required this.agent});
  final AgentController agent;

  @override
  Widget build(BuildContext context) {
    final on = agent.thinkingLevel != 'off';
    return PopupMenuButton<String>(
      tooltip: tr('Thinking level'),
      initialValue: agent.thinkingLevel,
      onSelected: (level) => tellFailure(context, () => agent.setThinking(level)),
      position: PopupMenuPosition.over,
      elevation: 0,
      itemBuilder: (context) => [
        // "Medium" alone doesn't say what it sets.
        PopupMenuItem(
          enabled: false,
          height: 32,
          child: Text(tr('Thinking level'), style: Theme.of(context).textTheme.labelSmall),
        ),
        for (final level in agent.thinkingLevels)
          PopupMenuItem(value: level, height: 40, child: Text(_levelLabel(level))),
      ],
      child: IgnorePointer(
        child: _Chip(
          leading: Icon(LucideIcons.brain, size: 14, color: on ? context.palette.accent : context.palette.muted),
          label: _levelLabel(agent.thinkingLevel),
          onTap: () {},
        ),
      ),
    );
  }

  static String _levelLabel(String level) => switch (level) {
    'off' => tr('Off'),
    'minimal' => tr('Minimal'),
    'low' => tr('Low'),
    'medium' => tr('Medium'),
    'high' => tr('High'),
    'xhigh' => tr('Max'),
    _ => level,
  };
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.onTap, this.icon, this.leading, this.auto = false});
  final String label;
  final VoidCallback onTap;
  final IconData? icon;
  final Widget? leading;

  /// The smart router picks this chat's model: a small sparkle after the name says so (the name is the real model).
  final bool auto;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    // The button is the 48 dp box, so a screen reader's focus is that size too.
    return Semantics(
      button: true,
      container: true,
      child: TapTarget(
        onTap: onTap,
        child: Material(
          color: p.raised,
          borderRadius: BorderRadius.circular(Radii.pill),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(Radii.pill),
            child: Container(
              height: 34,
              padding: EdgeInsets.fromLTRB(leading == null ? 12 : 6, 0, 10, 0),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (leading != null) ...[leading!, const SizedBox(width: 6)],
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(color: p.text),
                    ),
                  ),
                  if (auto) ...[
                    const SizedBox(width: 4),
                    SmartRouterMark(size: 14, semanticLabel: tr('chosen automatically')),
                  ],
                  if (icon != null) ...[const SizedBox(width: 4), Icon(icon, size: 13, color: p.faint)],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.onTap,
    required this.label,
    this.filled = false,
    this.onLongPress,
    this.busy = false,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool filled;

  /// A spinner in place of the icon (the button's work is on its way).
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final enabled = onTap != null;
    final active = filled && enabled;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: TapTarget(
        onTap: onTap,
        onLongPress: onLongPress,
        child: AnimatedContainer(
          duration: Motion.of(context, const Duration(milliseconds: 180)),
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: active ? p.accent : (filled ? p.raised : p.surface),
            border: filled ? null : Border.all(color: p.border),
            boxShadow: active
                ? [
                    BoxShadow(
                      color: p.accent.withValues(alpha: 0.45),
                      blurRadius: 14,
                      spreadRadius: -4,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onTap,
              onLongPress: onLongPress,
              child: busy
                  // The button's own label says what it is busy with ("Sending…").
                  ? Center(child: BusySpinner(color: p.muted, semanticsLabel: ''))
                  : Icon(icon, size: 18, color: active ? p.onAccent : (filled ? p.faint : p.text)),
            ),
          ),
        ),
      ),
    );
  }
}

/// An icon and a label, for a menu item.
class _MenuLine extends StatelessWidget {
  const _MenuLine(this.icon, this.label);
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, size: 18),
      const SizedBox(width: 12),
      Flexible(child: Text(label)),
    ],
  );
}
