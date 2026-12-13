import 'package:flutter_test/flutter_test.dart';
import 'package:griphub_agent/ui/preview_screen.dart';

/// The WebView a preview runs in must not let the page walk it to another origin: a server preview carries its token
/// in the first path segment, so a page that navigated away could take it along (SEC-02/NET-08).
void main() {
  const server = 'http://127.0.0.1:4123/abcdef0123456789abcdef01/index.html';
  const dev = 'http://127.0.0.1:5555/';

  test('a server preview stays under its token on its own origin', () {
    const token = 'abcdef0123456789abcdef01';
    expect(
      previewMayNavigate(
        'http://127.0.0.1:4123/$token/page.html',
        pageUrl: server,
      ),
      isTrue,
    );
    expect(
      previewMayNavigate('http://127.0.0.1:4123/$token/', pageUrl: server),
      isTrue,
    );
    expect(
      previewMayNavigate(
        'http://127.0.0.1:4123/anothertoken0123456789a/page.html',
        pageUrl: server,
      ),
      isFalse,
    );
    expect(
      previewMayNavigate('https://evil.example/steal', pageUrl: server),
      isFalse,
    );
    expect(
      previewMayNavigate(
        'http://127.0.0.1:4124/$token/index.html',
        pageUrl: server,
      ),
      isFalse,
      reason: 'another port is another server',
    );
    expect(
      previewMayNavigate('about:blank', pageUrl: server),
      isTrue,
      reason: 'the initial empty document',
    );
    expect(
      previewMayNavigate('data:text/html,<p>x</p>', pageUrl: server),
      isFalse,
      reason: 'a data: document carries no CSP header of its own',
    );
    expect(
      previewMayNavigate('blob:http://127.0.0.1:4123/$token/x', pageUrl: server),
      isFalse,
      reason: 'nor a blob: document',
    );
  });

  test(
    'a dev server keeps its own origin, and other schemes go to the browser',
    () {
      expect(
        previewMayNavigate('http://127.0.0.1:5555/js/app.js', pageUrl: dev),
        isTrue,
      );
      expect(
        previewMayNavigate('http://127.0.0.1:5556/', pageUrl: dev),
        isFalse,
      );
      expect(
        previewMayNavigate('mailto:someone@example.com', pageUrl: dev),
        isFalse,
      );
      expect(
        previewMayNavigate('intent://x#Intent;end', pageUrl: dev),
        isFalse,
      );
      expect(previewMayNavigate('javascript:alert(1)', pageUrl: dev), isFalse);
    },
  );

  test(
    'a page from this phone may open files in its folder, not outside it',
    () {
      expect(
        previewMayNavigate(
          'file:///data/user/0/app/site/a.html',
          baseDir: '/data/user/0/app/site',
        ),
        isTrue,
      );
      expect(
        previewMayNavigate(
          'file:///data/user/0/app/site/css/a.css',
          baseDir: '/data/user/0/app/site',
        ),
        isTrue,
      );
      expect(
        previewMayNavigate(
          'file:///data/user/0/app/site/../secret.txt',
          baseDir: '/data/user/0/app/site',
        ),
        isFalse,
      );
      expect(
        previewMayNavigate(
          'file:///etc/passwd',
          baseDir: '/data/user/0/app/site',
        ),
        isFalse,
      );
      expect(
        previewMayNavigate(
          'https://evil.example/',
          baseDir: '/data/user/0/app/site',
        ),
        isFalse,
      );
      expect(
        previewMayNavigate('file:///data/user/0/app/site/a.html'),
        isFalse,
        reason: 'no folder, no file navigation',
      );
    },
  );
}
