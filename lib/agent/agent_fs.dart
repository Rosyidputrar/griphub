import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ChangeNotifier;

import 'path_utils.dart';

export 'path_utils.dart' show baseName, joinPath;

/// What a path points at. Symbolic links are resolved: a link to a folder is [dir], a broken link is [missing].
enum FsType { file, dir, missing }

/// One entry of a listed folder.
class FsEntry {
  const FsEntry({
    required this.path,
    required this.type,
    required this.size,
    required this.modified,
    this.isLink = false,
    this.isGit = false,
  });

  final String path;
  final FsType type;
  final int size;
  final DateTime modified;

  /// The entry itself is a symbolic link (its [type] is that of the target).
  final bool isLink;

  /// A folder that contains a `.git` folder. Only filled in when the listing asked for it.
  final bool isGit;

  String get name => baseName(path);
  bool get isDir => type == FsType.dir;
}

class FsStat {
  const FsStat({required this.type, required this.size, required this.modified});

  const FsStat.missing() : type = FsType.missing, size = -1, modified = null;

  final FsType type;
  final int size;
  final DateTime? modified;

  bool get exists => type != FsType.missing;
  bool get isDir => type == FsType.dir;
}

/// The files on the machine the agent works on: the project folders and what is inside them. Adapted from CoderRa's
/// server mode (seseegy/coderra lib/agent/agent_fs.dart); see server_agent.md, phase 5.
///
/// Screens use this instead of `dart:io` so the same code can browse and edit files that live on the phone
/// ([LocalFs]) or on a server ([RemoteFs]). Files that always belong to the phone itself (a photo picked
/// for attaching, the share sheet, app settings) keep using `dart:io`.
///
/// All paths are absolute paths on the agent's machine, with `/` separators.
abstract class AgentFs {
  /// Whether the files are on this phone. Things that only make sense for files the phone itself can open (a web page
  /// finding its images by path) check this.
  bool get isLocal;

  /// Entries directly inside [path], in no particular order. With [detectGit], folders get [FsEntry.isGit].
  Future<List<FsEntry>> list(String path, {bool detectGit = false});

  Future<FsStat> stat(String path);

  /// Whether anything exists at [path] (a broken symbolic link counts as not existing).
  Future<bool> exists(String path);

  Future<Uint8List> read(String path);

  /// The first [length] bytes of [path] (or fewer), without loading the rest: for showing a file too large to open whole.
  Future<Uint8List> readHead(String path, int length);

  /// The largest file [read] will load into memory. [readHead] still works above it.
  int get maxReadBytes;

  /// UTF-8 text; throws if the bytes are not valid UTF-8.
  Future<String> readString(String path);

  /// Replaces the file's contents and returns its new [FsStat]. With [expectModified] (the modification time the
  /// caller last saw), the write is refused with an [FsConflictException] if the file has changed since, or is gone.
  Future<FsStat> write(String path, Uint8List data, {DateTime? expectModified});

  Future<FsStat> writeString(String path, String text, {DateTime? expectModified});

  /// Creates an empty file (and missing parent folders). An existing file is left alone.
  Future<void> createFile(String path);

  /// Creates a folder and any missing parents.
  Future<void> mkdir(String path);

  /// Moves a file or folder. Moving onto a name that already exists is not defined (a [LocalFs] may replace a file,
  /// a [RemoteFs] refuses): check with [exists] first.
  Future<void> rename(String from, String to);

  /// Copies a file, or a whole folder with everything in it. Same rule about an existing [to] as [rename].
  Future<void> copy(String from, String to);

  Future<void> delete(String path, {bool recursive = false});

  /// Puts a file from the phone at [targetPath] on the agent's machine. [onProgress] hears about it as it goes; with
  /// [cancel] the transfer can be stopped (it then throws [Cancelled] and nothing is left at [targetPath]).
  Future<void> upload(String phonePath, String targetPath, {Progress? onProgress, CancelToken? cancel});

  /// A path on the phone that holds the contents of [path], for the share sheet and "save to Downloads".
  /// For [LocalFs] that is [path] itself. Same [onProgress] and [cancel] as [upload].
  Future<String> toPhoneFile(String path, {Progress? onProgress, CancelToken? cancel});
}

