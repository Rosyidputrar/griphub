// PERF-02/05/06: tool pictures stay encoded until a card shows them, turn footers are cached per transcript version,
// and a slow history does not hold the boot status at `starting`.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_client.dart';
import 'package:griphub_agent/agent/agent_controller.dart';
import 'package:griphub_agent/agent/models.dart';

import '../support/fake_backend.dart';

void main() {
  group('tool pictures (PERF-02)', () {
    test('contentImageData keeps the base64 and decodes only when a card asks', () {
      final png = Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]);
      final images = contentImageData([
        {'type': 'text', 'text': 'Read image file [image/png]'},
        {'type': 'image', 'data': base64Encode(png), 'mimeType': 'image/png'},
      ]);
      expect(images, hasLength(1));
      expect(images.single.decoded, isNull, reason: 'loading a chat must not decode the picture');
      expect(images.single.bytes, png);
      expect(images.single.decoded, isNotNull, reason: 'decoded once, then cached');
      expect(identical(images.single.bytes, images.single.bytes), isTrue);
    });

    test('broken and oversized pictures are left out before anything is decoded', () {
      final small = base64Encode(Uint8List(12));
      final images = contentImageData([
        {'type': 'image', 'data': '%%%not base64', 'mimeType': 'image/png'},
        {'type': 'image', 'data': small, 'mimeType': 'image/png'},
      ], maxBytes: 8);
      expect(images, isEmpty, reason: '12 decoded bytes is over the 8-byte test limit');
    });
  });

  group('turn footers (PERF-05)', () {
    AssistantEntry reply(String text) => AssistantEntry()
      ..applyMessage({
        'role': 'assistant',
        'content': [
          {'type': 'text', 'text': text},
        ],
        'model': 'test/model',
        'griphubTurnMs': 1200,
      });

    test('the same transcript version reuses the footer map', () {
      final entries = <ChatEntry>[UserEntry('hi'), reply('done')];
      final cache = TurnFooterCache();
      final first = cache.of(entries, busy: false, version: 1);
      expect(first[1]!.text, 'done');
      expect(identical(cache.of(entries, busy: false, version: 1), first), isTrue);
    });

    test('a new version, busy state or transcript recomputes it', () {
      final entries = <ChatEntry>[UserEntry('hi'), reply('done')];
      final cache = TurnFooterCache();
      final first = cache.of(entries, busy: false, version: 1);
      expect(identical(cache.of(entries, busy: false, version: 2), first), isFalse);
      expect(cache.of(entries, busy: true, version: 2), isEmpty);
      final fresh = <ChatEntry>[UserEntry('hi'), reply('other')];
      expect(cache.of(fresh, busy: false, version: 2)[1]!.text, 'other');
    });
  });

  test('boot says ready before a slow history finishes (PERF-06)', () async {
    final backend = FakeBackend();
    final history = Completer<List<dynamic>>();
    backend.onCommand = (c) => switch (c['type']) {
      'hello' || 'state' => {'sessionId': 's', 'sessionFile': 's.jsonl', 'cwd': '/w', 'isStreaming': false},
      'providers' || 'models' || 'prompt_queue' || 'subagent_list' || 'job_list' => const [],
      'messages' => history.future,
      _ => const {},
    };
    final agent = AgentController(AgentClient(backend: backend));
    addTearDown(agent.dispose);

    final booting = agent.boot();
    // The status flips without waiting for `messages`; the boot future itself may still be waiting.
    for (var i = 0; i < 200 && agent.bootStatus.value != BootStatus.ready; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(agent.bootStatus.value, BootStatus.ready);
    expect(history.isCompleted, isFalse);

    history.complete(const []);
    await booting;
  });
}
