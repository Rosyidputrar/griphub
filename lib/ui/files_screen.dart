import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../agent/agent_controller.dart';
import '../agent/agent_fs.dart';
import 'db_screen.dart';
import 'editor_screen.dart';
import 'errors.dart';
import 'illustration.dart';
import 'kit.dart';
import 'predictive_back.dart';
import 'preview_open.dart';
import 'search_screen.dart';
import 'i18n.dart';
import 'theme.dart';
import 'transfer_dialog.dart';

const _imageExts = {'png', 'jpg', 'jpeg', 'gif', 'webp'};
const _htmlExts = {'html', 'htm', 'svg'};
const _dbExts = {'db', 'sqlite', 'sqlite3'};
const _codeExts = {
  'dart',
  'js',
  'jsx',
  'mjs',
  'cjs',
  'ts',
  'tsx',
  'py',
  'kt',
  'kts',
  'java',
  'go',
  'rs',
  'c',
  'h',
  'cpp',
  'cc',
  'hpp', //
  'cs', 'rb', 'php', 'swift', 'lua', 'sh', 'bash', 'zsh', 'ps1', 'css', 'scss', 'sass', 'less', 'html', 'htm', 'xml',
  'vue', 'svelte', 'sql', 'gradle', 'r', 'scala', 'ex', 'exs', 'zig', 'nim',
};
const _configExts = {'yaml', 'yml', 'toml', 'ini', 'cfg', 'conf', 'env', 'properties', 'lock'};
const _archiveExts = {'zip', 'tar', 'gz', 'tgz', 'bz2', 'xz', '7z', 'rar', 'apk', 'jar', 'aar'};
const _videoExts = {'mp4', 'mkv', 'webm', 'mov', 'avi'};
const _audioExts = {'mp3', 'wav', 'ogg', 'flac', 'm4a', 'aac'};
const _sheetExts = {'csv', 'tsv', 'xlsx', 'xls'};

String _baseName(String path) {
  final trimmed = path.endsWith('/') && path.length > 1 ? path.substring(0, path.length - 1) : path;
  return trimmed.substring(trimmed.lastIndexOf('/') + 1);
}

String _dirName(String path) {
  final i = path.lastIndexOf('/');
  if (i <= 0) return '/';
  return path.substring(0, i);
}

String _extOf(String name) {
  final i = name.lastIndexOf('.');
  return i <= 0 ? '' : name.substring(i + 1).toLowerCase();
}

String _join(String dir, String name) => dir.endsWith('/') ? '$dir$name' : '$dir/$name';

String _formatSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}

String _formatTime(DateTime t) => formatAgo(t);

IconData _iconFor(String name, bool isDir) {
  if (isDir) return LucideIcons.folder;
  final lower = name.toLowerCase();
  final ext = _extOf(name);
  if (lower == 'dockerfile' || lower == 'makefile') return LucideIcons.fileCog;
  if (_imageExts.contains(ext) || ext == 'svg' || ext == 'ico' || ext == 'bmp') return LucideIcons.fileImage;
  if (_dbExts.contains(ext)) return LucideIcons.database;
  if (ext == 'json' || ext == 'jsonc') return LucideIcons.fileJson;
  if (ext == 'md' || ext == 'txt' || ext == 'rst' || ext == 'log' || ext == 'pdf') return LucideIcons.fileText;
  if (_codeExts.contains(ext)) return LucideIcons.fileCode;
  if (_configExts.contains(ext) || lower.startsWith('.')) return LucideIcons.fileCog;
  if (_archiveExts.contains(ext)) return LucideIcons.fileArchive;
  if (_videoExts.contains(ext)) return LucideIcons.fileVideo;
  if (_audioExts.contains(ext)) return LucideIcons.fileAudio;
  if (_sheetExts.contains(ext)) return LucideIcons.fileSpreadsheet;
  return LucideIcons.file;
}

/// One listed directory entry with its stat, captured once per refresh so sorting and rendering stay cheap.
typedef _Entry = FsEntry;

