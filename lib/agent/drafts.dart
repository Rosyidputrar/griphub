import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A file attached to a draft.
typedef DraftFile = ({String path, String name, String? mime});

/// Unsent chat input (text and attachments), kept per chat so it survives leaving the chat or the app being
/// closed. Stored next to the appearance settings (ui.json). Attached files are copied into the app's own storage,
/// because pickers hand out cache files Android may clear.
class Drafts {
  Drafts._();
  static final instance = Drafts._();

  /// The app's files directory: set from the platform when the agent starts (AgentClient.start); tests point it
  /// elsewhere. The default only matters before that.
  static String root = '/data/data/id.griphub.agent/files';
  static const _max = 50;

  /// The largest drafts file kept on disk. A draft that no longer fits is the oldest one: the same order [_max] drops
  /// them in, so a huge paste cannot make every later save rewrite megabytes.
  static const _maxSavedChars = 512 * 1024;

  /// Files being written in the background (a paste): readers wait for the write instead of seeing a half file.
  static final _pendingWrites = <String, Future<void>>{};

  File get _file => File('$root/drafts.json');
  Directory get _filesDir => Directory('$root/draft-files');

  /// chat -> {"text": ..., "files": [{"path", "name", "mime"}]}
  Map<String, Map<String, dynamic>>? _drafts;
  Timer? _saveTimer;

  /// Bumped on every attachment change per chat, so a slow copy can't bring back files removed meanwhile.
  final _generation = <String, int>{};

  Map<String, Map<String, dynamic>> get _all {
    if (_drafts != null) return _drafts!;
    final drafts = <String, Map<String, dynamic>>{};
    var corrupt = false;
    try {
      final raw = jsonDecode(_file.readAsStringSync()) as Map;
      raw.forEach((chat, value) {
        // Older drafts were plain strings.
        drafts[chat as String] = value is String ? {'text': value} : (value as Map).cast<String, dynamic>();
      });
    } catch (_) {
      // A file that is there but cannot be read (a half-written one, a disk fault) is not the same as no drafts:
      // keep it aside and leave the attachment copies alone instead of pruning everything it named. Even an empty
      // file is a failed write here: drafts are saved as at least "{}", never as zero bytes.
      try {
        corrupt = _file.existsSync();
      } catch (_) {}
    }
    _drafts = drafts;
    if (corrupt) {
      _quarantine();
    } else {
      _prune();
    }
    return drafts;
  }

  /// Moves the unreadable file out of the way of the next save, so its bytes (and the names of its attachments) can
  /// still be looked at later; the empty in-memory state never silently replaces it.
  void _quarantine() {
    try {
      _file.renameSync('${_file.path}.corrupt-${DateTime.now().millisecondsSinceEpoch}');
    } catch (_) {}
  }

  String get(String? chat) => chat == null ? '' : _all[chat]?['text'] as String? ?? '';

  /// The draft's attachments that still exist.
  List<DraftFile> files(String? chat) {
    if (chat == null) return const [];
    return [
      for (final f in (_all[chat]?['files'] as List? ?? const []).cast<Map>())
        if (File(f['path'] as String).existsSync())
          (path: f['path'] as String, name: f['name'] as String, mime: f['mime'] as String?),
    ];
  }

