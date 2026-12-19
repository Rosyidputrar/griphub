import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/remote_fs.dart';

/// RemoteFs's readHead without a server: one bounded fs_read, never the whole file.
void main() {
  late Directory cache;
  setUp(() => cache = Directory.systemTemp.createTempSync('remote_head_'));
  tearDown(() => cache.deleteSync(recursive: true));

  test('readHead asks for at most one chunk and returns its bytes', () async {
    final calls = <String>[];
    Future<T> call<T>(String type, [Map<String, dynamic> args = const {}]) async {
      calls.add('$type:${args['offset']}:${args['length']}');
      return <String, Object?>{
        'path': args['path'],
        'offset': args['offset'],
        'length': args['length'],
        'data': base64Encode([1, 2, 3]),
        'eof': false,
        'size': 10 * 1024 * 1024,
        'mtime': 0,
      } as T;
    }

    final fs = RemoteFs(call, phoneCache: cache, chunkSize: 1024);
    expect(await fs.readHead('/big.bin', 8192), Uint8List.fromList([1, 2, 3]));
    expect(calls, ['fs_read:0:1024'], reason: 'one chunk, never the 10 MB file');
    expect(fs.maxReadBytes, 64 * 1024 * 1024);

    calls.clear();
    expect(await fs.readHead('/big.bin', 0), isEmpty);
    expect(calls, isEmpty, reason: 'nothing to read');
  });
}
