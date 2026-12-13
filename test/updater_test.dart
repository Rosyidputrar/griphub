import 'package:griphub_agent/agent/updater.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('compareVersions orders numerically', () {
    expect(compareVersions('0.1.12', '0.1.9'), 1);
    expect(compareVersions('0.1.9', '0.1.12'), -1);
    expect(compareVersions('v0.2.0', '0.1.99'), 1);
    expect(compareVersions('0.1.3', '0.1.3+7'), 0);
    expect(compareVersions('1.0', '1.0.0'), 0);
    expect(compareVersions('1.0.1-beta', '1.0.0'), 1);
  });

  test('download state', () {
    final d = UpdateDownload({'status': 'running', 'downloaded': 50, 'total': 200});
    expect(d.active, isTrue);
    expect(d.progress, 0.25);
    expect(UpdateDownload({'status': 'paused', 'reason': 2}).reasonText, 'Waiting for a network connection');
    expect(UpdateDownload({'status': 'failed', 'reason': 404}).reasonText, 'The server answered HTTP 404');
    expect(UpdateDownload({'status': 'failed', 'reason': 1006}).reasonText, 'Not enough storage space');
    expect(UpdateDownload(const {}).active, isFalse);
  });

  test('parseRelease reads the sha256 digest and HTTPS url', () {
    final release = parseRelease(
      _releaseJson(),
      abis: const ['arm64-v8a'],
      repo: 'owner/repo',
    );
    expect(release, isNotNull);
    expect(release!.version, '1.0.138');
    expect(release.assetName, 'griphub-1.0.138-arm64-v8a.apk');
    expect(release.assetUrl, 'https://example.test/apk');
    expect(release.sha256, 'abcd');
  });

  test('parseRelease refuses a release without a sha256 digest', () {
    expect(
      () => parseRelease(_releaseJson(digest: null), abis: const ['arm64-v8a'], repo: 'owner/repo'),
      throwsFormatException,
    );
    expect(
      () => parseRelease(_releaseJson(digest: 'md5:abcd'), abis: const ['arm64-v8a'], repo: 'owner/repo'),
      throwsFormatException,
    );
  });

  test('parseRelease refuses an update that is not served over HTTPS', () {
    expect(
      () => parseRelease(
        _releaseJson(url: 'http://example.test/griphub.apk'),
        abis: const ['arm64-v8a'],
        repo: 'owner/repo',
      ),
      throwsFormatException,
    );
  });

  test('parseRelease ignores releases without an APK for this phone', () {
    expect(
      parseRelease({'tag_name': 'v1.0.138', 'assets': const []}, abis: const ['arm64-v8a'], repo: 'owner/repo'),
      isNull,
    );
    expect(parseRelease(_releaseJson(), abis: const ['x86_64'], repo: 'owner/repo'), isNull);
  });
}

Map<String, dynamic> _releaseJson({Object? digest = 'sha256:ABCD', String url = 'https://example.test/apk'}) => {
  'tag_name': 'v1.0.138',
  'body': 'Notes',
  'html_url': 'https://example.test/releases/v1.0.138',
  'assets': [
    {
      'name': 'griphub-1.0.138-arm64-v8a.apk',
      'browser_download_url': url,
      'size': 1234,
      'digest': digest,
    },
  ],
  'published_at': '2026-01-02T03:04:05Z',
};
