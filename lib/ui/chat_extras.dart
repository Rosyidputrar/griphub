import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../agent/agent_client.dart';
import '../agent/agent_controller.dart';
import '../agent/agent_fs.dart';
import '../agent/drafts.dart';
import '../agent/features.dart';
import '../agent/sent_attachments.dart';
import '../agent/updater.dart' show formatBytes;
import 'attachment_viewer.dart';
import 'i18n.dart';
import 'changes_screen.dart';
import 'code_view.dart';
import 'editor_screen.dart';
import 'chat_export.dart';
import 'diff_view.dart';
import 'errors.dart';
import 'files_screen.dart';
import 'git_screen.dart';
import 'image_tool_card.dart';
import 'kit.dart';
import 'memory_screen.dart';
import 'predictive_back.dart';
import 'preview_open.dart';
import 'review_screen.dart';
import 'search_screen.dart';
import 'sheet.dart';
import 'tasks_screen.dart';
import 'theme.dart';
import 'usage_screen.dart';

// ---------------------------------------------------------------------------
// Attachments

/// A file or picture attached to the next message.
class Attachment {
  Attachment(this.path, this.name, {this.mime});
  final String path;
  final String name;
  final String? mime;

  static const _imageTypes = {
    'png': 'image/png',
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'webp': 'image/webp',
    'gif': 'image/gif',
  };

  String get ext => name.contains('.') ? name.split('.').last.toLowerCase() : '';
  String? get imageMime => mime?.startsWith('image/') == true ? mime : _imageTypes[ext];
  bool get isImage => imageMime != null;

  /// Long text pasted into the composer, kept as a file (see [LongPasteFormatter]).
  bool get isPasted => name == pastedName;
}

/// Pasting more than this many characters, or at least this many lines, attaches the text as a file instead.
const longPasteChars = 1000;
const longPasteLines = 10;

/// Whether [text] is long enough to become an attachment when pasted: more
/// than [longPasteChars] characters, or [longPasteLines] lines or more (a
/// trailing line break does not count as a line).
bool isLongPaste(String text) =>
    text.length > longPasteChars || '\n'.allMatches(text.trimRight()).length + 1 >= longPasteLines;

/// Turns a long paste into an attachment: the field is left as it was and [onLongPaste] gets the text.
///
/// A paste is told apart from typing by size: one edit that inserts more than [longPasteChars] characters or
/// at least [longPasteLines] lines. Keyboards insert a word or a suggestion at a time, and text the app sets itself
/// (voice input, shared text, a restored draft) never goes through input formatters.
class LongPasteFormatter extends TextInputFormatter {
  LongPasteFormatter(this.onLongPaste);
  final void Function(String text) onLongPaste;

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final before = oldValue.text;
    final after = newValue.text;
    // What this edit inserted: newValue minus the prefix and suffix it shares with oldValue.
    var start = 0;
    final shortest = before.length < after.length ? before.length : after.length;
    while (start < shortest && before.codeUnitAt(start) == after.codeUnitAt(start)) {
      start++;
    }
    var end = 0;
    while (end < shortest - start &&
        before.codeUnitAt(before.length - 1 - end) == after.codeUnitAt(after.length - 1 - end)) {
      end++;
    }
    final inserted = after.substring(start, after.length - end);
    if (!isLongPaste(inserted)) return newValue;
    // After this edit is applied; the callback updates widgets.
    scheduleMicrotask(() => onLongPaste(inserted));
    return oldValue;
  }
}

/// Writes pasted text to a file and returns it as an attachment. A small paste is written at once (the chip is there
/// the moment the field stays empty); a large one is written off the UI thread, so it cannot block a frame. Readers
/// that need the contents (the send path, a draft copy) wait with [Drafts.awaitWrite].
Attachment pastedAttachment(String text) {
  final dir = Directory('${Directory.systemTemp.path}/griphub-paste/${DateTime.now().microsecondsSinceEpoch}')
    ..createSync(recursive: true);
  final file = File('${dir.path}/$pastedName')..createSync();
  if (text.length <= _smallPasteChars) {
    file.writeAsStringSync(text);
  } else {
    Drafts.trackWrite(file.path, file.writeAsString(text));
  }
  return Attachment(file.path, pastedName, mime: 'text/plain');
}

/// A paste up to this size is written before returning: on a typical clipboard it is a few milliseconds, and the
/// caller can read it straight away. Above it the write goes to the background.
const _smallPasteChars = 64 * 1024;
const _smallPasteBytes = 64 * 1024;

/// What a pasted picture is called; the type decides the extension.
const pastedImageStem = 'pasted-image';

/// Writes a picture pasted from the keyboard (its bytes and type) to a file and returns it as an attachment, like
/// [pastedAttachment] does for long text: small pictures land at once, screenshots of a few megabytes go to the
/// background so the paste does not block a frame.
Attachment pastedImageAttachment(Uint8List bytes, String mime) {
  final ext = switch (mime) {
    'image/jpeg' => 'jpg',
    'image/webp' => 'webp',
    'image/gif' => 'gif',
    _ => 'png',
  };
  final dir = Directory('${Directory.systemTemp.path}/griphub-paste/${DateTime.now().microsecondsSinceEpoch}')
    ..createSync(recursive: true);
  final file = File('${dir.path}/$pastedImageStem.$ext')..createSync();
  if (bytes.length <= _smallPasteBytes) {
    file.writeAsBytesSync(bytes);
  } else {
    Drafts.trackWrite(file.path, file.writeAsBytes(bytes));
  }
  return Attachment(file.path, '$pastedImageStem.$ext', mime: mime);
}

/// The picture types a keyboard may paste into the composer.
const pasteImageTypes = ['image/png', 'image/jpeg', 'image/webp', 'image/gif'];