/// How a folder's entries are ordered.
enum FileSort { name, recent, largest, type }

/// What kind of file an entry is, for the filter chips.
enum FileKind { folder, code, image, document, data, archive, media, other }

FileKind fileKind(FsEntry e) {
  if (e.isDir) return FileKind.folder;
  final ext = _extOf(e.name);
  if (_imageExts.contains(ext) || const {'svg', 'ico', 'bmp'}.contains(ext)) return FileKind.image;
  if (_codeExts.contains(ext) || _configExts.contains(ext) || ext == 'json' || ext == 'jsonc') return FileKind.code;
  if (const {'md', 'txt', 'rst', 'log', 'pdf', 'doc', 'docx', 'rtf', 'odt'}.contains(ext)) return FileKind.document;
  if (_dbExts.contains(ext) || _sheetExts.contains(ext) || const {'parquet', 'ndjson', 'jsonl'}.contains(ext)) {
    return FileKind.data;
  }
  if (_archiveExts.contains(ext)) return FileKind.archive;
  if (_videoExts.contains(ext) || _audioExts.contains(ext)) return FileKind.media;
  return FileKind.other;
}

/// [entries] in [sort]'s order: names A to Z, the most recently edited first, the largest first, or by type
/// (extension) then name. [foldersFirst] keeps folders above files whatever the order; ties go by name.
List<FsEntry> sortEntries(List<FsEntry> entries, FileSort sort, {bool foldersFirst = true}) {
  int byName(FsEntry a, FsEntry b) => a.name.toLowerCase().compareTo(b.name.toLowerCase());
  final out = [...entries];
  out.sort((a, b) {
    if (foldersFirst && a.isDir != b.isDir) return a.isDir ? -1 : 1;
    final c = switch (sort) {
      FileSort.name => 0,
      FileSort.recent => b.modified.compareTo(a.modified),
      // A folder's own size says nothing about what is in it: folders go after files, by name.
      FileSort.largest => a.isDir != b.isDir ? (a.isDir ? 1 : -1) : (a.isDir ? 0 : b.size.compareTo(a.size)),
      FileSort.type => _extOf(a.name).compareTo(_extOf(b.name)),
    };
    return c != 0 ? c : byName(a, b);
  });
  return out;
}

/// Browses the project on disk so the user can look at, open and tidy files without asking the agent.
class FilesScreen extends StatefulWidget {
  const FilesScreen({super.key, required this.agent, this.root});
  final AgentController agent;

  /// Top of the tree; defaults to the current project folder.
  final String? root;

  @override
  State<FilesScreen> createState() => _FilesScreenState();
}

class _FilesScreenState extends State<FilesScreen> with BusyActions {
  late final String _root = _normalize(widget.root ?? widget.agent.cwd);
  late String _dir = _root;
  List<_Entry> _entries = [];
  bool _loading = true;
  bool _showHidden = false;
  String? _error;

  /// The order and the kind shown, kept while the app runs: the order stays as chosen from folder to folder, the kind
  /// goes back to everything in a new folder.
  static FileSort _sort = FileSort.name;
  static bool _foldersFirst = true;
  FileKind? _kind;

  /// Counts listings, so one that comes back after the user moved on (a slow folder, a slow server) is dropped instead
  /// of showing the old folder's entries under the new folder's title.
  int _listing = 0;

  AgentController get agent => widget.agent;

  /// This phone's files, or the server's (server_agent.md, phase 5). The phone's own browse is fenced to the folder
  /// this screen started in: a link that leads out of it is not listed, read or followed (SEC-10). Without that fence
  /// the folder picker still reaches every folder.
  AgentFs get fs {
    final mine = agent.fs;
    // Only the real phone file access is fenced; a fake or custom AgentFs (golden tests, a subclass with its own
    // list) is used as it is, so wrapping never drops the behaviour it was given for.
    if (mine.runtimeType == LocalFs && mine is LocalFs && mine.root == null && _root.isNotEmpty) {
      return LocalFs(root: _root);
    }
    return mine;
  }