/// Progress of a copy between the phone and the agent's machine: bytes done of bytes in all.
typedef Progress = void Function(int done, int total);

/// Lets the user stop a transfer that is under way. Checked between pieces; a stopped transfer throws [Cancelled] and
/// leaves nothing half-finished at the destination.
class CancelToken extends ChangeNotifier {
  bool _cancelled = false;

  bool get cancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    notifyListeners();
  }

  void check() {
    if (_cancelled) throw const Cancelled();
  }
}

class Cancelled implements Exception {
  const Cancelled();

  @override
  String toString() => 'Cancelled';
}

/// A save was refused because the file changed (or disappeared) after it was read.
class FsConflictException implements Exception {
  const FsConflictException(this.path);
  final String path;

  @override
  String toString() => '${baseName(path)} changed since it was opened';
}

/// The agent runs on this phone: plain `dart:io`.
class LocalFs implements AgentFs {
  const LocalFs({this.root});

  /// When set, links may not lead outside this folder: [list] reports them as missing, and every read, write or delete
  /// through one is refused after its target is resolved. Null (the folder picker, attachment viewers) keeps every path
  /// reachable, so the picker can still browse the whole phone.
  final String? root;

  /// Entries a listing returns at most, so one huge folder cannot stall the picker; the host caps its own at
  /// `maxList` (agent/src/fs.ts).
  static const maxEntries = 5000;

  /// How many `stat` calls run at once: enough to hide the syscall latency without opening thousands of handles.
  static const _statConcurrency = 8;

  /// Where [path] really is, following links; null when it does not exist (yet).
  Future<String?> _realPath(String path) async {
    try {
      return await File(path).resolveSymbolicLinks();
    } on FileSystemException {
      // A folder, or a name that does not exist yet.
    }
    try {
      return await Directory(path).resolveSymbolicLinks();
    } on FileSystemException {
      return null;
    }
  }

  /// Where [path] really is when it (or a link along it) does not exist yet: links are followed component by
  /// component, so a link in a parent folder is resolved before joining what follows it (`/proj/dirlink/x`, where
  /// `dirlink -> /sdcard`, is `/sdcard/x`, not `/proj/dirlink/x`), and a chain of dangling links is followed with a
  /// bound. Null when a link loops or cannot be read.
  Future<String?> _resolveFenced(String path) async {
    final real = await _realPath(path);
    if (real != null) return real;
    if (!path.startsWith('/')) return null;
    final queue = path.split('/').where((p) => p.isNotEmpty).toList();
    var resolved = '/';
    var links = 0;
    for (var i = 0; i < queue.length; i++) {
      final part = queue[i];
      if (part == '.') continue;
      if (part == '..') {
        resolved = parentPath(resolved);
        continue;
      }
      final next = resolved == '/' ? '/$part' : '$resolved/$part';
      FileSystemEntityType type;
      try {
        type = await FileSystemEntity.type(next, followLinks: false);
      } on FileSystemException {
        return null;
      }
      if (type == FileSystemEntityType.link) {
        if (++links > 40) return null;
        String target;
        try {
          target = await Link(next).target();
        } on FileSystemException {
          return null;
        }
        if (target.startsWith('/')) resolved = '/';
        final targetParts = target.split('/').where((p) => p.isNotEmpty).toList();
        queue.insertAll(i + 1, targetParts);
        continue;
      }
      resolved = next;
    }
    return resolved;
  }

  /// Whether [path] is inside [root] once links are resolved. A name about to be created is judged by its nearest
  /// existing parent, so a write cannot be aimed through a link that leads out.
  Future<bool> _insideRoot(String path) async {
    final fence = root;
    if (fence == null) return true;
    final realRoot = await _realPath(fence);
    if (realRoot == null) return false;
    final target = await _resolveFenced(path);
    if (target == null) return false;
    return target == realRoot || realRoot == '/' || target.startsWith('$realRoot/');
  }

  Future<void> _fence(String path) async {
    if (!await _insideRoot(path)) {
      throw FileSystemException('That path is outside this folder', path, const OSError('Operation not permitted', 1));
    }
  }

  @override
  bool get isLocal => true;