/// The biggest file sent at all, picture or not: past it the send would be slower than it is useful, so it is left out
/// with a notice instead of disappearing into an upload in silence.
const maxAttachmentBytes = 25 * 1024 * 1024;

/// The biggest picture given to the model as a picture. A larger one still reaches it as a file (with a notice), never
/// silently and never without the person knowing.
const maxImageInlineBytes = 8 * 1024 * 1024;

/// Pictures go to the model as images; other files are copied into the
/// project's `.attachments/` folder and referenced by path in the message.
/// Every attachment is ALSO copied there (with a unique name, so two
/// same-named attachments never overwrite each other) and returned in
/// [files], so the sent message can show it later. Unreadable files are
/// skipped rather than failing the send, and a file too large to send (or a
/// picture too large to read into the model) is said in [notices].
///
/// The attachments live on the phone ([Attachment.path]); the project folder is on the agent's machine ([fs]), so on
/// a server they are uploaded ([onProgress], [cancel], and [onFile] naming the file being sent). A failed upload or a
/// cancel throws: nothing is sent then.
Future<({String text, List<Map<String, String>> images, List<SentAttachment> files, List<String> notices})> preparePrompt(
  String text,
  List<Attachment> attachments,
  String cwd,
  AgentFs fs, {
  Progress? onProgress,
  CancelToken? cancel,
  void Function(String label)? onFile,
}) async {
  final images = <Map<String, String>>[];
  final paths = <String>[];
  final files = <SentAttachment>[];
  final notices = <String>[];
  final dir = '$cwd/.attachments';
  final stamp = DateTime.now().microsecondsSinceEpoch;
  final present = [
    for (final a in attachments)
      if (await _usable(a.path)) a,
  ];
  if (present.isNotEmpty) await fs.mkdir(dir);
  for (var i = 0; i < attachments.length; i++) {
    final a = attachments[i];
    final file = File(a.path);
    if (!await _usable(a.path)) continue;
    final length = await _fileSize(file);
    if (length >= maxAttachmentBytes) {
      notices.add(tr('Too large to send: {name} ({size}).').replaceAll('{name}', a.name).replaceAll('{size}', formatBytes(length)));
      continue;
    }
    // The attachment's name becomes the last segment of the uploaded path: take its basename and refuse anything that
    // could add a segment (SEC-04). The prefix already made traversal impossible; this keeps the rule local too.
    final safe = safeFileName(a.name);
    if (safe == null) {
      notices.add(tr('Skipped attachment: {name} has an unusable name.').replaceAll('{name}', a.name));
      continue;
    }
    final target = '$dir/${stamp}_${i}_$safe';
    if (parentPath(target) != dir) continue; // the prefix and one safe segment can only land inside .attachments
    cancel?.check();
    onFile?.call(present.length > 1 ? '${a.name} · ${present.indexOf(a) + 1} ${tr('of')} ${present.length}' : a.name);
    try {
      await fs.upload(a.path, target, onProgress: onProgress, cancel: cancel);
    } on FileSystemException {
      continue; // unreadable on the phone
    }
    files.add((path: target, name: a.name, mime: a.imageMime ?? a.mime, size: length));
    if (a.isImage && length >= 0 && length < maxImageInlineBytes) {
      final bytes = await file.readAsBytes();
      images.add({'type': 'image', 'data': await _base64Data(bytes), 'mimeType': a.imageMime!});
    } else {
      paths.add(target);
      // Said out loud, not a silent fallback: the model sees the file, not the picture.
      if (a.isImage && length >= maxImageInlineBytes) {
        notices.add(
          tr('{name} is too large to read as a picture ({size}); it was sent as a file.')
              .replaceAll('{name}', a.name)
              .replaceAll('{size}', formatBytes(length)),
        );
      }
    }
  }
  final note = paths.isEmpty ? '' : '\n\nAttached files:\n${paths.map((p) => '- $p').join('\n')}';
  return (text: '$text$note'.trim(), images: images, files: files, notices: notices);
}

/// Whether [path] is a readable file, waiting for a background paste write first if one is under way.
Future<bool> _usable(String path) async {
  await Drafts.awaitWrite(path);
  return File(path).exists();
}

/// Above this size base64 runs in an isolate: a 8 MB photo is a frame's worth of work.
const _base64InIsolateOver = 256 * 1024;

Future<String> _base64Data(Uint8List bytes) =>
    bytes.length > _base64InIsolateOver ? compute(_base64Of, bytes) : Future.value(_base64Of(bytes));

String _base64Of(Uint8List bytes) => base64Encode(bytes);

Future<int> _fileSize(File file) async {
  try {
    return await file.length();
  } catch (_) {
    return -1;
  }
}

