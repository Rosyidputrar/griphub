// ModelStore owns the model/provider catalog and its commands (ARS-03 phase 5). These drive it
// with a fake host call and a controller-like state applier, without booting a controller.
import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/agent/agent_client.dart';
import 'package:griphub_agent/agent/agent_controller.dart';
import 'package:griphub_agent/agent/model_store.dart';
import 'package:griphub_agent/agent/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<(String, Map<String, dynamic>)> calls;
  late List<Map<String, dynamic>> applied;
  late ModelStore store;
  var notifications = 0;

  Map<String, dynamic> state({Map<String, dynamic>? model, String thinking = 'off'}) => {
    'model': ?model,
    'thinkingLevel': thinking,
    'thinkingLevels': ['off', 'low', 'high'],
  };

  Future<Object?> call(String type, Map<String, dynamic> args) async {
    calls.add((type, args));
    switch (type) {
      case 'providers':
        return [
          {'id': 'plain', 'name': 'Zed', 'configured': false},
          {'id': 'griphub', 'name': 'GripHub', 'configured': true},
          {'id': 'alpha', 'name': 'alpha', 'configured': true},
        ];
      case 'models':
        return [
          {'provider': 'griphub', 'id': 'm1', 'name': 'Model One'},
          {'provider': 'griphub', 'id': 'm2', 'name': 'Model Two'},
        ];
      case 'set_model':
        return state(model: {'provider': args['provider'], 'id': args['model'], 'name': 'Picked'});
      case 'set_thinking':
        return state(model: store.model?.json, thinking: args['level'] as String);
      case 'state':
        return state();
      case 'login' || 'logout' || 'custom_provider_save' || 'custom_provider_delete' || 'auth_reply':
        return const {};
      case 'custom_providers':
        return [
          {'id': 'p1', 'name': 'Mine', 'baseUrl': 'https://x', 'models': [{'id': 'cm'}]},
        ];
      case 'custom_provider_fetch_models':
        return [
          {'id': 'cm1', 'name': 'Custom One'},
          {'id': 'cm2'},
        ];
    }
    return null;
  }

  setUp(() {
    calls = [];
    applied = [];
    notifications = 0;
    store = ModelStore(
      call: call,
      applyState: (s) async {
        applied.add(s);
        store.applyHostState(s);
      },
      notify: () => notifications++,
    );
  });

  test('starts empty and labels models from the current selection or the list', () {
    expect(store.hasModel, isFalse);
    expect(store.models, isEmpty);
    expect(store.providers, isEmpty);
    expect(store.thinkingLevel, 'off');
    expect(store.thinkingLevels, ['off']);
    expect(store.modelLabel('missing'), 'missing');
  });

  test('host state sets or clears the model and thinking; it does not notify', () {
    store.applyHostState(state(model: {'provider': 'g', 'id': 'm1', 'name': 'One'}, thinking: 'low'));
    expect(store.model?.id, 'm1');
    expect(store.thinkingLevel, 'low');
    expect(store.thinkingLevels, ['off', 'low', 'high']);
    expect(notifications, 0);
    store.applyHostState(state());
    expect(store.model, isNull);
    expect(store.thinkingLevel, 'off');
  });

  test('refresh sorts configured providers first, keeps model order and notifies once', () async {
    await store.refresh();
    expect(store.providers.map((p) => p.id), ['alpha', 'griphub', 'plain'], reason: 'configured first, then name');
    expect(store.models.map((m) => m.id), ['m1', 'm2']);
    expect(notifications, 1);
    expect(calls.map((c) => c.$1), ['providers', 'models']);
  });

  test('setModel and setThinking send the command, apply the returned state and notify', () async {
    await store.setModel(ModelInfo({'provider': 'g', 'id': 'm2', 'name': 'Two'}));
    expect(calls.last.$1, 'set_model');
    expect(calls.last.$2, {'provider': 'g', 'model': 'm2'});
    expect(store.model?.name, 'Picked');
    expect(applied, hasLength(1));
    expect(notifications, 1);

    await store.setThinking('high');
    expect(calls.last.$1, 'set_thinking');
    expect(calls.last.$2, {'level': 'high'});
    expect(store.thinkingLevel, 'high');
    expect(notifications, 2);
  });

  test('custom provider commands and auth records keep the host shapes', () async {
    final providers = await store.customProviders();
    expect(providers.single.id, 'p1');
    expect(providers.single.models.single.id, 'cm');
    final models = await store.fetchProviderModels(
      api: 'openai-completions',
      baseUrl: 'https://x',
      apiKey: 'k',
      providerId: 'p1',
    );
    expect(models.map((m) => m.id), ['cm1', 'cm2']);
    expect(calls.last.$2, {
      'api': 'openai-completions',
      'baseUrl': 'https://x',
      'apiKey': 'k',
      'providerId': 'p1',
    });

    final seen = <Map<String, dynamic>>[];
    final sub = store.authRecords.stream.listen(seen.add);
    store.addAuthRecord({'type': 'auth_prompt'});
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();
    expect(seen.single['type'], 'auth_prompt');
  });

  test('login/logout save/delete and answerAuth send the expected commands', () async {
    await store.login('griphub', 'token');
    expect(calls.map((c) => c.$1), containsAllInOrder(['login', 'providers', 'models', 'state', 'set_model']));
    expect(calls.firstWhere((c) => c.$1 == 'login').$2, {'provider': 'griphub', 'method': 'token'});
    expect(
      calls.firstWhere((c) => c.$1 == 'set_model').$2,
      {'provider': 'griphub', 'model': 'm1'},
      reason: 'the first available model is selected when the state has none',
    );
    expect(notifications, 3, reason: 'refresh + set_model + final');

    await store.logout('griphub');
    expect(calls.map((c) => c.$1), containsAllInOrder(['logout', 'providers', 'models', 'state']));
    expect(calls.firstWhere((c) => c.$1 == 'logout').$2, {'provider': 'griphub'});
    expect(notifications, 5, reason: 'refresh + final for logout');

    await store.saveCustomProvider({'id': 'p1'});
    expect(calls.map((c) => c.$1), containsAllInOrder(['custom_provider_save', 'providers', 'models', 'state']));
    expect(calls.firstWhere((c) => c.$1 == 'custom_provider_save').$2, {'provider': {'id': 'p1'}});
    expect(notifications, 8, reason: 'refresh + set_model + final for save');

    await store.deleteCustomProvider('p1');
    expect(calls.map((c) => c.$1), containsAllInOrder(['custom_provider_delete', 'providers', 'models', 'state']));
    expect(calls.firstWhere((c) => c.$1 == 'custom_provider_delete').$2, {'providerId': 'p1'});
    expect(notifications, 10, reason: 'refresh + final for delete');

    store.answerAuth(7, null);
    await Future<void>.delayed(Duration.zero);
    expect(calls.last.$1, 'auth_reply');
    expect(calls.last.$2, {'authId': 7, 'value': null, 'cancel': true});
  });

  test('dispose closes the auth record stream', () async {
    final done = store.authRecords.done;
    store.dispose();
    await done;
    expect(store.authRecords.isClosed, isTrue);
  });

  test('AgentController delegates model fields and modelLabel', () {
    final agent = AgentController(AgentClient());
    addTearDown(agent.dispose);
    final a = ModelInfo({'provider': 'g', 'id': 'a', 'name': 'A'});
    final b = ModelInfo({'provider': 'g', 'id': 'b', 'name': 'B'});
    agent
      ..models = [a, b]
      ..providers = [ProviderInfo({'id': 'g', 'name': 'G', 'configured': true})]
      ..model = a
      ..thinkingLevel = 'high'
      ..thinkingLevels = ['off', 'high'];
    expect(agent.hasModel, isTrue);
    expect(agent.modelLabel('a'), 'A');
    expect(agent.modelLabel('b'), 'B');
    expect(agent.modelLabel('x'), 'x');
    expect(agent.providers.single.id, 'g');
    expect(agent.thinkingLevel, 'high');
    expect(agent.thinkingLevels, ['off', 'high']);
  });
}