  static String _normalize(String p) => p.length > 1 && p.endsWith('/') ? p.substring(0, p.length - 1) : p;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final dir = _dir;
    final listing = ++_listing;
    if (!_loading) setState(() => _loading = true);
    try {
      final items = await fs.list(dir);
      if (!mounted || listing != _listing) return;
      setState(() {
        _entries = items;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || listing != _listing) return;
      setState(() {
        _entries = [];
        _error = friendlyError(e);
        _loading = false;
      });
    }
  }

  /// Opens [dir]. The old folder's entries go at once: until the new listing arrives there is nothing to act on.
  void _go(String dir) {
    if (busy()) return;
    setState(() {
      _dir = _normalize(dir);
      _entries = [];
      _error = null;
      _loading = true;
      _kind = null;
    });
    _load();
  }

  bool get _atRoot => _dir == _root;

  void _snack(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _open(_Entry e) async {
    if (e.isDir) return _go(e.path);
    final ext = _extOf(e.name);
    final nav = Navigator.of(context);
    if (_imageExts.contains(ext)) {
      await nav.push(
        MaterialPageRoute(
          builder: (_) => _ImageViewer(fs: fs, path: e.path),
        ),
      );
    } else if (_dbExts.contains(ext)) {
      await nav.push(
        MaterialPageRoute(
          builder: (_) => DbScreen(agent: agent, path: e.path),
        ),
      );
    } else if (_htmlExts.contains(ext)) {
      await _openHtml(e);
    } else {
      await nav.push(
        MaterialPageRoute(
          builder: (_) => EditorScreen(agent: agent, path: e.path, fs: fs),
        ),
      );
    }
    if (mounted) _load();
  }

  Future<void> _openHtml(_Entry e) async {
    final choice = await showAppSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(LucideIcons.eye),
              title: Text(tr('Preview')),
              onTap: () => Navigator.pop(ctx, 'preview'),
            ),
            ListTile(
              leading: const Icon(LucideIcons.pencil),
              title: Text(tr('Edit')),
              onTap: () => Navigator.pop(ctx, 'edit'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'preview') {
      await openFilePreview(context, agent, title: e.name, path: e.path, fs: fs);
    } else {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => EditorScreen(agent: agent, path: e.path, fs: fs),
        ),
      );
    }
  }

  Future<String?> _prompt({required String title, String initial = '', required String action}) {
    final controller = TextEditingController(text: initial);
    final dot = initial.lastIndexOf('.');
    controller.selection = TextSelection(baseOffset: 0, extentOffset: dot > 0 ? dot : initial.length);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: const TextStyle(fontFamily: mono),
          decoration: InputDecoration(hintText: tr('name')),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Cancel'))),
          TextButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: Text(action)),
        ],
      ),
    );
  }

  String? _validName(String? name) {
    if (name == null || name.isEmpty) return null;
    if (name == '.' || name == '..' || name.contains('/') || name.contains('\\') || name.contains('\u0000')) {
      _snack(tr('Invalid name'));
      return null;
    }
    return name;
  }

  Future<void> _newFile() async {
    final name = _validName(await _prompt(title: tr('New file'), action: tr('Create')));
    if (name == null) return;
    final path = _join(_dir, name);
    try {
      final created = await runBusy(path, () async {
        if (await fs.exists(path)) return false;
        await fs.createFile(path);
        await _load();
        return true;
      });
      if (created == false) return _snack(tr('{name} already exists').replaceAll('{name}', name));
      if (created == null || !mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => EditorScreen(agent: agent, path: path, fs: fs),
        ),
      );
      if (mounted) _load();
    } catch (e) {
      _snack(friendlyError(e));
    }
  }

  Future<void> _newFolder() async {
    final name = _validName(await _prompt(title: tr('New folder'), action: tr('Create')));
    if (name == null) return;
    final path = _join(_dir, name);
    try {
      final created = await runBusy(path, () async {
        if (await fs.exists(path)) return false;
        await fs.mkdir(path);
        await _load();
        return true;
      });
      if (created == false) _snack(tr('{name} already exists').replaceAll('{name}', name));
    } catch (e) {
      _snack(friendlyError(e));
    }
  }

  Future<void> _rename(_Entry e) async {
    final name = _validName(await _prompt(title: tr('Rename'), initial: e.name, action: tr('Rename')));
    if (name == null || name == e.name) return;
    final target = _join(_dirName(e.path), name);
    try {
      final renamed = await runBusy(e.path, () async {
        if (await fs.exists(target)) return false;
        await fs.rename(e.path, target);
        await _load();
        return true;
      });
      if (renamed == false) _snack(tr('{name} already exists').replaceAll('{name}', name));
    } catch (err) {
      _snack(friendlyError(err));
    }
  }

  Future<void> _duplicate(_Entry e) async {
    final dir = _dirName(e.path);
    final ext = e.isDir ? '' : _extOf(e.name);
    final stem = ext.isEmpty ? e.name : e.name.substring(0, e.name.length - ext.length - 1);
    String candidate(int n) => '$stem copy${n > 1 ? ' $n' : ''}${ext.isEmpty ? '' : '.$ext'}';
    try {
      await runBusy(e.path, () async {
        var n = 1;
        while (await fs.exists(_join(dir, candidate(n)))) {
          n++;
        }
        await fs.copy(e.path, _join(dir, candidate(n)));
        await _load();
      });
    } catch (err) {
      _snack(friendlyError(err));
    }
  }

  Future<void> _delete(_Entry e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(e.isDir ? tr('Delete folder?') : tr('Delete file?')),
        content: Text(
          tr(e.isDir ? '"{name}" and everything inside it will be deleted.' : '"{name}" will be deleted.')
              .replaceAll('{name}', e.name),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: context.palette.danger),
            child: Text(tr('Delete')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await runBusy(e.path, () async {
        await fs.delete(e.path, recursive: e.isDir);
        await _load();
      });
    } catch (err) {
      _snack(friendlyError(err));
    }
  }

  Future<void> _copyPath(_Entry e) async {
    await Clipboard.setData(ClipboardData(text: e.path));
    if (mounted) _snack(tr('Path copied'));
  }

  Future<void> _entryAction(_Entry e, String action) async {
    // One change at a time, and only to what this folder lists now: a menu opened on an entry of a folder the user has
    // since left must not rename or delete it.
    if (busy() || _dirName(e.path) != _dir) return;
    switch (action) {
      case 'open':
        await _open(e);
      case 'edit':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => EditorScreen(agent: agent, path: e.path, fs: fs),
          ),
        );
      case 'rename':
        await _rename(e);
      case 'duplicate':
        await _duplicate(e);
      case 'delete':
        await _delete(e);
      case 'copy':
        await _copyPath(e);
      case 'share':
        final local = await _fetch(e);
        if (local != null) await agent.client.shareFile(local);
      case 'download':
        final local = await _fetch(e);
        if (local == null) return;
        try {
          _snack('${tr('Saved to')} ${await agent.client.saveToDownloads(local)}');
        } catch (err) {
          _snack(friendlyError(err));
        }
    }
  }

  /// The file on this phone: itself, or (with a server agent) a copy fetched with a progress dialog. Null if stopped.
  Future<String?> _fetch(_Entry e) => runTransfer<String>(
    context,
    connection: widget.agent.client.connection,
    title: '${tr('Downloading')} ${e.name}',
    show: !fs.isLocal,
    task: (h) => fs.toPhoneFile(e.path, onProgress: h.onProgress, cancel: h.cancel),
  );

  /// Copies files picked from the phone into the folder being viewed. Only the file's own name may become a target:
  /// a picker that hands over `../` (or an absolute path) must not write outside [_dir] (SEC-04).
  Future<void> _import() async {
    final picked = await FilePicker.pickFiles();
    var count = 0;
    for (final f in picked) {
      if (f.path == null) continue;
      final name = safeFileName(f.name);
      if (name == null) continue; // no usable name left: skip it rather than aim it somewhere else
      var target = _join(_dir, name);
      if (parentPath(target) != _dir) continue; // belt and braces: the name is one segment and joins under _dir
      if (await fs.exists(target)) {
        final dot = name.lastIndexOf('.');
        final stem = dot > 0 ? name.substring(0, dot) : name;
        final ext = dot > 0 ? name.substring(dot) : '';
        var n = 2;
        while (await fs.exists(target)) {
          target = _join(_dir, '$stem ($n)$ext');
          n++;
        }
      }
      if (!mounted) return;
      final ok = await runTransfer<bool>(
        context,
        connection: widget.agent.client.connection,
        title: '${tr('Uploading')} ${f.name}',
        show: !fs.isLocal,
        task: (h) async {
          await fs.upload(f.path!, target, onProgress: h.onProgress, cancel: h.cancel);
          return true;
        },
      );
      if (ok != true) break; // stopped, or failed (already said so): the rest would only fail the same way
      count++;
    }
    if (count == 0) return;
    _snack(count == 1 ? tr('Imported 1 file') : tr('Imported {n} files').replaceAll('{n}', '$count'));
    await _load();
  }

  Future<void> _showEntrySheet(_Entry e) async {
    if (busy()) return;
    final p = context.palette;
    final action = await showAppSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Row(
                children: [
                  Icon(_iconFor(e.name, e.isDir), size: 18, color: p.muted),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      e.name,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(ctx).textTheme.titleSmall?.copyWith(fontFamily: mono),
                    ),
                  ),
                ],
              ),
            ),
            ..._menuItems(e).map(
              (m) => ListTile(
                leading: Icon(m.$3, color: m.$1 == 'delete' ? p.danger : null),
                title: Text(m.$2, style: m.$1 == 'delete' ? TextStyle(color: p.danger) : null),
                onTap: () => Navigator.pop(ctx, m.$1),
              ),
            ),
          ],
        ),
      ),
    );
    if (action != null && mounted) await _entryAction(e, action);
  }

  /// `Duplicate` has no entry in i18n's table yet (and this screen isn't the place to add one), so it keeps its own
  /// Indonesian word instead of falling back to English.
  String get _duplicateLabel => Appearance.instance.language == 'id' ? 'Duplikat' : 'Duplicate';

  List<(String, String, IconData)> _menuItems(_Entry e) => [
    if (!e.isDir && _htmlExts.contains(_extOf(e.name))) ('edit', tr('Edit'), LucideIcons.pencil),
    ('rename', tr('Rename'), LucideIcons.textCursorInput),
    ('duplicate', _duplicateLabel, LucideIcons.copyPlus),
    ('copy', tr('Copy path'), LucideIcons.copy),
    if (!e.isDir) ('share', tr('Share'), LucideIcons.share2),
    if (!e.isDir) ('download', tr('Save to Downloads'), LucideIcons.download),
    ('delete', tr('Delete'), LucideIcons.trash2),
  ];

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _atRoot,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _go(_dirName(_dir));
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_atRoot ? tr('Files') : _baseName(_dir)),
          actions: [
            IconButton(
              tooltip: tr('Search'),
              icon: const Icon(LucideIcons.search, size: 20),
              onPressed: () =>
                  Navigator.of(context).push(
                    MaterialPageRoute(settings: SmoothPageTransitions.nested, builder: (_) => SearchScreen(agent: agent)),
                  ),
            ),
            IconButton(
              tooltip: tr(_showHidden ? 'Hide hidden files' : 'Show hidden files'),
              icon: Icon(_showHidden ? LucideIcons.eye : LucideIcons.eyeOff, size: 20),
              onPressed: () => setState(() => _showHidden = !_showHidden),
            ),
            PopupMenuButton<String>(
              icon: const Icon(LucideIcons.plus, size: 22),
              tooltip: tr('New'),
              enabled: !busy(),
              onSelected: (v) => switch (v) {
                'file' => _newFile(),
                'folder' => _newFolder(),
                _ => _import(),
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'file',
                  child: ListTile(
                    leading: Icon(LucideIcons.filePlus2),
                    title: Text(tr('New file')),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
                PopupMenuItem(
                  value: 'folder',
                  child: ListTile(
                    leading: Icon(LucideIcons.folderPlus),
                    title: Text(tr('New folder')),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
                PopupMenuItem(
                  value: 'import',
                  child: ListTile(
                    leading: Icon(LucideIcons.upload),
                    title: Text(tr('Import from phone')),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              ],
            ),
            const SizedBox(width: 4),
          ],
        ),
        body: ContentWidth(child: Column(
          children: [
            _Breadcrumbs(root: _root, dir: _dir, onTap: _go),
            if (_entries.isNotEmpty) _sortBar(context),
            // A reload after a change, or a change on its way: the list stays, the bar says it is not final yet.
            BusyBar(busy: busy() || (_loading && _entries.isNotEmpty)),
            Expanded(child: _list(context)),
          ],
        )),
      ),
    );
  }

  Widget _list(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    if (_loading && _entries.isEmpty && _error == null) return const Center(child: BusySpinner.page());
    final shown = _showHidden ? _entries : _entries.where((e) => !e.name.startsWith('.')).toList();
    final hiddenCount = _entries.length - shown.length;
    final kind = _kinds(shown).contains(_kind) ? _kind : null;
    final visible = sortEntries(
      kind == null ? shown : shown.where((e) => fileKind(e) == kind).toList(),
      _sort,
      foldersFirst: _foldersFirst,
    );
    Widget child;
    if (_error != null) {
      child = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(24),
        children: [
          const SizedBox(height: 60),
          Icon(LucideIcons.folderX, size: 40, color: p.faint),
          const SizedBox(height: 12),
          Text(tr("Can't open this folder"), textAlign: TextAlign.center, style: t.titleMedium),
          const SizedBox(height: 4),
          Text(
            _error!,
            textAlign: TextAlign.center,
            style: t.bodySmall?.copyWith(color: p.muted),
          ),
        ],
      );
    } else if (visible.isEmpty) {
      child = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(24),
        children: [
          const SizedBox(height: 40),
          const Illustration('projects', height: 150),
          const SizedBox(height: 16),
          Text(tr('This folder is empty'), textAlign: TextAlign.center, style: t.titleMedium),
          const SizedBox(height: 4),
          Text(
            hiddenCount > 0
                ? tr('{n} hidden items — tap the eye to show them.').replaceAll('{n}', '$hiddenCount')
                : tr('Create a file or folder with the + button.'),
            textAlign: TextAlign.center,
            style: t.bodySmall?.copyWith(color: p.muted),
          ),
        ],
      );
    } else {
      child = ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 40),
        itemCount: visible.length,
        itemBuilder: (context, i) => _tile(context, visible[i]),
      );
    }
    return RefreshIndicator(onRefresh: _load, child: child);
  }

  /// The kinds among [entries], in a fixed order: only those get a chip, so no filter ever shows an empty folder.
  List<FileKind> _kinds(List<_Entry> entries) {
    final present = {for (final e in entries) fileKind(e)};
    return [for (final k in FileKind.values) if (present.contains(k)) k];
  }

  static String _sortLabel(FileSort s) => switch (s) {
    FileSort.name => tr('Name'),
    FileSort.recent => tr('Recently edited'),
    FileSort.largest => tr('Largest'),
    FileSort.type => tr('Type'),
  };

  static IconData _sortIcon(FileSort s) => switch (s) {
    FileSort.name => LucideIcons.arrowDownAZ,
    FileSort.recent => LucideIcons.clock,
    FileSort.largest => LucideIcons.arrowDownWideNarrow,
    FileSort.type => LucideIcons.shapes,
  };

  static String _kindLabel(FileKind k) => switch (k) {
    FileKind.folder => tr('Folders'),
    FileKind.code => tr('Code'),
    FileKind.image => tr('Images'),
    FileKind.document => tr('Documents'),
    FileKind.data => tr('Data'),
    FileKind.archive => tr('Archives'),
    FileKind.media => tr('Media'),
    FileKind.other => tr('Other'),
  };

  /// The order (a menu, with "Folders first") and the kinds in this folder as chips, on one row that scrolls sideways.
  Widget _sortBar(BuildContext context) {
    final p = context.palette;
    final shown = _showHidden ? _entries : _entries.where((e) => !e.name.startsWith('.')).toList();
    final kinds = _kinds(shown);
    final kind = kinds.contains(_kind) ? _kind : null;
    Widget chip(String label, bool on, VoidCallback onTap) => Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ChoiceChip(
        label: Text(label),
        selected: on,
        onSelected: (_) => onTap(),
        labelStyle: TextStyle(color: on ? p.inverse : p.text, fontSize: 12.5, fontWeight: FontWeight.w500),
        visualDensity: VisualDensity.compact,
      ),
    );
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [
          PopupMenuButton<Object>(
            tooltip: tr('Sort by'),
            onSelected: (v) => setState(() {
              if (v is FileSort) _sort = v;
              if (v == 'folders') _foldersFirst = !_foldersFirst;
            }),
            itemBuilder: (_) => [
              for (final s in FileSort.values)
                CheckedPopupMenuItem<Object>(value: s, checked: _sort == s, child: Text(_sortLabel(s))),
              const PopupMenuDivider(),
              CheckedPopupMenuItem<Object>(value: 'folders', checked: _foldersFirst, child: Text(tr('Folders first'))),
            ],
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(Radii.pill)),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(_sortIcon(_sort), size: 15, color: p.text),
                    const SizedBox(width: 6),
                    Text(_sortLabel(_sort), style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: p.text)),
                    const SizedBox(width: 2),
                    Icon(LucideIcons.chevronDown, size: 14, color: p.muted),
                  ],
                ),
              ),
            ),
          ),
          // One kind alone needs no filter.
          if (kinds.length > 1) ...[
            const SizedBox(width: 8),
            chip(tr('All'), kind == null, () => setState(() => _kind = null)),
            for (final k in kinds) chip(_kindLabel(k), kind == k, () => setState(() => _kind = kind == k ? null : k)),
          ],
        ],
      ),
    );
  }

  Widget _tile(BuildContext context, _Entry e) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final ext = _extOf(e.name);
    final hidden = e.name.startsWith('.');
    final Color tint;
    if (e.isDir) {
      tint = p.accent;
    } else if (_dbExts.contains(ext)) {
      tint = p.success;
    } else if (_imageExts.contains(ext) || ext == 'svg') {
      tint = p.warning;
    } else if (_codeExts.contains(ext) || ext == 'json') {
      tint = p.accentAlt;
    } else {
      tint = p.muted;
    }
    final meta = [if (!e.isDir) _formatSize(e.size), _formatTime(e.modified)].join(' · ');
    return InkWell(
      borderRadius: BorderRadius.circular(Radii.md),
      onTap: busy() ? null : () => _open(e),
      onLongPress: busy() ? null : () => _showEntrySheet(e),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 0, 8),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(color: tint.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(Radii.md)),
              child: Icon(_iconFor(e.name, e.isDir), size: 18, color: tint),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Opacity(
                opacity: hidden ? 0.6 : 1,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      e.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
                    ),
                    const SizedBox(height: 2),
                    Text(meta, style: t.bodySmall?.copyWith(color: p.muted)),
                  ],
                ),
              ),
            ),
            if (busy(e.path))
              const Padding(padding: EdgeInsets.all(16), child: BusySpinner())
            else
              PopupMenuButton<String>(
                icon: Icon(LucideIcons.ellipsisVertical, size: 18, color: p.muted),
                enabled: !busy(),
                onSelected: (a) => _entryAction(e, a),
                itemBuilder: (_) => [
                  for (final m in _menuItems(e))
                    PopupMenuItem(
                      value: m.$1,
                      child: Text(m.$2, style: m.$1 == 'delete' ? TextStyle(color: p.danger) : null),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// Tappable path segments from the root down to the current folder; tapping one jumps up to it.
class _Breadcrumbs extends StatefulWidget {
  const _Breadcrumbs({required this.root, required this.dir, required this.onTap});
  final String root;
  final String dir;
  final ValueChanged<String> onTap;

  @override
  State<_Breadcrumbs> createState() => _BreadcrumbsState();
}

class _BreadcrumbsState extends State<_Breadcrumbs> {
  final _scroll = ScrollController();

  @override
  void didUpdateWidget(_Breadcrumbs old) {
    super.didUpdateWidget(old);
    if (old.dir != widget.dir) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final crumbs = <(String, String)>[(_baseName(widget.root).isEmpty ? '/' : _baseName(widget.root), widget.root)];
    if (widget.dir != widget.root && widget.dir.startsWith(widget.root)) {
      var acc = widget.root;
      for (final part in widget.dir.substring(widget.root.length).split('/').where((s) => s.isNotEmpty)) {
        acc = _join(acc, part);
        crumbs.add((part, acc));
      }
    }
    return Container(
      height: 40,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(Radii.md)),
      child: ListView.separated(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        itemCount: crumbs.length,
        separatorBuilder: (_, _) => Icon(LucideIcons.chevronRight, size: 14, color: p.faint),
        itemBuilder: (context, i) {
          final last = i == crumbs.length - 1;
          return InkWell(
            borderRadius: BorderRadius.circular(Radii.sm),
            onTap: last ? null : () => widget.onTap(crumbs[i].$2),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (i == 0) ...[Icon(LucideIcons.folderRoot, size: 14, color: p.muted), const SizedBox(width: 5)],
                  Text(
                    crumbs[i].$1,
                    style: t.labelMedium?.copyWith(
                      fontFamily: mono,
                      color: last ? p.text : p.muted,
                      fontWeight: last ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Full-screen pinch-zoom viewer for an image file, read through [fs] (this phone's or the server's).
class _ImageViewer extends StatefulWidget {
  const _ImageViewer({required this.fs, required this.path});
  final AgentFs fs;
  final String path;

  @override
  State<_ImageViewer> createState() => _ImageViewerState();
}

class _ImageViewerState extends State<_ImageViewer> {
  late final Future<Uint8List> _bytes = widget.fs.read(widget.path);

  String get path => widget.path;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final cantDisplay = Text(tr("Can't display this image"), style: TextStyle(color: p.faint));
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        // The bar is black in both themes, so its status icons must be light (the theme's dark icons were invisible).
        systemOverlayStyle: SystemUiOverlayStyle.light,
        title: Text(
          _baseName(path),
          style: const TextStyle(fontFamily: mono, fontSize: 15, color: Colors.white),
        ),
        actions: [
          IconButton(
            tooltip: tr('Copy path'),
            icon: const Icon(LucideIcons.copy, size: 20),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: path));
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Path copied'))));
            },
          ),
        ],
      ),
      body: InteractiveViewer(
        minScale: 0.5,
        maxScale: 8,
        child: Center(
          child: FutureBuilder<Uint8List>(
            future: _bytes,
            builder: (context, snap) {
              if (snap.hasError) return cantDisplay;
              final bytes = snap.data;
              if (bytes == null) return const BusySpinner.page();
              return Image.memory(bytes, errorBuilder: (_, e, _) => cantDisplay);
            },
          ),
        ),
      ),
    );
  }
}
