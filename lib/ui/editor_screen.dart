import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:re_editor/re_editor.dart';
import 'package:re_highlight/languages/bash.dart';
import 'package:re_highlight/languages/c.dart';
import 'package:re_highlight/languages/cpp.dart';
import 'package:re_highlight/languages/csharp.dart';
import 'package:re_highlight/languages/css.dart';
import 'package:re_highlight/languages/dart.dart';
import 'package:re_highlight/languages/diff.dart';
import 'package:re_highlight/languages/dockerfile.dart';
import 'package:re_highlight/languages/go.dart';
import 'package:re_highlight/languages/gradle.dart';
import 'package:re_highlight/languages/ini.dart';
import 'package:re_highlight/languages/java.dart';
import 'package:re_highlight/languages/javascript.dart';
import 'package:re_highlight/languages/json.dart';
import 'package:re_highlight/languages/kotlin.dart';
import 'package:re_highlight/languages/lua.dart';
import 'package:re_highlight/languages/makefile.dart';
import 'package:re_highlight/languages/markdown.dart';
import 'package:re_highlight/languages/php.dart';
import 'package:re_highlight/languages/powershell.dart';
import 'package:re_highlight/languages/properties.dart';
import 'package:re_highlight/languages/python.dart';
import 'package:re_highlight/languages/ruby.dart';
import 'package:re_highlight/languages/rust.dart';
import 'package:re_highlight/languages/scss.dart';
import 'package:re_highlight/languages/sql.dart';
import 'package:re_highlight/languages/swift.dart';
import 'package:re_highlight/languages/typescript.dart';
import 'package:re_highlight/languages/xml.dart';
import 'package:re_highlight/languages/yaml.dart';
import 'package:re_highlight/re_highlight.dart' show Mode;

import '../agent/agent_client.dart';
import '../agent/agent_controller.dart';
import '../agent/agent_fs.dart';
import 'errors.dart';
import 'illustration.dart';
import 'kit.dart';
import 'preview_open.dart';
import 'i18n.dart';
import 'theme.dart';

/// Files bigger than this open read-only: the editor keeps every line in memory and re-highlights on edits.
const _maxEditableBytes = 1536 * 1024;

/// How much of a file too large to edit is read for the read-only view (never the whole file).
const _headBytes = 16 * 1024;

/// Whether [bytes] look like a binary file rather than text (FUNC-B-09). A NUL anywhere is conclusive; so is a UTF-16
/// BOM (the editor only writes UTF-8). Otherwise a sample is checked for other control characters: text may carry a
/// tab, a newline or an escape now and then, but a file where more than one byte in fifty is a control is not text.
bool looksBinaryContent(List<int> bytes) {
  if (bytes.isEmpty) return false;
  if (bytes.length >= 2 &&
      ((bytes[0] == 0xFF && bytes[1] == 0xFE) ||
          (bytes[0] == 0xFE && bytes[1] == 0xFF))) {
    return true;
  }
  if (bytes.contains(0)) return true;
  final n = bytes.length < 65536 ? bytes.length : 65536;
  var control = 0;
  for (var i = 0; i < n; i++) {
    final b = bytes[i];
    if (b < 0x09 || (b > 0x0D && b < 0x20) || b == 0x7F) control++;
  }
  return control >= 4 && control * 50 > n;
}

/// A full code editor for one project file, so small fixes don't need a round trip through the agent.
class EditorScreen extends StatefulWidget {
  const EditorScreen({
    super.key,
    required this.agent,
    required this.path,
    this.line,
    this.fs,
  });
  final AgentController agent;
  final String path;

  /// The file system to edit through; null uses the agent's own. FilesScreen passes its fenced LocalFs so a link
  /// out of the folder it is browsing cannot be opened or saved either.
  final AgentFs? fs;