/// Asks where to attach from. With [client], a picture on the clipboard is offered too ("Paste image").
///
/// With [onScan], "Scan a document" is offered: a photo taken now goes to [onScan] (read into text) instead of being
/// attached.
Future<List<Attachment>> pickAttachments(BuildContext context, {AgentClient? client, Future<void> Function(String path)? onScan}) async {
  final clipboardImage = await client?.clipboardHasImage() ?? false;
  if (!context.mounted) return const [];
  final choice = await showAppSheet<String>(
    context: context,
    builder: (context) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: SettingsGroup(
          children: [
            SettingsRow(
              icon: LucideIcons.images,
              color: context.palette.accentAlt,
              title: tr('Photos'),
              subtitle: tr('Screenshots, sketches, error photos'),
              onTap: () => Navigator.pop(context, 'gallery'),
            ),
            SettingsRow(
              icon: LucideIcons.camera,
              color: const Color(0xFF30A46C),
              title: tr('Camera'),
              subtitle: tr('Take a picture now'),
              onTap: () => Navigator.pop(context, 'camera'),
            ),
            if (onScan != null)
              SettingsRow(
                icon: LucideIcons.scanText,
                color: const Color(0xFF0EA5E9),
                title: tr('Scan a document'),
                subtitle: tr('A photo of a page or receipt, read into text'),
                onTap: () => Navigator.pop(context, 'scan'),
              ),
            SettingsRow(
              icon: LucideIcons.paperclip,
              color: const Color(0xFFF76B15),
              title: tr('Files'),
              subtitle: tr('PDFs, code, data, anything'),
              onTap: () => Navigator.pop(context, 'files'),
            ),
            if (clipboardImage)
              SettingsRow(
                icon: LucideIcons.clipboardPaste,
                color: const Color(0xFF8E4EC6),
                title: tr('Paste image'),
                subtitle: tr('The picture you copied'),
                onTap: () => Navigator.pop(context, 'clipboard'),
              ),
          ],
        ),
      ),
    ),
  );
  final picker = ImagePicker();
  switch (choice) {
    case 'gallery':
      final images = await picker.pickMultiImage(imageQuality: 85, maxWidth: 2048);
      return [for (final x in images) Attachment(x.path, x.name, mime: x.mimeType)];
    case 'camera':
      final x = await picker.pickImage(source: ImageSource.camera, imageQuality: 85, maxWidth: 2048);
      return x == null ? [] : [Attachment(x.path, x.name, mime: x.mimeType)];
    case 'scan':
      final x = await picker.pickImage(source: ImageSource.camera, imageQuality: 90, maxWidth: 2400);
      if (x != null) await onScan?.call(x.path);
      return const [];
    case 'clipboard':
      final image = await client?.clipboardImage();
      return image == null ? const [] : [Attachment(image['path']!, image['name']!, mime: image['mime'])];
    case 'files':
      final files = await FilePicker.pickFiles();
      return [
        for (final f in files)
          if (f.path != null) Attachment(f.path!, f.name),
      ];
  }
  return const [];
}

/// Thumbnails / chips of what will be sent with the next message.
class AttachmentStrip extends StatelessWidget {
  const AttachmentStrip({super.key, required this.items, required this.onRemove, this.onOpen});
  final List<Attachment> items;
  final void Function(Attachment) onRemove;

  /// Tapping an attachment (a long paste opens its preview).
  final void Function(Attachment)? onOpen;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return SizedBox(
      height: 68,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final a = items[i];
          return Stack(
            clipBehavior: Clip.none,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(Radii.md),
                child: a.isPasted
                    ? GestureDetector(onTap: onOpen == null ? null : () => onOpen!(a), child: _PastedChip(attachment: a))
                    : a.isImage
                    ? Image.file(
                        File(a.path),
                        width: 56,
                        height: 56,
                        fit: BoxFit.cover,
                        // 56 dp on screen, not the camera picture's 4000 px.
                        cacheWidth: thumbWidth(context, 56),
                      )
                    : Container(
                        width: 120,
                        height: 56,
                        color: p.raised,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        alignment: Alignment.centerLeft,
                        child: Row(
                          children: [
                            Icon(LucideIcons.fileText, size: 16, color: p.muted),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                a.name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 11, color: p.text),
                              ),
                            ),
                          ],
                        ),
                      ),
              ),
              Positioned(
                right: -6,
                top: -6,
                child: GestureDetector(
                  onTap: () => onRemove(a),
                  child: Container(
                    width: 20,
                    height: 20,
                    decoration: BoxDecoration(color: p.text, shape: BoxShape.circle),
                    child: Icon(LucideIcons.x, size: 12, color: p.inverse),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// A long paste waiting to be sent: a TXT badge with its size, and "Pasted content".
class _PastedChip extends StatelessWidget {
  const _PastedChip({required this.attachment});
  final Attachment attachment;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    var size = -1;
    try {
      size = File(attachment.path).lengthSync();
    } catch (_) {}
    return Container(
      // Wide enough for "Konten yang ditempel" on one line.
      width: 156,
      height: 56,
      padding: const EdgeInsets.fromLTRB(10, 7, 10, 7),
      decoration: BoxDecoration(
        color: p.raised,
        borderRadius: BorderRadius.circular(Radii.md),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(Radii.sm),
                  border: Border.all(color: p.border),
                ),
                child: Text(
                  'TXT',
                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: p.muted, letterSpacing: 0.4),
                ),
              ),
              if (size >= 0) ...[
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    formatBytes(size),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10.5, color: p.faint),
                  ),
                ),
              ],
            ],
          ),
          Text(
            tr('Pasted content'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: p.text),
          ),
        ],
      ),
    );
  }
}

/// A long paste's preview, from its chip in the composer. Pops true for "Paste as text".
Future<bool?> showPastedSheet(BuildContext context, String text) => showSheet<bool>(
  context: context,
  isScrollControlled: true,
  builder: (context) {
    final p = context.palette;
    final lines = '\n'.allMatches(text).length + 1;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(tr('Pasted content'), style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(
              '${lines == 1 ? tr('1 line') : tr('{n} lines').replaceAll('{n}', localNumber('$lines'))} · '
              '${formatBytes(utf8.encode(text).length)}',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.muted),
            ),
            const SizedBox(height: 12),
            CodeBox(
              // A preview: the start is enough to recognise it, and long text stays cheap to draw.
              text: text.length > 6000 ? '${text.substring(0, 6000)}\n…' : text,
              copyText: text,
              label: pastedName,
              language: 'text',
              maxHeight: MediaQuery.sizeOf(context).height * 0.4,
            ),
            const SizedBox(height: 14),
            Text(
              tr('Sent with your message as a file the agent reads, so a long log or document does not fill the chat.'),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.muted),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: () => Navigator.pop(context, true),
              icon: const Icon(LucideIcons.textCursorInput, size: 16),
              label: Text(tr('Paste as text')),
            ),
          ],
        ),
      ),
    );
  },
);

// ---------------------------------------------------------------------------
// Approvals

