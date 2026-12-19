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

  /// Why the page could not be shown (a dead server, a refused connection); null when it loaded.
  String? error;

  /// The address of the page in the WebView now, so an HTTP error on a picture or script is not mistaken for the page.
  String? _pageUrl;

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
          onPageStarted: (url) => setState(() {
            loading = true;
            error = null;
            _pageUrl = url;
          }),
          onPageFinished: (_) => setState(() => loading = false),
          onWebResourceError: (e) {
            // A missing picture or font should not replace the page; a page that could not be opened at all should.
            if (!mounted || e.isForMainFrame == false) return;
            setState(() {
              loading = false;
              error = '${tr('Could not open the preview')} ${e.description} (${e.errorCode})';
            });
          },
          onHttpError: (e) {
            final code = e.response?.statusCode;
            final uri = e.response?.uri?.toString();
            if (!mounted || code == null) return;
            // Only the page itself: a 404 for one of its images leaves the page on screen.
            if (uri == null || (uri != widget.url && uri != _pageUrl)) return;
            setState(() {
              loading = false;
              error = '${tr('Could not open the preview')} (HTTP $code)';
            });
          },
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
    if (error != null && mounted) setState(() => error = null);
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
    final text = Theme.of(context).textTheme;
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
          if (widget.url != null)
            IconButton(
              tooltip: tr('Open'),
              icon: const Icon(LucideIcons.externalLink, size: 20),
              onPressed: () => openLink(context, widget.url!),
            ),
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
      body: error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(LucideIcons.unplug, size: 32, color: p.muted),
                    const SizedBox(height: 12),
                    Text(error!, textAlign: TextAlign.center, style: text.bodyMedium),
                    const SizedBox(height: 12),
                    TextButton(onPressed: () => _reload(force: true), child: Text(tr('Try again'))),
                  ],
                ),
              ),
            )
          : controller.platform is AndroidWebViewController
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