  @override
  Future<List<FsEntry>> list(String path, {bool detectGit = false}) async {
    await _fence(path);
    // Collect first, then stat in a bounded batch: one `await` per entry in a single stream serialises every syscall,
    // which is slow for big folders.
    final entities = <FileSystemEntity>[];
    await for (final e in Directory(path).list(followLinks: false)) {
      entities.add(e);
      if (entities.length >= maxEntries) break;
    }
    final out = List<FsEntry?>.filled(entities.length, null);
    var next = 0;
    Future<void> worker() async {
      while (true) {
        final i = next++;
        if (i >= entities.length) return;
        final e = entities[i];
        try {
          if (e is Link && !await _insideRoot(e.path)) {
            // The link points somewhere the fence does not allow: show the name, never the target's type or size.
            out[i] = FsEntry(
              path: e.path,
              type: FsType.missing,
              size: -1,
              modified: DateTime.fromMillisecondsSinceEpoch(0),
              isLink: true,
            );
            continue;
          }
          // stat() follows links, so a link to a folder lists as a folder.
          final stat = await e.stat();
          final type = switch (stat.type) {
            FileSystemEntityType.directory => FsType.dir,
            FileSystemEntityType.notFound => FsType.missing,
            _ => FsType.file,
          };
          final isDir = type == FsType.dir;
          out[i] = FsEntry(
            path: e.path,
            type: type,
            size: stat.size,
            modified: stat.modified,
            isLink: e is Link,
            isGit: detectGit && isDir && await Directory('${e.path}/.git').exists(),
          );
        } catch (_) {
          // Gone between the listing and the stat (or unreadable): show it as missing, not as an empty folder.
          out[i] = FsEntry(
            path: e.path,
            type: FsType.missing,
            size: -1,
            modified: DateTime.fromMillisecondsSinceEpoch(0),
            isLink: e is Link,
          );
        }
      }
    }

    await Future.wait([for (var i = 0; i < _statConcurrency; i++) worker()]);
    return [for (final e in out) ?e];
  }

  @override
  Future<FsStat> stat(String path) async {
    if (!await _insideRoot(path)) return const FsStat.missing();
    final s = await FileStat.stat(path);
    return switch (s.type) {
      FileSystemEntityType.notFound => const FsStat.missing(),
      FileSystemEntityType.directory => FsStat(type: FsType.dir, size: s.size, modified: s.modified),
      _ => FsStat(type: FsType.file, size: s.size, modified: s.modified),
    };
  }

  @override
  Future<bool> exists(String path) async =>
      await _insideRoot(path) && await FileSystemEntity.type(path) != FileSystemEntityType.notFound;

  @override
  Future<Uint8List> read(String path) async {
    await _fence(path);
    return File(path).readAsBytes();
  }

  /// Only the start of the file is opened, so a huge file is not loaded into memory.
  @override
  Future<Uint8List> readHead(String path, int length) async {
    if (length <= 0) return Uint8List(0);
    await _fence(path);
    final file = await File(path).open();
    try {
      return await file.read(length);
    } finally {
      await file.close();
    }
  }

  /// The phone's memory is the limit; the editor applies its own, much smaller, editable-size rule.
  @override
  int get maxReadBytes => 1 << 62;

  @override
  Future<String> readString(String path) async {
    await _fence(path);
    return File(path).readAsString();
  }

  /// Modification times are compared to the millisecond, the precision the server side reports too.
  Future<void> _checkUnchanged(String path, DateTime? expected) async {
    if (expected == null) return;
    final s = await stat(path);
    if (!s.exists || s.modified!.millisecondsSinceEpoch != expected.millisecondsSinceEpoch) {
      throw FsConflictException(path);
    }
  }

  @override
  Future<FsStat> write(String path, Uint8List data, {DateTime? expectModified}) async {
    await _fence(path);
    await _checkUnchanged(path, expectModified);
    await File(path).writeAsBytes(data);
    return stat(path);
  }

  @override
  Future<FsStat> writeString(String path, String text, {DateTime? expectModified}) async {
    await _fence(path);
    await _checkUnchanged(path, expectModified);
    await File(path).writeAsString(text);
    return stat(path);
  }