/// Asks once before turning every approval off, since pi can then delete files or push without asking.
/// The agent is mid-turn and the user picked another chat: stop it and
/// switch, or stay. Switching without stopping would drop the reply.
Future<bool> confirmStopToSwitch(BuildContext context) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(tr('Stop the agent and switch?')),
      content: Text(
        tr('The agent is still working in this chat. Switching stops it; what it has done so far stays in the chat.'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
        FilledButton(
          style: dangerButtonStyle(context),
          onPressed: () => Navigator.pop(context, true),
          child: Text(tr('Stop and switch')),
        ),
      ],
    ),
  );
  return ok == true;
}

/// The app-wide messenger, for what is said outside any one screen (a chat switch that could not go ahead).
final rootMessenger = GlobalKey<ScaffoldMessengerState>();

/// The app window's navigator (MaterialApp's).
final rootNavigator = GlobalKey<NavigatorState>();

/// Decoded-bitmap cache kept on a low-RAM phone: the default (100 MB, 1000 images) is what a 4 GB phone can spare.
const _lowRamImageCacheBytes = 32 * 1024 * 1024;
const _lowRamImageCacheCount = 120;

/// Lowers the image cache on a phone Android calls low-RAM. Runs when the flag arrives (Settings, Appearance can set it
/// too), and never raises it: the rich default stays for every other phone.
void applyLowRamImageCache() {
  if (!Appearance.instance.lowRamDevice) return;
  final cache = PaintingBinding.instance.imageCache;
  if (cache.maximumSizeBytes <= _lowRamImageCacheBytes) return;
  cache.maximumSizeBytes = _lowRamImageCacheBytes;
  cache.maximumSize = _lowRamImageCacheCount;
}

/// Covers every screen while Stop and switch waits for the agent to stop, so the wait is visible and nothing else can
/// be tapped meanwhile; and says it when the agent did not stop in time (the switch then does not happen).
class StopToSwitchOverlay extends StatefulWidget {
  const StopToSwitchOverlay({super.key, required this.agent, required this.child});
  final AgentController agent;
  final Widget child;

  @override
  State<StopToSwitchOverlay> createState() => _StopToSwitchOverlayState();
}

class _StopToSwitchOverlayState extends State<StopToSwitchOverlay> {
  late final StreamSubscription<String> _problems;

  @override
  void initState() {
    super.initState();
    // The app's first frame is here: a low-RAM phone gets the smaller image cache from now on.
    Appearance.instance.addListener(applyLowRamImageCache);
    applyLowRamImageCache();
    _problems = widget.agent.switchProblems.stream.listen((m) {
      rootMessenger.currentState
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(tr(m))));
    });
  }

  @override
  void dispose() {
    Appearance.instance.removeListener(applyLowRamImageCache);
    _problems.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListenableBuilder(
      listenable: widget.agent,
      builder: (context, child) => Stack(
        children: [
          child!,
          if (widget.agent.stoppingToSwitch)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black.withValues(alpha: 0.35),
                child: Center(
                  child: Material(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(Radii.lg),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const BusySpinner(size: 18),
                          const SizedBox(width: 12),
                          Text(tr('Stopping the agent…'), style: Theme.of(context).textTheme.bodyMedium),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
      child: widget.child,
    );
  }
}

Future<bool> confirmBypass(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(tr('Bypass all permissions?')),
        content: Text(
          tr(
            'The agent will run every command, edit any file and use every tool without asking. This stays on for all chats until you turn it off in Settings > Approvals.',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: dangerButtonStyle(context),
            child: Text(tr('Bypass')),
          ),
        ],
      ),
    ) ??
    false;

/// The first approval in the queue. After an answer, the answered card stays
/// on screen (disabled) for a moment before the next one slides in: without
/// this, the second half of a double-tap lands on the NEXT card's Allow
/// button and approves an action the user never saw.
class ApprovalCards extends StatefulWidget {
  const ApprovalCards({super.key, required this.features, this.agent});
  final Features features;

  /// The chat's agent: "Bypass all permissions" on a card goes through it, so the chat shows at once that it is on.
  final AgentController? agent;

  @override
  State<ApprovalCards> createState() => _ApprovalCardsState();
}

class _ApprovalCardsState extends State<ApprovalCards> {
  Approval? _justAnswered;
  Timer? _timer;

  /// The card last announced with a buzz, so each approval buzzes once.
  String? _buzzed;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _onAnswered(Approval a) {
    _timer?.cancel();
    setState(() => _justAnswered = a);
    _timer = Timer(const Duration(milliseconds: 600), () {
      if (mounted) setState(() => _justAnswered = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.features,
      builder: (context, _) {
        final approvals = widget.features.approvals;
        final a = _justAnswered ?? (approvals.isEmpty ? null : approvals.first);
        if (a != null && _justAnswered == null && a.id != _buzzed) {
          _buzzed = a.id;
          // The agent stopped to ask: worth a nudge, even if the user is looking elsewhere.
          WidgetsBinding.instance.addPostFrameCallback((_) => HapticFeedback.mediumImpact());
        }
        // Rises from the composer and folds back into it; the next card in the queue cross-fades
        // in once the answered one has had its moment on screen (see _onAnswered).
        return AnimatedSwitcher(
          duration: Motion.of(context, Motion.normal),
          switchInCurve: Motion.curve,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, animation) => SizeTransition(
            sizeFactor: animation,
            alignment: Alignment.bottomCenter,
            child: FadeTransition(
              opacity: animation,
              child: SlideTransition(
                position: Tween(begin: const Offset(0, 0.12), end: Offset.zero).animate(animation),
                // A card on its way out takes no taps, so only the card fading in can be answered.
                child: AnimatedBuilder(
                  animation: animation,
                  child: child,
                  builder: (context, child) => IgnorePointer(
                    ignoring: animation.status == AnimationStatus.reverse,
                    child: child,
                  ),
                ),
              ),
            ),
          ),
          child: a == null ? const SizedBox(key: ValueKey('none'), width: double.infinity) : _card(context, a, approvals),
        );
      },
    );
  }

  Widget _card(BuildContext context, Approval a, List<Approval> approvals) {
    final p = context.palette;
    final text = Theme.of(context).textTheme;
    // A picture over the user's own limit: a question about spending, not a permission (no "Always", no bypass).
    final spend = a.toolName == 'generate_image' && a.key.isEmpty;
    return Padding(
          key: ValueKey(a.id),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(Radii.xl),
              border: Border.all(color: (spend ? imageViolet : p.warning).withValues(alpha: 0.6), width: 1.2),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    IconTile(icon: toolIcon(a.toolName), color: spend ? imageViolet : p.warning, size: 32),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(spend ? tr('Make these pictures?') : '${tr('Allow')} ${a.toolName}?', style: text.titleSmall),
                          Text(tr(a.reason), style: text.bodySmall),
                        ],
                      ),
                    ),
                    if (approvals.length > 1) Pill('+${approvals.length - 1}', color: p.muted),
                  ],
                ),
                const SizedBox(height: 10),
                // An edit or a write shows what it changes, so it is allowed knowing that; anything else, what it runs.
                if (a.patch != null)
                  ApprovalPatch(patch: a.patch!)
                else
                  Container(
                    width: double.infinity,
                    constraints: const BoxConstraints(maxHeight: 110),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(Radii.md)),
                    child: SingleChildScrollView(
                      child: Text(
                        a.summary,
                        style: TextStyle(fontFamily: mono, fontSize: 12, color: p.text, height: 1.45),
                      ),
                    ),
                  ),
                const SizedBox(height: 10),
                _ApprovalActions(
                  key: ValueKey(a.id),
                  features: widget.features,
                  approval: a,
                  onAnswered: () => _onAnswered(a),
                ),
                if (!spend) TextButton.icon(
                  onPressed: () async {
                    if (!await confirmBypass(context)) return;
                    try {
                      final agent = widget.agent;
                      if (agent != null) {
                        await agent.setApprovalMode('auto');
                      } else {
                        await widget.features.client.call('settings_set', {
                          'settings': {'approvalMode': 'auto'},
                        });
                      }
                      for (final pending in [...widget.features.approvals]) {
                        await widget.features.answer(pending, allow: true);
                      }
                    } catch (e) {
                      // Offline, or the host did not take it: the cards that were not answered are still here.
                      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(e))));
                    }
                  },
                  style: TextButton.styleFrom(foregroundColor: p.muted),
                  icon: const Icon(LucideIcons.shieldOff, size: 16),
                  label: Text(tr('Bypass all permissions')),
                ),
              ],
            ),
          ),
        );
  }
}

