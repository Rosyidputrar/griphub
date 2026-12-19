// Adapted from CoderRa's server mode (seseegy/coderra lib/agent/port_forward.dart).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'remote_profile.dart';

/// Ports on the server that the app reaches through ssh: `ssh -N -L` processes, one per server port, started when
/// something needs them (a preview) and dropped when the link goes. A forward that died on its own (the connection broke)
/// is noticed and made again the next time it is asked for.
class PortForwards {
  PortForwards({required this.setup, required this.env});

  final RemoteSetup setup;
  final Map<String, String> env;

  final _open = <int, Future<_Forward>>{};
  final _dev = <int, _DevProxy>{};

  /// Where the server's [remotePort] can be reached on this phone (`127.0.0.1:<port>`). Starts the forward if needed.
  Future<int> open(int remotePort, {Duration timeout = const Duration(seconds: 20)}) async {
    final existing = _open[remotePort];
    if (existing != null) {
      final f = await _peek(existing);
      if (f != null && f.alive) return f.local;
      _open.remove(remotePort);
    }
    final started = _start(remotePort, timeout);
    _open[remotePort] = started;
    try {
      return (await started).local;
    } catch (_) {
      if (identical(_open[remotePort], started)) _open.remove(remotePort);
      rethrow;
    }
  }

  Future<_Forward> _start(int remotePort, Duration timeout) async {
    String? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      final local = await _freePort();
      final process = await Process.start(
        setup.forwardArgv(local, remotePort).first,
        setup.forwardArgv(local, remotePort).skip(1).toList(),
        environment: env,
      );
      final forward = _Forward(process, local);
      final err = StringBuffer();
      process.stderr.transform(utf8.decoder).listen(err.write);
      process.stdout.drain<void>();
      unawaited(process.exitCode.then((_) => forward.alive = false));

      final end = DateTime.now().add(timeout);
      while (forward.alive && DateTime.now().isBefore(end)) {
        try {
          (await Socket.connect('127.0.0.1', local, timeout: const Duration(milliseconds: 300))).destroy();
          return forward;
        } on SocketException {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
      lastError = err.toString().trim();
      process.kill();
      if (forward.alive) throw StateError('The connection to the server took too long.');
      // The port we picked was taken in the meantime: pick another. Anything else is not going to get better.
      if (!RegExp(r'address already in use|cannot listen|bind', caseSensitive: false).hasMatch(lastError)) break;
    }
    throw StateError(
      lastError == null || lastError.isEmpty
          ? 'Could not open a connection to the server.'
          : lastError.split('\n').last,
    );
  }

  static Future<_Forward?> _peek(Future<_Forward> f) => f.then<_Forward?>((v) => v, onError: (_) => null);

  static Future<int> _freePort() async {
    final s = await ServerSocket.bind('127.0.0.1', 0);
    final port = s.port;
    await s.close();
    return port;
  }

  Future<void> close(int remotePort) async {
    final f = _open.remove(remotePort);
    if (f == null) return;
    (await _peek(f))?.kill();
  }

  /// A URL for the dev server on the server's [remotePort], with a random token path in front of a loopback-only
  /// proxy (NET-07). The forward itself is plain loopback, so any app on the phone could otherwise use it; here a
  /// request without the token (or a page's Referer carrying it) is refused. The proxy is reused while the same
  /// forward lives, stops after 30 minutes without a request, and goes with [closeAll].
  Future<String> devUrl(int remotePort) async {
    final local = await open(remotePort);
    final existing = _dev[remotePort];
    if (existing != null && !existing.closed && existing.targetPort == local) {
      existing.touch();
      return existing.url;
    }
    await existing?.close();
    late final _DevProxy proxy;
    proxy = _DevProxy(local, onClose: () {
      if (identical(_dev[remotePort], proxy)) _dev.remove(remotePort);
    });
    await proxy.start();
    _dev[remotePort] = proxy;
    return proxy.url;
  }

  /// Stops the token proxy for [remotePort] (the ssh forward stays; [close] drops that).
  Future<void> closeDev(int remotePort) async {
    final p = _dev.remove(remotePort);
    await p?.close();
  }

  Future<void> closeAll() async {
    for (final p in _dev.values.toList()) {
      await p.close();
    }
    _dev.clear();
    for (final port in _open.keys.toList()) {
      await close(port);
    }
  }

  /// The server ports with a live forward.
  Future<List<int>> get openPorts async {
    final out = <int>[];
    for (final e in _open.entries) {
      final f = await _peek(e.value);
      if (f != null && f.alive) out.add(e.key);
    }
    return out;
  }
}

class _Forward {
  _Forward(this.process, this.local);

