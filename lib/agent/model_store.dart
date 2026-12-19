import 'dart:async';

import 'models.dart';

/// The model/provider catalog and its commands: which model is selected, the picker's lists, the
/// thinking level and the host's auth records.
///
/// It is a plain object; AgentController remains the ChangeNotifier and delegates its public model
/// fields/commands here. Session/model state returned by the host is applied through [applyState],
/// the controller's existing `_applyState`, so the session fields stay in one place.
class ModelStore {
  ModelStore({required this.call, required this.applyState, required this.notify});

  /// Sends one host command. A function, not the whole AgentClient, so the store is testable.
  final Future<Object?> Function(String type, Map<String, dynamic> args) call;

  /// Applies a host state map (the controller's `_applyState`): model changes can change the session too.
  final Future<void> Function(Map<String, dynamic> state) applyState;

  final void Function() notify;

  ModelInfo? model;
  List<ProviderInfo> providers = const [];
  List<ModelInfo> models = const [];
  String thinkingLevel = 'off';
  List<String> thinkingLevels = const ['off'];

  /// Login prompts and notices from pi's auth flow, handled by the UI.
  final authRecords = StreamController<Map<String, dynamic>>.broadcast();

  bool get hasModel => model != null;

  /// The display name for a model id from a transcript ("claude-sonnet-5-5" -> "Claude Sonnet 5.5"),
  /// or the id itself when the model isn't in the list.
  String modelLabel(String id) {
    if (model?.id == id) return model!.name;
    for (final m in models) {
      if (m.id == id) return m.name;
    }
    return id;
  }

  /// Applies the model/thinking part of a host state map. No notify: the caller already does.
  void applyHostState(Map<String, dynamic> s) {
    final m = s['model'];
    model = m == null ? null : ModelInfo((m as Map).cast<String, dynamic>());
    thinkingLevel = s['thinkingLevel'] as String? ?? 'off';
    thinkingLevels = (s['thinkingLevels'] as List? ?? const ['off']).cast<String>();
  }

  /// Reloads the provider and model picker lists.
  Future<void> refresh() async {
    final list = (await call('providers', const {})) as List;
    providers = list.map((e) => ProviderInfo((e as Map).cast<String, dynamic>())).toList()
      ..sort((a, b) {
        if (a.configured != b.configured) return a.configured ? -1 : 1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    final available = (await call('models', const {})) as List;
    models = available.map((e) => ModelInfo((e as Map).cast<String, dynamic>())).toList();
    notify();
  }

  Future<void> setModel(ModelInfo m) async {
    await applyState(
      (await call('set_model', {'provider': m.provider, 'model': m.id}) as Map).cast<String, dynamic>(),
    );
    notify();
  }

  Future<void> setThinking(String level) async {
    await applyState((await call('set_thinking', {'level': level}) as Map).cast<String, dynamic>());
    notify();
  }

  Future<void> login(String provider, String method) async {
    await call('login', {'provider': provider, 'method': method});
    await refresh();
    if (model == null) {
      await applyState((await call('state', const {}) as Map).cast<String, dynamic>());
      if (model == null && models.isNotEmpty) await setModel(models.first);
    }
    notify();
  }

  void answerAuth(int authId, String? value) {
    unawaited(call('auth_reply', {'authId': authId, 'value': value, 'cancel': value == null}));
  }

  Future<void> logout(String provider) async {
    await call('logout', {'provider': provider});
    await refresh();
    await applyState((await call('state', const {}) as Map).cast<String, dynamic>());
    notify();
  }

  /// Custom endpoints (base URL + API key) the user added.
  Future<List<CustomProvider>> customProviders() async => ((await call('custom_providers', const {})) as List)
      .map((e) => CustomProvider((e as Map).cast<String, dynamic>()))
      .toList();

  /// Adds or updates a custom endpoint; an empty apiKey keeps the saved one.
  Future<void> saveCustomProvider(Map<String, dynamic> provider) async {
    await call('custom_provider_save', {'provider': provider});
    await refresh();
    // The host swaps in the saved definition for the open chat: pick up its thinking levels and limits.
    await applyState((await call('state', const {}) as Map).cast<String, dynamic>());
    if (model == null && models.isNotEmpty) await setModel(models.first);
    notify();
  }

  Future<void> deleteCustomProvider(String id) async {
    await call('custom_provider_delete', {'providerId': id});
    await refresh();
    await applyState((await call('state', const {}) as Map).cast<String, dynamic>());
    notify();
  }

  /// Lists the models an endpoint serves. Without [apiKey], the key saved for [providerId] is used.
  Future<List<CustomModel>> fetchProviderModels({
    required String api,
    required String baseUrl,
    String apiKey = '',
    String? providerId,
  }) async {
    final list = (await call('custom_provider_fetch_models', {
      'api': api,
      'baseUrl': baseUrl,
      'apiKey': apiKey,
      'providerId': ?providerId,
    })) as List;
    return list.map((e) => CustomModel((e as Map).cast<String, dynamic>())).toList();
  }

  /// A live auth record from the host (prompt, event or dismissal).
  void addAuthRecord(Map<String, dynamic> record) {
    if (!authRecords.isClosed) authRecords.add(record);
  }

  void dispose() => authRecords.close();
}