/// Deny / Always / Allow for one approval card. The buttons disable on the
/// first tap, and the parent keeps the answered card on screen briefly, so
/// a double-tap cannot approve the next card in the queue unseen.
class _ApprovalActions extends StatefulWidget {
  const _ApprovalActions({super.key, required this.features, required this.approval, this.onAnswered});
  final Features features;
  final Approval approval;

  /// Called synchronously on the first tap, before the answer round-trip.
  final void Function()? onAnswered;

  @override
  State<_ApprovalActions> createState() => _ApprovalActionsState();
}

class _ApprovalActionsState extends State<_ApprovalActions> {
  bool _responded = false;

  Future<void> _answer({required bool allow, bool always = false}) async {
    if (_responded) return;
    setState(() => _responded = true);
    widget.onAnswered?.call();
    try {
      await widget.features.answer(widget.approval, allow: allow, always: always);
    } catch (e) {
      // The answer did not get to the host, which is still waiting for it: the card is back, and can be answered again.
      if (!mounted) return;
      setState(() => _responded = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    // A server agent keeps waiting while the link is down; an answer tapped now could only get lost.
    return ValueListenableBuilder<Connection>(
      valueListenable: widget.features.client.connection,
      builder: (context, link, _) => _buttons(context, offline: !link.connected),
    );
  }

  Widget _buttons(BuildContext context, {required bool offline}) {
    final p = context.palette;
    final blocked = _responded || offline;
    final deny = OutlinedButton(
      onPressed: blocked ? null : () => _answer(allow: false),
      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 42), foregroundColor: p.danger),
      child: Text(tr('Deny')),
    );
    final always = OutlinedButton(
      onPressed: blocked ? null : () => _answer(allow: true, always: true),
      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 42)),
      child: Text(tr('Always')),
    );
    final allow = FilledButton(
      onPressed: blocked ? null : () => _answer(allow: true),
      style: FilledButton.styleFrom(minimumSize: const Size(0, 42)),
      child: Text(tr('Allow')),
    );
    // A spending question (a picture over the user's limit) has no "Always": one tap would turn the limit off.
    if (widget.approval.key.isEmpty && widget.approval.toolName == 'generate_image') {
      final pair = Row(
        children: [
          Expanded(child: deny),
          const SizedBox(width: 8),
          Expanded(child: allow),
        ],
      );
      if (!offline) return pair;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          pair,
          const SizedBox(height: 8),
          Text(
            tr('Not connected. The agent is still waiting for your answer: reconnect to answer.'),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.muted),
          ),
        ],
      );
    }
    final buttons = LayoutBuilder(
      builder: (context, constraints) {
        // Equal thirds must fit the widest label; on a narrow phone with large text "Izinkan" broke into "Izin/kan".
        final style = Theme.of(context).textTheme.labelLarge;
        final scaler = MediaQuery.textScalerOf(context);
        var widest = 0.0;
        for (final l in [tr('Deny'), tr('Always'), tr('Allow')]) {
          final tp = TextPainter(
            text: TextSpan(text: l, style: style),
            textScaler: scaler,
            maxLines: 1,
            textDirection: Directionality.of(context),
          )..layout();
          if (tp.width > widest) widest = tp.width;
          tp.dispose();
        }
        if ((widest + 48) * 3 + 16 > constraints.maxWidth) {
          // Stacked: the likely answer on top, the destructive one last.
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [allow, const SizedBox(height: 8), always, const SizedBox(height: 8), deny],
          );
        }
        return Row(
          children: [
            Expanded(child: deny),
            const SizedBox(width: 8),
            Expanded(child: always),
            const SizedBox(width: 8),
            Expanded(child: allow),
          ],
        );
      },
    );
    if (!offline) return buttons;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        buttons,
        const SizedBox(height: 8),
        Text(
          tr('Not connected. The agent is still waiting for your answer: reconnect to answer.'),
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.muted),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Bypass

