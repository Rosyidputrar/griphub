import 'features.dart';
import 'jobs.dart';

/// The host's background jobs: the mirrored list and the two commands the cards use.
class JobCoordinator {
  JobCoordinator({required this.call, required this.store, required this.features, required this.notify});

  final Future<Object?> Function(String type, Map<String, dynamic> args) call;
  final JobStore store;
  final Features features;
  final void Function() notify;

  /// Whether the host's job list was read at least once: until then, a card without a job is just not loaded yet, not
  /// a job the host lost (it forgets them when it restarts).
  bool loaded = false;

  /// Re-reads the host's background jobs (at boot, and after a reconnect that could not replay what it missed).
  /// All chats' jobs on purpose: the store draws other chats' cards after a switch, and the keep-alive counts every
  /// running job on the host. The host caps what it keeps per chat, so this list stays small.
  Future<void> refresh() async {
    final list = await call('job_list', const {}) as List;
    store.replaceAll(list.whereType<Map>().map((m) => m.cast<String, dynamic>()));
    loaded = true;
    features.setJobsRunning(store.running);
    notify();
  }

  /// Stops a background job; its chat is then told it was stopped.
  Future<void> stop(String id) async {
    store.apply((await call('job_stop', {'jobId': id}) as Map).cast<String, dynamic>());
    notify();
  }
}
