import 'models.dart';

/// Memory proposals, their decisions and the memory lists a screen reads (agent/src/memory.ts).
///
/// The store owns the proposal map and the host calls; the controller remains the single
/// ChangeNotifier and delegates its public memory methods here for now.
class MemoryStore {
  MemoryStore({required this.call, required this.notify});

  /// Sends one host command. A function, not the whole agent client, so the store can be driven in
  /// tests without a controller or a link.
  final Future<Object?> Function(String type, Map<String, dynamic> args) call;
  final void Function() notify;

  final proposals = <String, MemoryProposal>{};

  /// Keeps a proposal from a live host record (made or decided outside a screen).
  void put(MemoryProposal proposal) => proposals[proposal.id] = proposal;

  /// Re-reads the proposals carried by the open chat's tool results. With [stale], a reply that arrives after the chat
  /// changed or the transcript was reset is dropped instead of landing in the new chat's proposals.
  Future<void> loadDecisions(Map<String, ToolRun> tools, {bool Function()? stale}) async {
    // Ids as the host wrote them; anything else in a saved chat (another type, a hand-edited file) is passed over.
    final ids = [
      for (final r in tools.values)
        if (r.details?['proposal'] case {'id': final String id} when id.isNotEmpty) id,
    ];
    if (ids.isEmpty) return;
    try {
      final r = (await call('memory_proposals', {'ids': ids}) as Map).cast<String, dynamic>();
      if (stale?.call() ?? false) return;
      for (final v in r.values) {
        put(MemoryProposal((v as Map).cast<String, dynamic>()));
      }
    } catch (_) {}
  }

  /// Saves a proposal (as proposed, or with the user's [text]) or refuses it.
  Future<void> decide(String proposalId, {required bool save, String? text}) async {
    final r = await call('memory_decide', {
      'proposalId': proposalId,
      'action': save ? 'save' : 'reject',
      'text': ?text,
    });
    put(MemoryProposal((r as Map).cast<String, dynamic>()));
    notify();
  }

  Map<String, dynamic> _args(String layer, String? project) => {'layer': layer, 'project': ?project};

  /// A layer's entries, where they are kept (phone or server), and whether memory is on.
  Future<({List<MemoryEntry> entries, String host, bool on})> list(String layer, {String? project}) async {
    final r = (await call('memory_list', _args(layer, project)) as Map).cast<String, dynamic>();
    return (
      entries: [for (final e in (r['entries'] as List? ?? const [])) MemoryEntry((e as Map).cast<String, dynamic>())],
      host: r['host'] as String? ?? 'phone',
      on: r['on'] != false,
    );
  }

  Future<void> add(String layer, String text, {String? project}) =>
      call('memory_add', {..._args(layer, project), 'text': text});

  Future<void> update(String layer, String id, String text, {String? project}) =>
      call('memory_update', {..._args(layer, project), 'entryId': id, 'text': text});

  Future<void> remove(String layer, String id, {String? project}) =>
      call('memory_remove', {..._args(layer, project), 'entryId': id});

  Future<void> clear(String layer, {String? project}) => call('memory_clear', _args(layer, project));

  /// What a chat started with (the open one when [path] is null); null when it kept none.
  Future<MemorySnapshotInfo?> snapshot([String? path]) async {
    final r = await call('memory_snapshot', {'path': ?path});
    return r is Map ? MemorySnapshotInfo(r.cast<String, dynamic>()) : null;
  }
}