/// While approvals are bypassed (for every chat, until turned off) the chat says so: the agent acts without asking, and
/// nothing else on the screen would remind anyone. One tap puts the question back.
class BypassBar extends StatelessWidget {
  const BypassBar({super.key, required this.agent});
  final AgentController agent;

  Future<void> _turnOff(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await agent.setApprovalMode('ask_risky');
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(friendlyError(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (agent.approvalMode != 'auto') return const SizedBox.shrink();
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
        decoration: BoxDecoration(color: p.danger.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(Radii.lg)),
        child: Row(
          children: [
            Icon(LucideIcons.shieldOff, size: 16, color: p.danger),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                tr('Permissions bypassed: the agent acts without asking, in every chat.'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.text),
              ),
            ),
            TextButton(onPressed: () => _turnOff(context), child: Text(tr('Turn off'))),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Plan mode

/// After the agent answers in plan mode: approve and run, or keep planning.
class PlanBar extends StatelessWidget {
  const PlanBar({super.key, required this.agent});
  final AgentController agent;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    if (!agent.planMode || agent.busy || agent.entries.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
        decoration: BoxDecoration(color: p.accent.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(Radii.lg)),
        child: Row(
          children: [
            Icon(LucideIcons.listChecks, size: 18, color: p.accent),
            const SizedBox(width: 10),
            Expanded(
              child: Text(tr('Plan mode'), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
            ),
            TextButton(onPressed: () => agent.setPlanMode(false), child: Text(tr('Exit'))),
            FilledButton(
              onPressed: agent.approvePlan,
              style: FilledButton.styleFrom(minimumSize: const Size(0, 38)),
              child: Text(tr('Approve & run')),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Dev servers

/// A server the agent started: preview it, or share a public link.
/// After the agent's turn, when the project has uncommitted changes: how many files, and the way to review and commit
/// them. Closed, it stays away until the next turn.
class ReviewBanner extends StatelessWidget {
  const ReviewBanner({super.key, required this.files, required this.onReview, required this.onClose});
  final int files;
  final VoidCallback onReview;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Material(
        color: p.surface,
        borderRadius: BorderRadius.circular(Radii.lg),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 2, 2, 2),
          child: Row(
            children: [
              Icon(LucideIcons.gitCommitHorizontal, size: 18, color: p.success),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  files == 1 ? tr('1 file changed') : tr('{n} files changed').replaceAll('{n}', '$files'),
                  style: text.labelLarge,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(onPressed: onReview, child: Text(tr('Review & commit'))),
              IconButton(
                tooltip: tr('Close'),
                icon: Icon(LucideIcons.x, size: 18, color: p.muted),
                onPressed: onClose,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class DevServerBanner extends StatefulWidget {
  const DevServerBanner({super.key, required this.agent});
  final AgentController agent;

  @override
  State<DevServerBanner> createState() => _DevServerBannerState();
}

class _DevServerBannerState extends State<DevServerBanner> {
  final opening = <int>{};

  /// Ports whose preview is being opened (on a server the port is forwarded to this phone first, which takes a moment).
  final previewing = <int>{};

  Future<void> _preview(int port, String url) async {
    setState(() => previewing.add(port));
    try {
      await openDevServer(context, widget.agent, port, url);
    } finally {
      if (mounted) setState(() => previewing.remove(port));
    }
  }

  Future<void> _share(int port) async {
    final f = widget.agent.features;
    setState(() => opening.add(port));
    try {
      final url = f.tunnels[port] ?? await f.startTunnel(port);
      await Clipboard.setData(ClipboardData(text: url));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${tr('Public link copied')}: $url'),
            action: SnackBarAction(label: tr('Open'), onPressed: () => widget.agent.client.openUrl(url)),
          ),
        );
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(e))));
    } finally {
      if (mounted) setState(() => opening.remove(port));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final f = widget.agent.features;
    return ListenableBuilder(
      listenable: f,
      builder: (context, _) {
        if (f.devServers.isEmpty) return const SizedBox.shrink();
        return Column(
          children: [
            for (final e in f.devServers.entries)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(14, 6, 4, 6),
                  decoration: BoxDecoration(
                    color: p.success.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(Radii.lg),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(color: p.success, shape: BoxShape.circle),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          // On a server, "localhost" would read as this phone.
                          f.tunnels[e.key] ?? (widget.agent.client.isRemote ? 'server:${e.key}' : 'localhost:${e.key}'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontFamily: mono, fontSize: 12.5, color: p.text),
                        ),
                      ),
                      previewing.contains(e.key)
                          ? const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                              child: BusySpinner(),
                            )
                          : TextButton(onPressed: () => _preview(e.key, e.value), child: Text(tr('Preview'))),
                      opening.contains(e.key)
                          ? const Padding(
                              padding: EdgeInsets.all(12),
                              child: BusySpinner(),
                            )
                          : IconButton(
                              tooltip: tr('Share a public link'),
                              icon: const Icon(LucideIcons.share2, size: 18),
                              onPressed: () => _share(e.key),
                            ),
                      IconButton(
                        tooltip: tr('Dismiss'),
                        icon: Icon(LucideIcons.x, size: 16, color: p.muted),
                        onPressed: () {
                          if (f.tunnels.containsKey(e.key)) f.stopTunnel(e.key);
                          f.dismissDevServer(e.key);
                        },
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Slash commands

/// Suggestions while the message starts with "/": templates and skills.
class SlashMenu extends StatelessWidget {
  const SlashMenu({super.key, required this.commands, required this.query, required this.onPick});
  final List<SlashCommand> commands;
  final String query;
  final void Function(SlashCommand) onPick;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final q = query.toLowerCase();
    final matches = commands.where((c) => c.name.toLowerCase().contains(q)).take(8).toList();
    if (matches.isEmpty) return const SizedBox.shrink();
    // The fill is a Material's, not the box's: rows paint their touch ripple on the nearest Material, and a coloured
    // box between them hid it.
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      constraints: const BoxConstraints(maxHeight: 260),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.lg),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 20, offset: const Offset(0, 6))],
      ),
      child: Material(
        color: p.bg,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Radii.lg),
          side: BorderSide(color: p.border),
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 6),
          children: [
            for (final c in matches)
              ListTile(
                dense: true,
                leading: Icon(c.isSkill ? LucideIcons.puzzle : LucideIcons.slash, size: 18, color: p.accent),
                title: Text(
                  '/${c.name}${c.hint != null ? '  ${c.hint}' : ''}',
                  style: TextStyle(fontFamily: mono, fontSize: 13, color: p.text),
                ),
                subtitle: Text(c.description, maxLines: 1, overflow: TextOverflow.ellipsis),
                onTap: () => onPick(c),
              ),
          ],
        ),
      ),
    );
  }
}

/// Where an @ mention is being typed in [text]: the @ and what follows it up to the cursor, with no space in between,
/// and the @ at the start or after a space (not an email address). Null when the cursor isn't in one.
({int start, String query})? mentionAt(String text, int cursor) {
  if (cursor < 0 || cursor > text.length) return null;
  for (var i = cursor - 1; i >= 0; i--) {
    final c = text[i];
    if (c == '@') {
      if (i > 0 && !RegExp(r'\s').hasMatch(text[i - 1])) return null;
      return (start: i, query: text.substring(i + 1, cursor));
    }
    if (RegExp(r'\s').hasMatch(c)) return null;
  }
  return null;
}

/// [text] with the mention at [start] (up to [cursor]) replaced by `@path `, and where the cursor goes after it.
({String text, int cursor}) insertMention(String text, int start, int cursor, String path) {
  final mention = '@$path ';
  // A space typed already after the cursor isn't doubled.
  final rest = text.substring(cursor);
  final out = text.substring(0, start) + (rest.startsWith(' ') ? mention.trimRight() : mention) + rest;
  return (text: out, cursor: start + mention.length);
}

/// The composer's @ list: project files matching what follows the @, picked to put their path in the message.
class MentionMenu extends StatelessWidget {
  const MentionMenu({super.key, required this.files, required this.onPick});
  final List<String> files;
  final void Function(String path) onPick;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    if (files.isEmpty) return const SizedBox.shrink();
    // The fill is a Material's, not the box's: rows paint their touch ripple on the nearest Material, and a coloured
    // box between them hid it.
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      constraints: const BoxConstraints(maxHeight: 260),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Radii.lg),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 20, offset: const Offset(0, 6))],
      ),
      child: Material(
        color: p.bg,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Radii.lg),
          side: BorderSide(color: p.border),
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 6),
          children: [
            for (final f in files.take(8))
              ListTile(
                dense: true,
                leading: Icon(LucideIcons.fileCode, size: 18, color: p.accent),
                title: Text(
                  f.substring(f.lastIndexOf('/') + 1),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontFamily: mono, fontSize: 13, color: p.text, fontWeight: FontWeight.w600),
                ),
                subtitle: f.contains('/')
                    ? Text(f.substring(0, f.lastIndexOf('/')), maxLines: 1, overflow: TextOverflow.ellipsis)
                    : null,
                onTap: () => onPick(f),
              ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Project tools menu

/// Sets the command self-verification runs for the open project; an empty one goes back to the one found by itself.
Future<void> editProjectCheck(BuildContext context, AgentController agent) async {
  final it = agent.integrations;
  final saved = await showDialog<String>(
    context: context,
    builder: (_) => _CheckCommandDialog(initial: it.settings?.projectVerify[agent.cwd] ?? ''),
  );
  if (saved == null) return;
  // Cleared: the project's command is found by itself again (no empty entry left behind).
  final map = {...?it.settings?.projectVerify, agent.cwd: saved.trim()}..removeWhere((_, v) => v.isEmpty);
  try {
    await it.updateSettings({'projectVerify': map});
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(e))));
  }
}

