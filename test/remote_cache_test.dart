import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/remote_fs.dart';

/// PERF-11: fetched versions of remote files live under [RemoteFs.phoneCache] forever unless something drops them.
void main() {
  late Directory cache;

  setUp(() {
    cache = Directory.systemTemp.createTempSync('remote_cache_');
  });
  tearDown(() => cache.deleteSync(recursive: true));

  RemoteFs fs({int keep = 48, int bytes = 256 * 1024 * 1024}) => RemoteFs(
    <T>(String type, [Map<String, dynamic> args = const {}]) async => throw UnimplementedError(),
    phoneCache: cache,
    cacheKeep: keep,
    cacheMaxBytes: bytes,
  );

  /// Creates one fetched version, stamped [at] so the prune order is known.
  Future<Directory> version(String key, DateTime at, {int bytes = 1}) async {
    final dir = Directory('${cache.path}/remote/$key')..createSync(recursive: true);
    final file = File('${dir.path}/file.bin')..writeAsBytesSync(List.filled(bytes, 0));
    file.setLastModifiedSync(at);
    return dir;
  }

  test('keeps only the newest versions', () async {
    final root = Directory('${cache.path}/remote')..createSync(recursive: true);
    final start = DateTime(2024);
    final made = [
      for (var i = 0; i < 8; i++) await version('k$i', start.add(Duration(minutes: i))),
    ];

    await fs(keep: 5).pruneCache();

    final left = root.listSync().whereType<Directory>().map((d) => d.path.split('/').last).toSet();
    expect(left, hasLength(5));
    expect(left, contains('k7'), reason: 'the newest stay');
    expect(left, isNot(contains('k0')), reason: 'the oldest are dropped');
    expect(made.first.existsSync(), isFalse);
  });

  test('keeps the cache under its byte budget', () async {
    final root = Directory('${cache.path}/remote')..createSync(recursive: true);
    final start = DateTime(2024);
    for (var i = 0; i < 4; i++) {
      await version('b$i', start.add(Duration(minutes: i)), bytes: 400);
    }

    await fs(bytes: 1000).pruneCache();

    final left = root.listSync().whereType<Directory>().map((d) => d.path.split('/').last).toSet();
    expect(left, contains('b3'), reason: 'the newest stays even at the budget');
    expect(left, isNot(contains('b0')));
  });

  test('an empty or missing cache is left alone', () async {
    await fs().pruneCache();
    await fs().pruneCache();
    expect(cache.existsSync(), isTrue);
  });
}
