import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import 'i18n.dart';
import 'links.dart';
import 'theme.dart';

final _previewToken = RegExp(r'^[0-9a-f]{24}$');

/// The folder a page navigates within, for a `file://` preview: the base folder the page was opened from.
Uri? _fileBase({String? baseUrl, String? baseDir}) {
  if (baseDir != null) return Uri.directory(baseDir).normalizePath();
  if (baseUrl != null && baseUrl.startsWith('file:')) return Uri.parse(baseUrl).resolve('.').normalizePath();
  return null;
}

/// Whether a preview page may navigate to [url] by itself: only its own origin (and, for a page opened from this
/// phone's disk, only files in its folder). Anything else is left to the browser, so the secret token a preview
/// server keeps in the address cannot be walked out through a page the agent or a project wrote.
bool previewMayNavigate(String url, {String? pageUrl, String? baseUrl, String? baseDir}) {
  final uri = Uri.tryParse(url);
  if (uri == null) return false;
  final page = Uri.tryParse(pageUrl ?? baseUrl ?? '');
  final fromServer = page != null && (page.scheme == 'http' || page.scheme == 'https');
  if (uri.scheme == 'about') return true;
  // A data: or blob: document has no CSP header of its own, so a server page could use one to reach out. Local
  // previews (which have no token to lose) keep them, as their pages sometimes render that way.
  if (uri.scheme == 'data' || uri.scheme == 'blob') return !fromServer;
  if (uri.scheme == 'file') {
    final base = _fileBase(baseUrl: baseUrl, baseDir: baseDir);
    return base != null && uri.normalizePath().path.startsWith(base.path);
  }
  if (uri.scheme != 'http' && uri.scheme != 'https') return false;
  if (page == null || !fromServer || uri.origin != page.origin) return false;
  // A server preview's first path segment is its token: the page stays under it, not next to another one.
  final token = page.pathSegments.isNotEmpty && _previewToken.hasMatch(page.pathSegments.first) ? page.pathSegments.first : null;
  return token == null || (uri.pathSegments.isNotEmpty && uri.pathSegments.first == token);
}

/// Renders HTML in a WebView. With [live], it re-renders as the source grows,
/// so a page the agent is still writing builds up in front of the user.
class HtmlPreviewScreen extends StatefulWidget {
  const HtmlPreviewScreen({
    super.key,
    required this.title,
    required this.source,
    this.baseDir,
    this.baseUrl,
    this.live,
    this.url,
  });

  /// A running server to show instead of HTML source (dev servers on localhost).
  final String? url;

  /// Opens a live URL, e.g. a dev server the agent started.
  static Future<void> openUrl(BuildContext context, {required String title, required String url}) =>
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => HtmlPreviewScreen(title: title, source: () => '', url: url),
        ),
      );

  final String title;
  final String Function() source;

  /// Directory relative links (css, js, images) resolve against.
  final String? baseDir;

  /// Or a web address they resolve against: the page as a server agent serves it (server_agent.md, phase 6).
  final String? baseUrl;
  final Listenable? live;

  static Future<void> open(
    BuildContext context, {
    required String title,
    required String Function() source,
    String? baseDir,
    String? baseUrl,
    Listenable? live,
  }) {
    return Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => HtmlPreviewScreen(title: title, source: source, baseDir: baseDir, baseUrl: baseUrl, live: live),
      ),
    );
  }

  @override
  State<HtmlPreviewScreen> createState() => _HtmlPreviewScreenState();
}

class _HtmlPreviewScreenState extends State<HtmlPreviewScreen> {
  late final WebViewController controller;
  String? loaded;
  Timer? debounce;
  bool loading = true;

  @override
  void initState() {
    super.initState();
    controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.white)
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) {
            if (previewMayNavigate(request.url, pageUrl: widget.url, baseUrl: widget.baseUrl, baseDir: widget.baseDir)) {
              return NavigationDecision.navigate;
            }
            // Another site (or another file): the WebView stays put. The user may send it to the browser instead.
            if (openableUri(request.url) != null && mounted) {
              ScaffoldMessenger.maybeOf(context)
                ?..hideCurrentSnackBar()
                ..showSnackBar(
                  SnackBar(
                    content: Text(tr('Open this link outside the app?')),
                    action: SnackBarAction(label: tr('Open'), onPressed: () => openLink(context, request.url)),
                  ),
                );
            }
            return NavigationDecision.prevent;
          },
          onPageStarted: (_) => setState(() => loading = true),
          onPageFinished: (_) => setState(() => loading = false),
        ),
      );
    final platform = controller.platform;
    if (platform is AndroidWebViewController) {
      // File access lets pages the agent wrote load their sibling css/js/images. It is only for a page opened from
      // this phone's disk: a page served over HTTP (a server preview, a dev server) gets none.
      platform.setAllowFileAccess(_fileBase(baseUrl: widget.baseUrl, baseDir: widget.baseDir) != null);
    }
    widget.live?.addListener(_onSourceChanged);
    _reload();
  }

  @override
  void dispose() {
    widget.live?.removeListener(_onSourceChanged);
    debounce?.cancel();
    super.dispose();
  }

  /// While the agent writes, the page reloads at most this often: every reload parses and paints the whole
  /// document again, which on a phone competes with the chat for the CPU.
  static const liveInterval = Duration(milliseconds: 1500);

  void _onSourceChanged() {
    if (debounce?.isActive ?? false) return;
    debounce = Timer(liveInterval, _reload);
  }

  void _reload({bool force = false}) {
    if (widget.url != null) {
      controller.loadRequest(Uri.parse(widget.url!));
      return;
    }
    if (!mounted) return;
    final html = widget.source();
    if (!force && html == loaded) return;
    loaded = html;
    final base = widget.baseUrl ?? (widget.baseDir == null ? null : Uri.directory(widget.baseDir!).toString());
    controller.loadHtmlString(html, baseUrl: base);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(
          children: [
            Flexible(child: Text(widget.title, overflow: TextOverflow.ellipsis)),
            if (widget.live != null) ...[
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(Radii.pill),
                  border: Border.all(color: p.success.withValues(alpha: 0.5)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(color: p.success, shape: BoxShape.circle),
                    ),
                    const SizedBox(width: 5),
                    Text(tr('Live'), style: TextStyle(fontSize: 11, color: p.success)),
                  ],
                ),
              ),
            ],
          ],
        ),
        actions: [
          IconButton(
            tooltip: tr('Reload'),
            icon: const Icon(LucideIcons.refreshCw, size: 20),
            onPressed: () => _reload(force: true),
          ),
          const SizedBox(width: 4),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(2),
          child: loading
              ? LinearProgressIndicator(minHeight: 2, color: p.muted, backgroundColor: p.border)
              : Divider(height: 2, thickness: 1, color: p.border),
        ),
      ),
      // Hybrid composition lets Android draw the WebView itself. The default
      // texture mode copies every frame into Flutter, which for animated pages
      // means a buffer lock (and a "lockHardwareCanvas" log line) per frame.
      body: controller.platform is AndroidWebViewController
          ? WebViewWidget.fromPlatformCreationParams(
              params: AndroidWebViewWidgetCreationParams(
                controller: controller.platform as AndroidWebViewController,
                displayWithHybridComposition: true,
              ),
            )
          : WebViewWidget(controller: controller),
    );
  }
}