/// The dialog owns its field, so the field outlives the closing animation.
class _CheckCommandDialog extends StatefulWidget {
  const _CheckCommandDialog({required this.initial});
  final String initial;

  @override
  State<_CheckCommandDialog> createState() => _CheckCommandDialogState();
}

class _CheckCommandDialogState extends State<_CheckCommandDialog> {
  late final field = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(tr('Check command')),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          tr('Run after the agent changes files, before it may say it is done. Leave empty to use the one found in the project.'),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        TextField(
          controller: field,
          autofocus: true,
          style: const TextStyle(fontFamily: mono),
          decoration: const InputDecoration(hintText: 'npm test'),
        ),
      ],
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
      FilledButton(onPressed: () => Navigator.pop(context, field.text), child: Text(tr('Save'))),
    ],
  );
}

Future<void> showProjectTools(
  BuildContext context,
  AgentController agent, {
  required void Function(String prompt) onPrompt,
}) async {
  // Search results are a nested flow: the page opened from them leaves them half in view underneath.
  void push(Widget w) => Navigator.of(context).push(
    MaterialPageRoute(settings: w is SearchScreen ? SmoothPageTransitions.nested : null, builder: (_) => w),
  );
  final memory = '${agent.cwd}/AGENTS.md';
  await showSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheet) {
      void go(Widget w) {
        Navigator.pop(sheet);
        push(w);
      }

      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(tr('Project'), style: Theme.of(sheet).textTheme.titleLarge),
              const SizedBox(height: 12),
              // The chat itself, once there is something in it to share.
              if (agent.entries.isNotEmpty) ...[
                SettingsGroup(
                  children: [
                    SettingsRow(
                      icon: LucideIcons.share2,
                      color: context.palette.accent,
                      title: tr('Share this chat'),
                      subtitle: tr('As text or a Markdown file'),
                      onTap: () async {
                        Navigator.pop(sheet);
                        await showChatExport(context, agent);
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              SettingsGroup(
                children: [
                  SettingsRow(
                    icon: LucideIcons.folderOpen,
                    color: const Color(0xFFF76B15),
                    title: tr('Files'),
                    subtitle: tr('Browse and edit the project'),
                    onTap: () => go(FilesScreen(agent: agent)),
                  ),
                  SettingsRow(
                    icon: LucideIcons.search,
                    color: context.palette.accentAlt,
                    title: tr('Search'),
                    subtitle: tr('Find text across every file'),
                    onTap: () => go(SearchScreen(agent: agent)),
                  ),
                  SettingsRow(
                    icon: LucideIcons.history,
                    color: const Color(0xFF7C5CFC),
                    title: tr('Changes & undo'),
                    subtitle: tr('What the agent changed, and roll it back'),
                    onTap: () => go(ChangesScreen(agent: agent)),
                  ),
                  // The agent's changes in one place: read every diff, then commit them with a message it writes.
                  SettingsRow(
                    icon: LucideIcons.gitCommitHorizontal,
                    color: const Color(0xFF18794E),
                    title: tr('Review & commit'),
                    subtitle: tr('Every changed file with its diff, and a commit message the agent writes'),
                    onTap: () => go(ReviewScreen(agent: agent)),
                  ),
                  SettingsRow(
                    icon: LucideIcons.gitBranch,
                    color: const Color(0xFF111113),
                    title: tr('Git'),
                    subtitle: tr('Commit, push, branches, issues and PRs'),
                    onTap: () => go(GitScreen(agent: agent, onWork: onPrompt)),
                  ),
                  SettingsRow(
                    icon: LucideIcons.brain,
                    color: const Color(0xFFEC4899),
                    title: tr('Project memory'),
                    subtitle: tr('AGENTS.md: rules the agent follows in this folder'),
                    onTap: () async {
                      try {
                        if (!await agent.fs.exists(memory)) {
                          await agent.fs.writeString(
                            memory,
                            '# Project notes for the agent\n\n- Stack:\n- How to run:\n- Conventions:\n',
                          );
                        }
                      } catch (e) {
                        if (sheet.mounted) {
                          ScaffoldMessenger.of(sheet)
                              .showSnackBar(SnackBar(content: Text('${tr('Could not create it')}: ${friendlyError(e)}')));
                        }
                        return;
                      }
                      if (sheet.mounted) go(EditorScreen(agent: agent, path: memory));
                    },
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ListenableBuilder(
                listenable: agent.integrations,
                builder: (context, _) {
                  final it = agent.integrations;
                  final on = it.settings?.projectSearch[agent.cwd] ?? true;
                  Future<void> set(bool v) async {
                    final map = {...(it.settings?.projectSearch ?? {}), agent.cwd: v};
                    await it.updateSettings({'projectSearch': map});
                  }

                  final check = it.settings?.projectVerify[agent.cwd];

                  return SettingsGroup(
                    children: [
                      SettingsRow(
                        icon: LucideIcons.globe,
                        color: const Color(0xFF0EA5E9),
                        title: tr('Web search'),
                        subtitle: tr('Allow the agent to search the web in this project'),
                        onTap: () => set(!on),
                        trailing: LabeledSwitch(label: tr('Web search'), value: on, onChanged: set),
                      ),
                      // What the agent remembers about this project (agent/src/memory.ts), apart from AGENTS.md above.
                      SettingsRow(
                        icon: LucideIcons.brain,
                        color: const Color(0xFFEC4899),
                        title: tr('Project memory (agent)'),
                        subtitle: tr('Facts the agent keeps for this project'),
                        onTap: () => go(MemoryScreen(agent: agent, project: agent.cwd)),
                      ),
                      // Self-verification's command for this project (agent/src/verify.ts); empty = found by itself.
                      SettingsRow(
                        icon: LucideIcons.listChecks,
                        color: const Color(0xFF22C55E),
                        title: tr('Check command'),
                        subtitle: check == null || check.trim().isEmpty ? tr('Found by itself (npm test, flutter test, ...)') : check,
                        onTap: () => editProjectCheck(sheet, agent),
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 12),
              SettingsGroup(
                children: [
                  SettingsRow(
                    icon: LucideIcons.listTodo,
                    color: const Color(0xFF14B8A6),
                    title: tr('Background tasks'),
                    subtitle: tr('Queue, parallel agents and schedules'),
                    onTap: () => go(TasksScreen(agent: agent)),
                  ),
                  SettingsRow(
                    icon: LucideIcons.chartColumn,
                    color: const Color(0xFFF59E0B),
                    title: tr('Usage'),
                    subtitle: tr('Tokens and cost'),
                    onTap: () => go(UsageScreen(agent: agent)),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}
