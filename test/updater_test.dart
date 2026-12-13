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

  test('pickReleaseAsset prefers the phone\'s own ABI, in the order the phone lists them', () {
    final assets = <Map>[
      _asset('griphub-universal.apk'),
      _asset('griphub-armeabi-v7a.apk'),
      _asset('griphub-arm64-v8a.apk'),
      _asset('griphub-x86_64.apk'),
      _asset('notes.txt'),
    ];
    // arm64 wins even though universal and other ABIs come first in the release.
    expect(pickReleaseAsset(assets, const ['arm64-v8a'])!['name'], 'griphub-arm64-v8a.apk');
    // A phone that reports several ABIs gets the first one the release has.
    expect(pickReleaseAsset(assets, const ['x86_64', 'arm64-v8a'])!['name'], 'griphub-x86_64.apk');
    expect(pickReleaseAsset(assets, const ['riscv64'])!['name'], 'griphub-universal.apk');
    expect(pickReleaseAsset(assets, const ['riscv64']), isNotNull, reason: 'universal is the fallback');
    expect(pickReleaseAsset(const <Map>[], const ['arm64-v8a']), isNull);
    expect(pickReleaseAsset([_asset('notes.txt')], const ['arm64-v8a']), isNull, reason: 'only .apk assets count');
  });

  test('parseRelease takes the digest without its prefix, lowercased, and trims the notes', () {
    final release = parseRelease(_releaseJson(digest: 'sha256:AbCdEf'), abis: const ['arm64-v8a'], repo: 'owner/repo');
    expect(release!.sha256, 'abcdef');
    expect(release.version, '1.0.138', reason: 'the v prefix is dropped');
    expect(release.notes, 'Notes');
    expect(release.publishedAt, DateTime.utc(2026, 1, 2, 3, 4, 5));
  });

  test('parseRelease refuses an empty digest, not only a missing one', () {
    expect(
      () => parseRelease(_releaseJson(digest: 'sha256:'), abis: const ['arm64-v8a'], repo: 'owner/repo'),
      throwsFormatException,
    );
  });

  test('UpdateDownload names every paused and failed reason the Android side sends', () {
    expect(UpdateDownload({'status': 'paused', 'reason': 1}).reasonText, 'Retrying shortly');
    expect(UpdateDownload({'status': 'paused', 'reason': 3}).reasonText, 'Waiting for Wi-Fi');
    expect(UpdateDownload({'status': 'paused', 'reason': 99}).reasonText, 'Paused');
    expect(UpdateDownload({'status': 'failed', 'reason': 1008}).reasonText, 'The download could not be resumed');
    expect(UpdateDownload({'status': 'failed', 'reason': 1004}).reasonText, 'The connection was interrupted');
    expect(UpdateDownload({'status': 'failed', 'reason': 999}).reasonText, 'The download failed');
    expect(UpdateDownload({'status': 'done'}).reasonText, isNull);
    expect(UpdateDownload({'status': 'running', 'downloaded': 200, 'total': 200}).progress, 1.0);
    expect(UpdateDownload({'status': 'running', 'downloaded': 200}).progress, isNull);
  });
}

Map<String, dynamic> _asset(String name) => {
  'name': name,
  'browser_download_url': 'https://example.test/$name',
  'size': 1,
  'digest': 'sha256:abcd',
};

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
