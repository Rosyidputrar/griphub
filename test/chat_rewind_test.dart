// ARS-03 phase 16: editing a message and forking before one, one rewind at a time.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_client.dart';
import 'package:griphub_agent/agent/chat_rewind.dart';

void main() {
  late ChatRewind rewind;
  late List<Map<String, dynamic>> calls;
  late Map<String, dynamic> state;
  late int loads;
  late int notifies;
  late bool switching;
  late bool switchAllowed;
  Completer<String>? gate;

  setUp(() {
    calls = [];
    state = const {};
    loads = 0;
    notifies = 0;
    switching = false;
    switchAllowed = true;
    gate = null;
    rewind = ChatRewind(
      call: (type, args) async {
        calls.add({'type': type, ...args});
        return switch (type) {
          'edit_message' => gate == null ? {'text': 'edit me'} : {'text': await gate!.future},
          'fork_session' => {'sessionId': 'forked', 'text': 'fork me'},
          _ => const {},
        };
      },
      switching: () => switching,
      switchTo: (target, go) async {
        calls.add({'type': 'switch', 'target': target});
        if (!switchAllowed) return false;
        await go();
        return true;
      },
      applyState: (value) => state = value,
      loadHistory: () async => loads++,
      notify: () => notifies++,
    );
  });

  test('edit rewinds, reloads history and returns the text', () async {
    expect(await rewind.edit('e1'), 'edit me');
    expect(calls.single, {'type': 'edit_message', 'entryId': 'e1'});
    expect(loads, 1);
    expect(rewind.rewinding, isNull);
    expect(notifies, 2, reason: 'spinner on and off');
  });

  test('fork switches, applies the new chat and returns its text', () async {
    expect(await rewind.fork('e1'), 'fork me');
    expect(calls.first, {'type': 'switch', 'target': 'fork:e1'});
    expect(calls[1], {'type': 'fork_session', 'entryId': 'e1'});
    expect(state['sessionId'], 'forked');
    expect(loads, 1);
  });

  test('a fork the user keeps the turn for is refused with the busy message', () async {
    switchAllowed = false;
    await expectLater(rewind.fork(null), throwsA(isA<AgentError>()));
  });

  test('one rewind at a time', () async {
    gate = Completer<String>();
    final first = rewind.edit('e1');
    await Future<void>.delayed(Duration.zero);
    expect(rewind.rewinding, 'e1');

    await expectLater(rewind.edit('e2'), throwsA(isA<AgentError>()));
    gate!.complete('done');
    expect(await first, 'done');
    expect(rewind.rewinding, isNull);
  });
}