  /// 1-based line to put the cursor on after opening.
  final int? line;

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen>
    with WidgetsBindingObserver {
  final _controller = CodeLineEditingController();
  late final _find = CodeFindController(_controller);
  final _scroll = CodeScrollController();
  final _focus = FocusNode();

  bool _loading = true;
  bool _binary = false;

  /// The bytes are not valid UTF-8: shown read-only, never written back (that would replace them with U+FFFD).
  bool _invalidUtf8 = false;
  bool _readOnly = false;
  bool _dirty = false;
  bool _saving = false;
  bool _canUndo = false;
  bool _canRedo = false;
  String? _error;
  String _saved = '';

  /// The file started with a UTF-8 BOM; saving puts it back.
  bool _bom = false;

  /// The file used CRLF line endings. The editor normalizes to LF, so the
  /// comparison baseline is normalized too — otherwise every CRLF file
  /// looked modified on open — and saving converts back, so the file's
  /// endings survive an edit.
  bool _crlf = false;
  int _size = 0;

  /// The file's bytes as last read or written here. The agent (or a
  /// background run) may write the same file while it is open; saving then
  /// used to overwrite its changes silently. Saving now compares the disk
  /// with this first.
  List<int>? _diskBytes;

  /// The modification time of those bytes, given to the next write so the file system itself refuses the save if the
  /// agent wrote the file between the check above and the write (the comparison alone is a TOCTOU window).
  DateTime? _diskModified;

  /// True when [_diskBytes] holds only the first [_headBytes] of a file too large to edit (read-only).
  bool _headOnly = false;

  String get _name => widget.path.split('/').last;
  String get _ext =>
      _name.contains('.') ? _name.split('.').last.toLowerCase() : '';
  bool get _previewable => const {'html', 'htm', 'svg'}.contains(_ext);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  /// Back from another app or screen: an unedited buffer quietly follows the disk.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_dirty && !_loading && !_binary) {
      _reloadIfChanged();
    }
  }

  /// This phone's files, or the server's (server_agent.md, phase 5); a caller that fences the browse passes its own.
  AgentFs get _fs => widget.fs ?? widget.agent.fs;

  Future<bool> _changedOnDisk() async {
    // A file over the editable limit was only read as a head; comparing stat facts avoids loading the whole file again
    // just to see whether it changed.
    if (_headOnly) {
      try {
        final s = await _fs.stat(widget.path);
        if (!s.exists) return false;
        return s.size != _size ||
            (s.modified != null && _diskModified != null && s.modified!.millisecondsSinceEpoch != _diskModified!.millisecondsSinceEpoch);
      } on FileSystemException {
        return false;
      } on AgentError catch (e) {
        if (e.code == 'ENOENT') return false;
        rethrow;
      }
    }
    final known = _diskBytes;
    if (known == null) return false;
    try {
      final now = await _fs.read(widget.path);
      if (now.length != known.length) return true;
      for (var i = 0; i < now.length; i++) {
        if (now[i] != known[i]) return true;
      }
      return false;
    } on FileSystemException {
      // Deleted or moved away: saving recreates it, which is what the user asked for.
      return false;
    } on AgentError catch (e) {
      // The same on a server.
      if (e.code == 'ENOENT') return false;
      rethrow;
    }
  }

  Future<void> _reloadIfChanged() async {
    if (await _changedOnDisk() && mounted) await _reload();
  }

  Future<void> _reload() async {
    if (!mounted) return;
    _controller.removeListener(_onChanged);
    setState(() {
      _loading = true;
      _dirty = false;
    });
    await _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.removeListener(_onChanged);
    _find.dispose();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    _binary = false;
    _invalidUtf8 = false;
    _bom = false;
    _readOnly = false;
    _headOnly = false;
    _error = null;
    try {
      // Find out how big it is before reading: a huge file must never be loaded whole.
      final stat = await _fs.stat(widget.path);
      if (!mounted) return;
      if (stat.exists && stat.size > _fs.maxReadBytes) {
        throw AgentError(
          '$_name is too large to open (${_formatSize(stat.size)}).',
          code: 'too_large',
        );
      }
      final tooLarge = stat.exists && stat.size > _maxEditableBytes;
      final bytes = tooLarge
          ? await _fs.readHead(widget.path, _headBytes)
          : await _fs.read(widget.path);
      if (!mounted) return;
      _size = stat.exists ? stat.size : bytes.length;
      _diskBytes = bytes;
      _headOnly = tooLarge;
      _diskModified = stat.exists ? stat.modified : null;
      if (looksBinaryContent(bytes)) {
        setState(() {
          _binary = true;
          _loading = false;
        });
        return;
      }
      _readOnly = tooLarge;
      final String text;
      if (!tooLarge && !isValidUtf8(bytes)) {
        // Not UTF-8: show what can be read, but a save would rewrite it lossily. Read-only, no BOM handling.
        _invalidUtf8 = true;
        _readOnly = true;
        text = decodeLenient(bytes);
      } else {
        // The head of a too-large file may end mid-character; it is read-only either way.
        text = tooLarge ? decodeLenient(bytes) : utf8.decode(bytes);
      }
      // Dart's UTF-8 decoder drops a leading BOM, so remember it from the bytes and put it back on save.
      _bom =
          bytes.length >= 3 &&
          bytes[0] == 0xEF &&
          bytes[1] == 0xBB &&
          bytes[2] == 0xBF;
      _crlf = text.contains('\r\n');
      // Match the editor's own normalization (it splits on \n after
      // collapsing \r\n and \r), or the file is dirty before any edit.
      _saved = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
      _controller.value = CodeLineEditingValue(
        codeLines: CodeLines.fromText(text),
      );
      _controller.clearHistory();
      _controller.addListener(_onChanged);
      setState(() => _loading = false);
      _jumpToLine();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = friendlyError(e);
        _loading = false;
      });
    }
  }

  void _jumpToLine() {
    final line = widget.line;
    if (line == null || line < 1) return;
    final index = (line - 1).clamp(0, _controller.lineCount - 1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _controller.selection = CodeLineSelection.collapsed(
        index: index,
        offset: 0,
      );
      _controller.makeCursorCenterIfInvisible();
    });
  }

  void _onChanged() {
    // The editor also notifies while it is being built (CodeEditor.initState, e.g. when it comes back after a
    // reload); the state is updated after that frame then.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onChanged();
      });
      return;
    }
    final dirty = _controller.text != _saved;
    final canUndo = _controller.canUndo;
    final canRedo = _controller.canRedo;
    if (dirty != _dirty || canUndo != _canUndo || canRedo != _canRedo) {
      setState(() {
        _dirty = dirty;
        _canUndo = canUndo;
        _canRedo = canRedo;
      });
    }
  }

  Future<bool> _save() async {
    if (_readOnly || _saving) return false;
    final bool changed;
    try {
      changed = await _changedOnDisk();
    } catch (e) {
      // The server cannot be reached: nothing is written, the edits stay.
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(friendlyError(e))));
      }
      return false;
    }
    if (changed) {
      if (!mounted) return false;
      final choice = await _confirmOverwrite();
      if (choice == 'reload') {
        await _reload();
        return false;
      }
      if (choice != 'overwrite') return false;
    }
    if (!mounted) return false;
    setState(() => _saving = true);
    try {
      final text = _controller.text;
      final body = utf8.encode(_crlf ? text.replaceAll('\n', '\r\n') : text);
      final bytes = _bom ? <int>[0xEF, 0xBB, 0xBF, ...body] : body;
      final stat = await _write(Uint8List.fromList(bytes), overwrite: changed);
      if (stat == null) return false;
      _diskBytes = bytes;
      _diskModified = stat.modified;
      _saved = text;
      if (!mounted) return true;
      setState(() {
        _dirty = false;
        _saving = false;
      });
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(tr('Saved')), duration: Duration(seconds: 1)),
        );
      return true;
    } catch (e) {
      if (!mounted) return false;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(friendlyError(e))));
      return false;
    }
  }

  /// Writes [bytes] only while the file is still the one that was read. [overwrite] is set once the user chose to
  /// replace the agent's changes. If the file changes between [_changedOnDisk] and this write, the file system refuses
  /// it ([FsConflictException]) and the user is asked again instead of the agent's write being lost silently.
  Future<FsStat?> _write(Uint8List bytes, {required bool overwrite}) async {
    if (overwrite) return _fs.write(widget.path, bytes);
    try {
      return await _fs.write(widget.path, bytes, expectModified: _diskModified);
    } on FsConflictException {
      if (!mounted) return null;
      // Deleted (or moved away) rather than changed: saving recreates it, as it always has (the edits are what the
      // user asked to keep). A file that is still there but changed asks instead of replacing the agent's write.
      if (!await _fs.exists(widget.path)) return _fs.write(widget.path, bytes);
      setState(() => _saving = false);
      final choice = await _confirmOverwrite();
      if (choice == 'reload') {
        await _reload();
        return null;
      }
      if (choice != 'overwrite' || !mounted) return null;
      setState(() => _saving = true);
      return _fs.write(widget.path, bytes);
    }
  }

  /// The file changed on disk since it was opened (usually the agent wrote it). Both ways out lose something (Reload my
  /// edits, Overwrite the other changes), so both are red, and my edits can be copied first.
  Future<String?> _confirmOverwrite() {
    var copied = false;
    return showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          // On a server "disk" would read as this phone's.
          title: Text(
            _fs.isLocal
                ? tr('File changed on disk')
                : tr('File changed on the server'),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr(
                  '{name} was changed outside the editor, probably by the agent. Overwrite replaces those changes with yours; Reload drops your edits and shows the new file.',
                ).replaceAll('{name}', _name),
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                style: TextButton.styleFrom(padding: EdgeInsets.zero),
                icon: Icon(
                  copied ? LucideIcons.check : LucideIcons.copy,
                  size: 16,
                ),
                label: Text(copied ? tr('Copied') : tr('Copy my edits')),
                onPressed: () async {
                  await Clipboard.setData(
                    ClipboardData(text: _controller.text),
                  );
                  setDialog(() => copied = true);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('Cancel')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'reload'),
              style: TextButton.styleFrom(
                foregroundColor: context.palette.danger,
              ),
              child: Text(tr('Reload')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'overwrite'),
              style: TextButton.styleFrom(
                foregroundColor: context.palette.danger,
              ),
              child: Text(tr('Overwrite')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmLeave() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Unsaved changes')),
        content: Text('${tr('Save changes before leaving?')} ($_name)'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'discard'),
            style: TextButton.styleFrom(
              foregroundColor: context.palette.danger,
            ),
            child: Text(tr('Discard')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'save'),
            child: Text(tr('Save')),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'save' && !await _save()) return;
    if (!mounted) return;
    setState(() => _dirty = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
  }

  void _toggleFind() {
    if (_find.value == null) {
      _find.findMode();
    } else {
      _find.close();
    }
  }

  /// The text as it stands in the editor (saved or not), with its pictures and styles from next to the file: on this
  /// phone by path, on a server through the server.
  void _preview() => openTextPreview(
    context,
    widget.agent,
    fs: _fs,
    title: _name,
    path: widget.path,
    source: () => _controller.text,
  );

  Future<void> _copyAll() async {
    await Clipboard.setData(ClipboardData(text: _controller.text));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(tr('Copied'))));
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final ready = !_loading && !_binary && _error == null;
    // Five icons plus the back button need about 300 dp of chrome; the name needs ~83 dp at 1x, growing with the
    // text scale. Below that the less-used actions move into the menu instead of squeezing the title.
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final roomy = MediaQuery.sizeOf(context).width >= 300 + 83 * scale;
    // Back closes the find bar first, then asks about unsaved changes, then leaves.
    return ValueListenableBuilder<CodeFindValue?>(
      valueListenable: _find,
      builder: (context, find, child) => PopScope(
        canPop: !_dirty && find == null,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          if (_find.value != null) {
            _find.close();
          } else {
            _confirmLeave();
          }
        },
        child: child!,
      ),
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyS, control: true): () {
            if (_dirty) _save();
          },
          const SingleActivator(LogicalKeyboardKey.keyF, control: true):
              _toggleFind,
        },
        child: Scaffold(
          backgroundColor: p.bg,
          appBar: AppBar(
            titleSpacing: 0,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        _name,
                        overflow: TextOverflow.ellipsis,
                        style: t.titleMedium?.copyWith(fontFamily: mono),
                      ),
                    ),
                    if (_dirty) ...[
                      const SizedBox(width: 6),
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: p.accent,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ],
                    if (_readOnly) ...[
                      const SizedBox(width: 6),
                      Icon(LucideIcons.lock, size: 13, color: p.muted),
                    ],
                  ],
                ),
                Text(
                  _location,
                  overflow: TextOverflow.ellipsis,
                  style: t.labelSmall?.copyWith(
                    fontFamily: mono,
                    color: p.muted,
                  ),
                ),
              ],
            ),
            actions: [
              if (ready && !_readOnly && roomy) ...[
                IconButton(
                  tooltip: tr('Undo'),
                  icon: const Icon(LucideIcons.undo2, size: 20),
                  onPressed: _canUndo ? _controller.undo : null,
                ),
                IconButton(
                  tooltip: tr('Redo'),
                  icon: const Icon(LucideIcons.redo2, size: 20),
                  onPressed: _canRedo ? _controller.redo : null,
                ),
              ],
              if (ready && roomy)
                IconButton(
                  tooltip: tr('Find'),
                  icon: const Icon(LucideIcons.search, size: 20),
                  onPressed: _toggleFind,
                ),
              if (ready && !_readOnly)
                IconButton(
                  tooltip: tr('Save'),
                  icon: _saving
                      ? const BusySpinner(size: 18)
                      : Icon(
                          LucideIcons.save,
                          size: 20,
                          color: _dirty ? p.accent : null,
                        ),
                  onPressed: _dirty && !_saving ? _save : null,
                ),
              if (ready)
                PopupMenuButton<String>(
                  icon: const Icon(LucideIcons.ellipsisVertical, size: 20),
                  onSelected: (v) {
                    if (v == 'undo') _controller.undo();
                    if (v == 'redo') _controller.redo();
                    if (v == 'find') _toggleFind();
                    if (v == 'preview') _preview();
                    if (v == 'copy') _copyAll();
                  },
                  itemBuilder: (_) => [
                    if (!roomy && !_readOnly) ...[
                      PopupMenuItem(
                        value: 'undo',
                        enabled: _canUndo,
                        child: Text(tr('Undo')),
                      ),
                      PopupMenuItem(
                        value: 'redo',
                        enabled: _canRedo,
                        child: Text(tr('Redo')),
                      ),
                    ],
                    if (!roomy)
                      PopupMenuItem(value: 'find', child: Text(tr('Find'))),
                    if (_previewable)
                      PopupMenuItem(
                        value: 'preview',
                        child: Text(tr('Preview')),
                      ),
                    PopupMenuItem(value: 'copy', child: Text(tr('Copy all'))),
                  ],
                ),
              const SizedBox(width: 4),
            ],
          ),
          body: _body(context),
        ),
      ),
    );
  }

  /// Where the file is, under its name: its folder in the project, or the project itself for a
  /// top-level file (the relative path alone just repeated the name).
  String get _location {
    final rel = _relativePath;
    final slash = rel.lastIndexOf('/');
    if (slash > 0) return rel.substring(0, slash);
    final cwd = widget.agent.cwd;
    return rel == widget.path || cwd.isEmpty ? rel : cwd.split('/').last;
  }

  String get _relativePath {
    final cwd = widget.agent.cwd;
    if (cwd.isNotEmpty && widget.path.startsWith('$cwd/')) {
      return widget.path.substring(cwd.length + 1);
    }
    return widget.path;
  }

  Widget _body(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    if (_loading) return const Center(child: BusySpinner.page());
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _error!,
            textAlign: TextAlign.center,
            style: t.bodyMedium?.copyWith(color: p.danger),
          ),
        ),
      );
    }
    if (_binary) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Illustration('projects', height: 150),
              const SizedBox(height: 16),
              Text(tr('Binary file'), style: t.titleMedium),
              const SizedBox(height: 4),
              Text(
                '${_formatSize(_size)} · ${tr("can't be shown as text")}',
                style: t.bodySmall?.copyWith(color: p.muted),
              ),
            ],
          ),
        ),
      );
    }
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Column(
      children: [
        if (_readOnly)
          Container(
            width: double.infinity,
            color: p.surface,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                Icon(LucideIcons.lock, size: 14, color: p.warning),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _invalidUtf8
                        ? tr(
                            'Not UTF-8 text; opened read-only, saving is disabled.',
                          )
                        : tr('Large file ({size}), opened read-only.')
                              .replaceAll('{size}', _formatSize(_size)),
                    style: t.bodySmall?.copyWith(color: p.muted),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: CodeEditor(
            controller: _controller,
            findController: _find,
            scrollController: _scroll,
            focusNode: _focus,
            autofocus: false,
            readOnly: _readOnly,
            showCursorWhenReadOnly: true,
            wordWrap: false,
            padding: const EdgeInsets.fromLTRB(4, 8, 12, 80),
            style: CodeEditorStyle(
              fontFamily: mono,
              fontSize: 13,
              fontHeight: 1.5,
              textColor: p.text,
              backgroundColor: p.bg,
              cursorColor: p.accent,
              selectionColor: p.accent.withValues(alpha: 0.22),
              highlightColor: p.warning.withValues(alpha: 0.28),
              cursorLineColor: p.surface,
              chunkIndicatorColor: p.faint,
              codeTheme: _highlightTheme(_ext, _name, dark, p),
            ),
            indicatorBuilder: (context, editing, chunk, notifier) => Row(
              children: [
                DefaultCodeLineNumber(
                  controller: editing,
                  notifier: notifier,
                  textStyle: TextStyle(
                    fontFamily: mono,
                    fontSize: 12,
                    height: 1.5 * 13 / 12,
                    color: p.faint,
                  ),
                  focusedTextStyle: TextStyle(
                    fontFamily: mono,
                    fontSize: 12,
                    height: 1.5 * 13 / 12,
                    color: p.text,
                  ),
                ),
                DefaultCodeChunkIndicator(
                  width: 16,
                  controller: chunk,
                  notifier: notifier,
                ),
              ],
            ),
            leadingDivider: Container(width: 1, color: p.border),
            findBuilder: (context, controller, readOnly) => _FindBar(
              controller: controller,
              readOnly: readOnly,
              narrow:
                  MediaQuery.sizeOf(context).width < 500 || MediaQuery.textScalerOf(context).scale(1) >= 1.2,
            ),
            toolbarController: MobileSelectionToolbarController(
              builder: _toolbar,
            ),
          ),
        ),
      ],
    );
  }

  Widget _toolbar({
    required BuildContext context,
    required TextSelectionToolbarAnchors anchors,
    required CodeLineEditingController controller,
    required VoidCallback onDismiss,
    required VoidCallback onRefresh,
  }) {
    final hasSelection = !controller.selection.isCollapsed;
    return TextSelectionToolbar(
      anchorAbove: anchors.primaryAnchor,
      anchorBelow: anchors.secondaryAnchor ?? anchors.primaryAnchor,
      children: [
        if (hasSelection && !_readOnly)
          _toolbarButton('Cut', 0, () {
            controller.cut();
            onDismiss();
          }),
        if (hasSelection)
          _toolbarButton('Copy', 1, () {
            controller.copy();
            onDismiss();
          }),
        if (!_readOnly)
          _toolbarButton('Paste', 2, () {
            controller.paste();
            onDismiss();
          }),
        _toolbarButton('Select all', 3, () {
          controller.selectAll();
          onRefresh();
        }),
      ],
    );
  }

  Widget _toolbarButton(String label, int index, VoidCallback onPressed) {
    return TextSelectionToolbarTextButton(
      padding: TextSelectionToolbarTextButton.getPadding(index, 4),
      onPressed: onPressed,
      child: Text(label),
    );
  }
}