  /// Moves the draft (text and attachments) kept under [from] to [to], unless [to] already has one of its own: a chat
  /// that waited read-only for the agent (a new chat, a share) keeps what it was given once it really starts.
  void move(String? from, String? to) {
    if (from == null || to == null || from == to) return;
    final drafts = _all;
    final entry = drafts[from];
    if (entry == null) return;
    drafts.remove(from);
    final target = drafts[to];
    final targetEmpty = target == null ||
        ((target['text'] as String? ?? '').trim().isEmpty && (target['files'] as List? ?? const []).isEmpty);
    if (targetEmpty) drafts[to] = entry;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), flush);
  }

  /// Saves shortly after typing stops.
  void set(String? chat, String text) {
    if (chat == null) return;
    _update(chat, text: text);
  }

  /// Keeps copies of [files] for the draft; an empty list drops them.
  Future<void> setFiles(String? chat, List<DraftFile> files) async {
    if (chat == null) return;
    final generation = (_generation[chat] ?? 0) + 1;
    _generation[chat] = generation;
    final kept = <Map<String, dynamic>>[];
    for (final f in files) {
      // A paste is written in the background: copy it only once it is complete.
      await awaitWrite(f.path);
      var path = f.path;
      if (!path.startsWith(_filesDir.path)) {
        try {
          _filesDir.createSync(recursive: true);
          final copy = '${_filesDir.path}/${DateTime.now().microsecondsSinceEpoch}_${f.name}';
          await File(path).copy(copy);
          path = copy;
        } catch (_) {
          // Unreadable already: keep the original path; it stays usable for as long as it exists.
        }
      }
      kept.add({'path': path, 'name': f.name, 'mime': f.mime});
    }
    if (_generation[chat] != generation) return;
    _update(chat, files: kept);
  }

  void _update(String chat, {String? text, List<Map<String, dynamic>>? files}) {
    final drafts = _all;
    final entry = Map<String, dynamic>.of(drafts[chat] ?? const {});
    if (text != null) entry['text'] = text;
    if (files != null) entry['files'] = files;
    final empty = (entry['text'] as String? ?? '').trim().isEmpty && (entry['files'] as List? ?? const []).isEmpty;
    if (empty) {
      if (drafts.remove(chat) == null) return;
    } else {
      // Re-insert so the newest drafts sit at the end and the oldest are dropped first.
      drafts
        ..remove(chat)
        ..[chat] = entry;
      while (drafts.length > _max) {
        drafts.remove(drafts.keys.first);
      }
    }
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), flush);
  }

  /// Saves shortly after typing stops. The write itself is off the UI thread; callers may await it (tests do).
  Future<void> flush() {
    _saveTimer?.cancel();
    _saveTimer = null;
    final text = _encodeForDisk();
    return _writes = _writes.then((_) => _write(text));
  }

  Future<void> _writes = Future<void>.value();

  Future<void> _write(String text) async {
    final target = _file;
    final tmp = File('${target.path}.tmp');
    try {
      await target.parent.create(recursive: true);
      // Write beside the real file and rename: a reader (or the next app start) sees the old drafts or the new ones,
      // never a truncated file that parses as empty and makes _prune delete every attachment.
      await tmp.writeAsString(text, flush: true);
      await tmp.rename(target.path);
    } catch (_) {
      // Storage unavailable: drafts stay in memory (and a leftover .tmp is harmless).
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
    }
  }

  /// JSON for the disk, under [_maxSavedChars]. A draft too long on its own has its text cut (never its attachments);
  /// then the oldest drafts are dropped while it is still over. The newest draft is always kept: dropping every draft
  /// for one huge one used to write `{}`, and the next start's [_prune] then deleted every attachment copy.
  String _encodeForDisk() {
    final all = _all;
    var text = jsonEncode(all);
    if (text.length <= _maxSavedChars) return text;
    final entries = [for (final e in all.entries) MapEntry(e.key, _fitted(e.value, _maxSavedChars ~/ 2))];
    text = jsonEncode(Map.fromEntries(entries));
    while (text.length > _maxSavedChars && entries.length > 1) {
      entries.removeAt(0);
      text = jsonEncode(Map.fromEntries(entries));
    }
    return text;
  }

  /// [entry] with its text cut until its JSON is at most [budget] characters (the copy in memory keeps all of it).
  static Map<String, dynamic> _fitted(Map<String, dynamic> entry, int budget) {
    var size = jsonEncode(entry).length;
    if (size <= budget) return entry;
    final full = entry['text'] as String? ?? '';
    var keep = full.length;
    final fitted = Map<String, dynamic>.of(entry);
    while (size > budget && keep > 0) {
      // Escapes can make the JSON longer than the text, so cut by the excess and check again.
      keep = (keep - (size - budget)).clamp(0, keep - 1);
      // Never end on half of a surrogate pair (an emoji cut in two).
      if (keep > 0 && (full.codeUnitAt(keep - 1) & 0xFC00) == 0xD800) keep--;
      fitted['text'] = full.substring(0, keep);
      size = jsonEncode(fitted).length;
    }
    return fitted;
  }

  /// Registers a file that is being written off the UI thread (ui/chat_extras.dart pastes).
  static void trackWrite(String path, Future<void> done) {
    _pendingWrites[path] = done;
    unawaited(done.then((_) {}, onError: (Object _) {}).whenComplete(() {
      if (identical(_pendingWrites[path], done)) _pendingWrites.remove(path);
    }));
  }

  /// Waits for a [trackWrite] write of [path], if one is still under way.
  static Future<void> awaitWrite(String path) async {
    final pending = _pendingWrites[path];
    if (pending == null) return;
    try {
      await pending;
    } catch (_) {
      // A failed paste write leaves no usable file; the caller's own existence check decides what to do.
    }
  }

  /// Deletes copies no draft refers to any more. Runs once, when drafts first load (app start), never right after
  /// a send: the message being sent may still be reading them.
  void _prune() {
    final used = {
      for (final d in _drafts!.values)
        for (final f in (d['files'] as List? ?? const []).cast<Map>()) f['path'] as String,
    };
    try {
      if (!_filesDir.existsSync()) return;
      for (final f in _filesDir.listSync().whereType<File>()) {
        if (!used.contains(f.path)) f.deleteSync();
      }
    } catch (_) {}
  }
}