  @override
  Future<void> createFile(String path) async {
    await _fence(path);
    await File(path).create(recursive: true);
  }

  @override
  Future<void> mkdir(String path) async {
    await _fence(path);
    await Directory(path).create(recursive: true);
  }

  /// Throws (EEXIST) instead of replacing a name that exists. The check is repeated here, next to the rename, rather
  /// than trusted from the screen that called it; a name created in the gap still loses, as rename(2) replaces it.
  @override
  Future<void> rename(String from, String to) async {
    await _fence(from);
    await _fence(to);
    if (await FileSystemEntity.type(to, followLinks: false) != FileSystemEntityType.notFound) {
      throw FileSystemException('Something with that name already exists', to, const OSError('File exists', 17));
    }
    if (await FileSystemEntity.isDirectory(from)) {
      await Directory(from).rename(to);
    } else {
      await File(from).rename(to);
    }
  }

  @override
  Future<void> copy(String from, String to) async {
    await _fence(from);
    await _fence(to);
    if (await FileSystemEntity.type(to, followLinks: false) != FileSystemEntityType.notFound) {
      throw FileSystemException('Something with that name already exists', to, const OSError('File exists', 17));
    }
    if (await FileSystemEntity.isDirectory(from)) {
      await _copyDir(Directory(from), Directory(to));
    } else {
      await File(from).copy(to);
    }
  }

  Future<void> _copyDir(Directory from, Directory to) async {
    await to.create(recursive: true);
    await for (final child in from.list(followLinks: false)) {
      final dest = joinPath(to.path, baseName(child.path));
      if (child is Directory) {
        await _copyDir(child, Directory(dest));
      } else if (child is File) {
        await child.copy(dest);
      } else if (child is Link) {
        await Link(dest).create(await child.target());
      }
    }
  }

  @override
  Future<void> delete(String path, {bool recursive = false}) async {
    await _fence(path);
    if (await FileSystemEntity.isDirectory(path)) {
      await Directory(path).delete(recursive: recursive);
    } else {
      await File(path).delete();
    }
  }

  @override
  Future<void> upload(String phonePath, String targetPath, {Progress? onProgress, CancelToken? cancel}) async {
    cancel?.check();
    await _fence(targetPath);
    final total = await File(phonePath).length();
    await File(phonePath).copy(targetPath);
    onProgress?.call(total, total);
  }

  @override
  Future<String> toPhoneFile(String path, {Progress? onProgress, CancelToken? cancel}) async {
    cancel?.check();
    await _fence(path);
    if (!await File(path).exists()) throw PathNotFoundException(path, const OSError('Not a file'));
    return path;
  }
}

/// UTF-8 decoding that never throws, for showing files that may not be clean text. Never use this for bytes that may be
/// written back: the replacement characters make the file lossy.
String decodeLenient(List<int> bytes) => utf8.decode(bytes, allowMalformed: true);

/// Whether [bytes] decode as UTF-8 without any replacement (strict). A UTF-8 BOM is fine: it decodes as U+FEFF.
bool isValidUtf8(List<int> bytes) {
  try {
    utf8.decode(bytes);
    return true;
  } on FormatException {
    return false;
  }
}

/// A name from a picker or a draft as a single path segment safe to join under a folder: the last segment of either
/// separator, with control characters (NUL included) rejected. Null when nothing usable is left, or when it is `.` or
/// `..`, so a target built from it can never leave the folder it is joined to.
String? safeFileName(String? raw) {
  if (raw == null) return null;
  final slash = raw.replaceAll('\\', '/');
  final name = slash.substring(slash.lastIndexOf('/') + 1).trim();
  if (name.isEmpty || name == '.' || name == '..') return null;
  if (name.codeUnits.any((c) => c < 0x20 || c == 0x7f)) return null;
  return name;
}

/// Everything before the last segment; `/` for a top-level path.
String parentPath(String path) {
  final trimmed = path.length > 1 && path.endsWith('/') ? path.substring(0, path.length - 1) : path;
  final i = trimmed.lastIndexOf('/');
  if (i < 0) return '.';
  if (i == 0) return '/';
  return trimmed.substring(0, i);
}