  final Process process;
  final int local;
  bool alive = true;

  void kill() {
    alive = false;
    process.kill();
  }
}

/// A token-checking HTTP proxy in front of one forwarded dev-server port. The phone's loopback is shared with every
/// app, so a raw `ssh -L` port is usable by all of them; this adds an unguessable token that only the URL handed to
/// the WebView knows (in its path, and afterwards in the page's own Referer).
class _DevProxy {
  _DevProxy(this.targetPort, {required this.onClose});

  /// How long the proxy stays after the last request, if the preview screen never says it closed.
  static const _idleTimeout = Duration(minutes: 30);
  static const _skipRequest = {
    'connection',
    'keep-alive',
    'proxy-connection',
    'transfer-encoding',
    'upgrade',
    'te',
    'trailer',
    'accept-encoding',
    'host',
  };
  static const _skipResponse = {
    'connection',
    'keep-alive',
    'transfer-encoding',
    'content-encoding',
    'content-length',
    'upgrade',
    'trailer',
  };

  final int targetPort;
  final void Function() onClose;
  final String token = List<String>.generate(32, (_) => '0123456789abcdef'[Random.secure().nextInt(16)]).join();

  final HttpClient _client = HttpClient();
  HttpServer? _server;
  Timer? _idle;
  bool closed = false;

  String get url => 'http://127.0.0.1:${_server!.port}/$token/';

  Future<void> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen((req) => unawaited(_serve(req)), onError: (Object _) {});
    touch();
  }

  void touch() {
    if (closed) return;
    _idle?.cancel();
    _idle = Timer(_idleTimeout, () => unawaited(close()));
  }

  Future<void> close() async {
    if (closed) return;
    closed = true;
    _idle?.cancel();
    _client.close(force: true);
    await _server?.close(force: true);
    onClose();
  }

  /// The request path without the token prefix, or null when this path does not carry it.
  String? _path(Uri uri) {
    final tokenPath = '/$token';
    final s = uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;
    if (s == tokenPath) return '/';
    if (s.startsWith('$tokenPath/')) return s.substring(tokenPath.length);
    if (s.startsWith('$tokenPath?')) return '/${s.substring(tokenPath.length)}';
    return null;
  }

  bool _refererHasToken(HttpRequest req) {
    final ref = req.headers.value(HttpHeaders.refererHeader);
    if (ref == null) return false;
    try {
      return _path(Uri.parse(ref)) != null;
    } catch (_) {
      return false;
    }
  }

  Future<void> _serve(HttpRequest req) async {
    if (closed) return;
    touch();
    String? rest;
    try {
      rest = _path(req.uri) ?? (_refererHasToken(req) ? req.uri.toString() : null);
    } catch (_) {
      rest = null;
    }
    if (rest == null) {
      req.response.statusCode = HttpStatus.forbidden;
      req.response.headers.contentType = ContentType.text;
      req.response.write('Not found');
      await req.response.close();
      return;
    }
    try {
      final upstream = await _client.openUrl(req.method, Uri.parse('http://127.0.0.1:$targetPort$rest'));
      req.headers.forEach((name, values) {
        final lower = name.toLowerCase();
        if (_skipRequest.contains(lower)) return;
        for (final v in values) {
          upstream.headers.add(name, v);
        }
      });
      upstream.headers.set(HttpHeaders.hostHeader, '127.0.0.1:$targetPort');
      await upstream.addStream(req);
      final res = await upstream.close();
      req.response.statusCode = res.statusCode;
      res.headers.forEach((name, values) {
        final lower = name.toLowerCase();
        if (_skipResponse.contains(lower)) return;
        if (lower == HttpHeaders.locationHeader && values.length == 1) {
          var loc = values.single;
          if (loc.startsWith('/') && !loc.startsWith('/$token')) loc = '/$token$loc';
          req.response.headers.set(name, loc);
          return;
        }
        for (final v in values) {
          req.response.headers.add(name, v);
        }
      });
      await res.pipe(req.response);
    } catch (_) {
      try {
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
      } catch (_) {}
    }
  }
}