/// Compact find / replace strip docked above the code, styled with the app palette.
class _FindBar extends StatelessWidget implements PreferredSizeWidget {
  const _FindBar({
    required this.controller,
    required this.readOnly,
    required this.narrow,
  });
  final CodeFindController controller;
  final bool readOnly;

  /// A phone narrower than 360 dp: the field and the buttons get a row each, so nothing is squeezed.
  final bool narrow;

  static const _row = 48.0;

  @override
  Size get preferredSize {
    final v = controller.value;
    if (v == null) return Size.zero;
    return Size(
      double.infinity,
      (narrow ? _row * 2 : _row) + (v.replaceMode ? _row : 0) + 1,
    );
  }

  @override
  Widget build(BuildContext context) {
    final v = controller.value;
    if (v == null) return const SizedBox.shrink();
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final result = v.result == null
        ? (v.option.pattern.isEmpty ? '' : '0/0')
        : '${v.result!.index + 1}/${v.result!.matches.length}';
    final replaceToggle = readOnly
        ? const SizedBox(width: 8)
        : _icon(
            v.replaceMode ? LucideIcons.chevronDown : LucideIcons.chevronRight,
            tr('Replace'),
            controller.toggleMode,
            p.muted,
          );
    final findField = _field(
      context,
      controller.findInputController,
      controller.findInputFocusNode,
      tr('Find'),
    );
    final toggles = [
      _toggle(
        context,
        'Aa',
        tr('Match case'),
        v.option.caseSensitive,
        controller.toggleCaseSensitive,
        narrow,
      ),
      _toggle(
        context,
        '.*',
        tr('Regular expression'),
        v.option.regex,
        controller.toggleRegex,
        narrow,
      ),
    ];
    final counter = SizedBox(
      width: 44,
      child: Text(
        result,
        textAlign: TextAlign.center,
        style: t.labelSmall?.copyWith(color: p.muted, fontFamily: mono),
      ),
    );
    final previous = _icon(
      LucideIcons.chevronUp,
      tr('Previous'),
      v.result == null ? null : controller.previousMatch,
      p.text,
    );
    final next = _icon(
      LucideIcons.chevronDown,
      tr('Next'),
      v.result == null ? null : controller.nextMatch,
      p.text,
    );
    final close = _icon(LucideIcons.x, tr('Close'), controller.close, p.text);
    final firstRow = SizedBox(
      height: _row,
      child: Row(
        children: [
          replaceToggle,
          Expanded(child: findField),
          if (!narrow) ...[
            ...toggles,
            counter,
            previous,
            next,
            close,
          ] else
            close,
        ],
      ),
    );
    final buttonsRow = narrow
        ? SizedBox(
            height: _row,
            child: Row(
              children: [
                const SizedBox(width: 12),
                ...toggles,
                const Spacer(),
                counter,
                previous,
                next,
              ],
            ),
          )
        : null;
    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        border: Border(bottom: BorderSide(color: p.border)),
      ),
      child: Column(
        children: [
          firstRow,
          ?buttonsRow,
          if (v.replaceMode)
            SizedBox(
              height: _row,
              child: Row(
                children: [
                  const SizedBox(width: 48),
                  Expanded(
                    child: _field(
                      context,
                      controller.replaceInputController,
                      controller.replaceInputFocusNode,
                      tr('Replace'),
                    ),
                  ),
                  _icon(
                    LucideIcons.replace,
                    tr('Replace'),
                    v.result == null ? null : controller.replaceMatch,
                    p.text,
                  ),
                  _icon(
                    LucideIcons.replaceAll,
                    tr('Replace all'),
                    v.result == null ? null : controller.replaceAllMatches,
                    p.text,
                  ),
                  const SizedBox(width: 4),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _field(
    BuildContext context,
    TextEditingController c,
    FocusNode f,
    String hint,
  ) {
    final p = context.palette;
    return SizedBox(
      height: _row,
      child: TextField(
        controller: c,
        focusNode: f,
        maxLines: 1,
        style: TextStyle(fontFamily: mono, fontSize: 13, color: p.text),
        decoration: InputDecoration(
          hintText: hint,
          isDense: true,
          filled: true,
          fillColor: p.bg,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 9,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(Radii.sm),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );
  }

  Widget _toggle(
    BuildContext context,
    String label,
    String semanticsLabel,
    bool on,
    VoidCallback onTap,
    bool narrow,
  ) {
    final p = context.palette;
    final chip = Container(
      margin: const EdgeInsets.only(left: 4),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: on ? p.accent.withValues(alpha: 0.15) : null,
        borderRadius: BorderRadius.circular(Radii.sm),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontFamily: mono,
          fontSize: 12,
          color: on ? p.accent : p.muted,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
    return Semantics(
      button: true,
      toggled: on,
      focusable: true,
      label: semanticsLabel,
      excludeSemantics: true,
      onTap: onTap,
      child: SizedBox(
        width: 48,
        height: 48,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(Radii.sm),
          child: Center(child: chip),
        ),
      ),
    );
  }

  Widget _icon(
    IconData icon,
    String tooltip,
    VoidCallback? onTap,
    Color color,
  ) {
    return IconButton(
      tooltip: tooltip,
      iconSize: 18,
      color: color,
      onPressed: onTap,
      icon: Icon(icon),
    );
  }
}

String _formatSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

Mode? _languageFor(String ext, String name) {
  switch (name.toLowerCase()) {
    case 'dockerfile':
      return langDockerfile;
    case 'makefile':
    case 'gnumakefile':
      return langMakefile;
  }
  return switch (ext) {
    'dart' => langDart,
    'js' || 'jsx' || 'mjs' || 'cjs' => langJavascript,
    'ts' || 'tsx' || 'mts' || 'cts' => langTypescript,
    'py' || 'pyw' => langPython,
    'json' || 'jsonc' || 'json5' || 'webmanifest' => langJson,
    'html' || 'htm' || 'xml' || 'svg' || 'xhtml' || 'plist' || 'vue' => langXml,
    'css' => langCss,
    'scss' || 'sass' || 'less' => langScss,
    'md' || 'markdown' || 'mdx' => langMarkdown,
    'sh' || 'bash' || 'zsh' || 'fish' => langBash,
    'yaml' || 'yml' => langYaml,
    'kt' || 'kts' => langKotlin,
    'java' => langJava,
    'go' => langGo,
    'rs' => langRust,
    'c' || 'h' => langC,
    'cpp' || 'cc' || 'cxx' || 'hpp' || 'hh' || 'hxx' => langCpp,
    'cs' => langCsharp,
    'sql' => langSql,
    'toml' || 'ini' || 'cfg' || 'conf' || 'env' => langIni,
    'properties' => langProperties,
    'gradle' => langGradle,
    'rb' => langRuby,
    'php' => langPhp,
    'swift' => langSwift,
    'lua' => langLua,
    'ps1' || 'psm1' => langPowershell,
    'diff' || 'patch' => langDiff,
    'mk' => langMakefile,
    _ => null,
  };
}

CodeHighlightTheme? _highlightTheme(
  String ext,
  String name,
  bool dark,
  Palette p,
) {
  final mode = _languageFor(ext, name);
  if (mode == null) return null;
  return CodeHighlightTheme(
    languages: {'code': CodeHighlightThemeMode(mode: mode)},
    theme: dark ? _darkSyntax(p) : _lightSyntax(p),
  );
}

Map<String, TextStyle> _syntax({
  required Color text,
  required Color keyword,
  required Color string,
  required Color number,
  required Color comment,
  required Color title,
  required Color type,
  required Color attr,
  required Color tag,
}) {
  TextStyle c(Color color) => TextStyle(color: color);
  return {
    'root': c(text),
    'keyword': c(keyword),
    'meta-keyword': c(keyword),
    'template-tag': c(keyword),
    'variable.language_': c(keyword),
    'selector-pseudo': c(keyword),
    'deletion': c(keyword),
    'string': c(string),
    'regexp': c(string),
    'meta-string': c(string),
    'template-variable': c(string),
    'addition': c(tag),
    'number': c(number),
    'literal': c(number),
    'symbol': c(number),
    'operator': c(number),
    'meta': c(number),
    'selector-id': c(number),
    'selector-attr': c(number),
    'comment': TextStyle(color: comment, fontStyle: FontStyle.italic),
    'quote': TextStyle(color: comment, fontStyle: FontStyle.italic),
    'doctag': c(keyword),
    'title': c(title),
    'title.function_': c(title),
    'title.class_': c(type),
    'title.class_.inherited__': c(type),
    'function': c(title),
    'selector-class': c(title),
    'section': TextStyle(color: title, fontWeight: FontWeight.w600),
    'type': c(type),
    'built_in': c(type),
    'class': c(type),
    'variable': c(type),
    'bullet': c(type),
    'params': c(text),
    'attr': c(attr),
    'attribute': c(attr),
    'property': c(attr),
    'tag': c(tag),
    'name': c(tag),
    'selector-tag': c(tag),
    'code': c(string),
    'emphasis': TextStyle(color: text, fontStyle: FontStyle.italic),
    'strong': TextStyle(color: text, fontWeight: FontWeight.w700),
    'link': TextStyle(color: attr, decoration: TextDecoration.underline),
  };
}

Map<String, TextStyle> _lightSyntax(Palette p) => _syntax(
  text: p.text,
  keyword: const Color(0xFFCF222E),
  string: const Color(0xFF0A3069),
  number: const Color(0xFF0550AE),
  comment: const Color(0xFF6E7781),
  title: const Color(0xFF8250DF),
  type: const Color(0xFF953800),
  attr: const Color(0xFF0550AE),
  tag: const Color(0xFF116329),
);

Map<String, TextStyle> _darkSyntax(Palette p) => _syntax(
  text: p.text,
  keyword: const Color(0xFFFF7B72),
  string: const Color(0xFFA5D6FF),
  number: const Color(0xFF79C0FF),
  comment: const Color(0xFF8B949E),
  title: const Color(0xFFD2A8FF),
  type: const Color(0xFFFFA657),
  attr: const Color(0xFF79C0FF),
  tag: const Color(0xFF7EE787),
);
