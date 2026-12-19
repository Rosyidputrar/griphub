// ARS-03 phase 9: the switch guard, read-only view and session commands without a controller.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/session_navigator.dart';

void main() {
  late SessionNavigator nav;
  late List<Map<String, dynamic>> calls;
  late Map<String, dynamic> state;
  late int resets;
  late int loads;
  late int aborts;
  late String? session;
  late String? file;
  late bool isBusy;
  late int notifies;
  late List<String> moved;
  late Duration timeout;
  late int refreshed;
  late int retries;
  late Map<String, dynamic> deleteReply;
  late Map<String, dynamic> projectReply;
  late Map<String, dynamic> checkReply;

  setUp(() {
    calls = [];
    state = const {};
    resets = 0;
    loads = 0;
    aborts = 0;
    session = 's1';
    file = 'a.jsonl';
    isBusy = false;
    notifies = 0;
    moved = [];
    timeout = const Duration(milliseconds: 100);
    refreshed = 0;
    retries = 0;
    deleteReply = {'deleted': 2, 'sessionId': 's1'};
    projectReply = {'deletedChats': 3, 'sessionId': 's1'};
    checkReply = const {};
    nav = SessionNavigator(
      call: (type, args) async {
        calls.add({'type': type, ...args});
        return switch (type) {
          'new_session' || 'open_session' => {'sessionId': 's2', 'sessionFile': 'b.jsonl'},
          'session_read' => {'sessionId': 'b', 'sessionName': 'B', 'messages': const []},
          'delete_sessions' => deleteReply,
          'delete_project' => projectReply,
          'project_delete_check' => checkReply,
          'sessions' => [
            {'path': 'old.jsonl', 'modified': 1, 'name': 'Old'},
            {'path': 'new.jsonl', 'modified': 2, 'name': 'New'},
          ],
          _ => <String, dynamic>{},
        };
      },
      sessionId: () => session,
      sessionFile: () => file,
      chatTitle: () => 'The chat',
      busy: () => isBusy,
      notify: () => notifies++,
      applyState: (s) {
        state = s;
        session = s['sessionId'] as String? ?? session;
      },
      resetTranscript: () => resets++,
      loadHistory: () async => loads++,
      abort: () async => aborts++,
      retry: () async => retries++,
      moveDraft: (from, to) => moved.add('$from->$to'),
      refreshProjects: () async => refreshed++,
      setSessionName: (name) => session = 'named:$name',
      stopTimeout: () => timeout,
      unlockDelay: Duration.zero,
    );
    addTearDown(nav.dispose);
  });

  test('newSession when idle sends the payload, applies state and resets the transcript', () async {
    expect(await nav.newSession(dir: '/p'), isTrue);
    expect(calls.single, {'type': 'new_session', 'cwd': '/p'});
    expect(state['sessionId'], 's2');
    expect(resets, 1);
    expect(loads, 0);
    expect(nav.viewing, isNull);
    expect(nav.switchingTo, isNull);
    expect(notifies, greaterThan(0));
  });

  test('newSession while the agent works only shows a read-only new chat', () async {
    isBusy = true;
    expect(await nav.newSession(chat: true), isTrue);
    expect(calls, isEmpty);
    expect(nav.viewing?.isNew, isTrue);
    expect(nav.viewing?.newChatMode, isTrue);
    expect(nav.sendLocked, isTrue);
  });

  test('opening a chat while busy loads it read-only; leaving goes back without switching', () async {
    isBusy = true;
    expect(await nav.openSession('b.jsonl'), isTrue);
    expect(calls.single, {'type': 'session_read', 'path': 'b.jsonl'});
    expect(nav.viewing?.path, 'b.jsonl');
    expect(nav.viewing?.loaded, isTrue);
    expect(nav.sendLocked, isTrue);
    expect(loads, 0);

    nav.leaveView();
    expect(nav.viewing, isNull);
    expect(nav.sendLocked, isFalse);
  });

  test('opening a chat when idle switches, applies state and loads its history', () async {
    nav.finishedUnseen.add('b.jsonl');
    expect(await nav.openSession('b.jsonl'), isTrue);
    expect(calls.single, {'type': 'open_session', 'path': 'b.jsonl'});
    expect(state['sessionId'], 's2');
    expect(loads, 1);
    expect(nav.finishedUnseen, isEmpty);
    expect(nav.viewing, isNull);
  });

  test('a busy switch needs a yes and a stop; no yes keeps the turn', () async {
    isBusy = true;
    expect(await nav.readyToSwitch(), isFalse);
    expect(aborts, 0);

    nav.confirmStopToSwitch = () async {
      isBusy = false;
      return true;
    };
    expect(await nav.readyToSwitch(), isTrue);
    expect(aborts, 1);
    expect(nav.stoppingToSwitch, isFalse);
  });

  test('a turn that does not stop in time says so and keeps the switch undone', () async {
    isBusy = true;
    final problems = <String>[];
    nav.switchProblems.stream.listen(problems.add);
    nav.confirmStopToSwitch = () async => true;
    timeout = Duration.zero;

    expect(await nav.readyToSwitch(), isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(problems, ['The agent did not stop in time. Try again in a moment.']);
  });

  test('one switch at a time: a second tap waits, it does not run in parallel', () async {
    final gate = Completer<void>();
    final first = nav.switchTo('a', () => gate.future);
    expect(nav.switchingTo, 'a');
    expect(await nav.switchTo('b', () async {}), isFalse);
    gate.complete();
    expect(await first, isTrue);
    expect(nav.switchingTo, isNull);
  });

  test('rename applies to the open chat, and the session list is newest first', () async {
    await nav.renameSession('a.jsonl', 'Renamed');
    expect(calls.single, {'type': 'rename_session', 'path': 'a.jsonl', 'name': 'Renamed'});
    expect(session, 'named:Renamed');

    final list = await nav.listSessions();
    expect(list.map((s) => s.path), ['new.jsonl', 'old.jsonl']);
  });
  test('deleting chats applies state and reloads history only when the open chat was replaced', () async {
    expect(await nav.deleteSessions(['a.jsonl', 'b.jsonl']), 2);
    expect(calls.last, {
      'type': 'delete_sessions',
      'paths': ['a.jsonl', 'b.jsonl'],
    });
    expect(loads, 0, reason: 'the open chat stayed');
    expect(state['sessionId'], 's1');

    deleteReply = {'deleted': 1, 'sessionId': 's2'};
    expect(await nav.deleteSessions(['c.jsonl']), 1);
    expect(loads, 1, reason: 'the open chat was replaced');
    expect(session, 's2');
  });

  test('deleting a project reloads a replaced chat and refreshes the projects', () async {
    projectReply = {'deletedChats': 3, 'sessionId': 's2'};
    expect(await nav.deleteProject('/p', deleteChats: true), 3);
    expect(calls.last, {'type': 'delete_project', 'path': '/p', 'deleteChats': true});
    expect(loads, 1);
    expect(refreshed, 1);
  });

  test('projectDeleteCheck parses the host check', () async {
    checkReply = {
      'chats': 4,
      'git': true,
      'changes': 2,
      'unpushed': 1,
      'blockers': ['open'],
    };
    final c = await nav.projectDeleteCheck('/p');
    expect(c.chats, 4);
    expect(c.isGit, isTrue);
    expect(c.changes, 2);
    expect(c.unpushed, 1);
    expect(c.blockers, ['open']);
  });

  test('a turn ending while a chat is read-only opens it for real and marks the old one unseen', () async {
    final finished = <String>[];
    nav.viewFinished.stream.listen(finished.add);
    isBusy = true;
    await nav.openSession('b.jsonl');
    expect(nav.viewing?.path, 'b.jsonl');

    isBusy = false;
    nav.unlockViewSoon();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(nav.viewing, isNull);
    expect(nav.finishedUnseen, contains('a.jsonl'));
    expect(finished, ['The chat']);
    expect(calls.map((c) => c['type']), contains('open_session'));
    expect(session, 's2');
  });

  test('a read-only new chat becomes real with its draft moved to the new id', () async {
    isBusy = true;
    await nav.newSession(chat: true);
    expect(nav.viewing?.isNew, isTrue);

    isBusy = false;
    nav.unlockViewSoon();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(moved, ['new:chat->s2']);
    expect(calls.map((c) => c['type']), contains('new_session'));
    expect(nav.viewing, isNull);
  });

  test('a read-only chat asking to try again retries once it opens for real', () async {
    isBusy = true;
    await nav.openSession('b.jsonl');
    nav.viewing!.retryWhenFree = true;

    isBusy = false;
    nav.unlockViewSoon();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(retries, 1);
    expect(nav.viewing, isNull);
  });
}
