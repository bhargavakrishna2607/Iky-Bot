import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iky_bot/services/app_updater_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('v2.1.1 Phase 3 — API-free Redirect + latest.json Updater', () {
    test('Uses HEAD redirect + latest.json WITHOUT hitting GitHub REST API', () async {
      bool apiCalled = false;
      bool headFollowed = true;
      final client = MockClient.streaming((req, _) async {
        if (req.url.host == 'api.github.com') {
          apiCalled = true;
          return http.StreamedResponse(const Stream.empty(), 500);
        }
        if (req.method == 'HEAD' && req.url.path.endsWith('/releases/latest')) {
          headFollowed = req.followRedirects;
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {
              'location':
                  'https://github.com/bhargavakrishna2607/Iky-Bot/releases/tag/v2.1.1',
            },
          );
        }
        if (req.method == 'GET' && req.url.path.endsWith('/latest.json')) {
          final body = jsonEncode({
            'versionName': '2.1.1',
            'build': 216,
            'notes': '- Feedback screen\n- Speed check',
            'apks': {
              'arm64-v8a': {
                'name': 'IkyBot-2.1.1-arm64-v8a.apk',
                'sha256':
                    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
              },
              'armeabi-v7a': {
                'name': 'IkyBot-2.1.1-armeabi-v7a.apk',
                'sha256':
                    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
              },
            },
          });
          return http.StreamedResponse(Stream.value(utf8.encode(body)), 200);
        }
        return http.StreamedResponse(const Stream.empty(), 404);
      });

      final updater = AppUpdaterService(
        skipPlatformInit: true,
        versionOverride: '2.1.0',
        buildNumberOverride: 2215,
        httpClient: client,
        supportedAbisOverride: const ['arm64-v8a'],
      );
      final status = await updater.checkForUpdates(forceRefresh: true);
      expect(headFollowed, isFalse);
      expect(apiCalled, isFalse);
      expect(status, UpdateCheckStatus.updateAvailable);
      expect(updater.lastCheckSource, 'latest_json');
      expect(updater.latestRelease?.version, '2.1.1');
      expect(updater.latestRelease?.buildNumber, 216);
      expect(
        AppUpdaterService.parseExpectedSha256(
          updater.cachedChecksumText,
          'IkyBot-2.1.1-arm64-v8a.apk',
        ),
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      );
      expect(
        updater.bestDownloadUrl,
        'https://github.com/bhargavakrishna2607/Iky-Bot/releases/download/v2.1.1/IkyBot-2.1.1-arm64-v8a.apk',
      );
    });

    test('Falls back to GitHub API when latest.json is missing (404)', () async {
      final client = MockClient.streaming((req, _) async {
        if (req.method == 'HEAD') {
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {
              'location':
                  'https://github.com/bhargavakrishna2607/Iky-Bot/releases/tag/v2.1.0',
            },
          );
        }
        if (req.url.path.endsWith('/latest.json')) {
          return http.StreamedResponse(const Stream.empty(), 404);
        }
        if (req.url.host == 'api.github.com') {
          final body = jsonEncode({
            'tag_name': 'v2.1.0',
            'html_url':
                'https://github.com/bhargavakrishna2607/Iky-Bot/releases/tag/v2.1.0',
            'body': 'Friendly notes',
            'assets': [
              {
                'name': 'IkyBot-2.1.0-arm64-v8a.apk',
                'browser_download_url':
                    'https://github.com/bhargavakrishna2607/Iky-Bot/releases/download/v2.1.0/IkyBot-2.1.0-arm64-v8a.apk',
                'size': 30000000,
              }
            ],
          });
          return http.StreamedResponse(
            Stream.value(utf8.encode(body)),
            200,
            headers: {'x-ratelimit-remaining': '59'},
          );
        }
        return http.StreamedResponse(const Stream.empty(), 404);
      });

      final updater = AppUpdaterService(
        skipPlatformInit: true,
        versionOverride: '2.0.9',
        buildNumberOverride: 2214,
        httpClient: client,
      );
      final status = await updater.checkForUpdates(forceRefresh: true);
      expect(status, UpdateCheckStatus.updateAvailable);
      expect(updater.lastCheckSource, 'github_api');
      expect(updater.lastCheckDetailsText, contains('GET latest.json -> HTTP 404'));
      expect(updater.lastCheckDetailsText, contains('rate_rem=59'));
    });

    test('Maps offline, 404, 429 rate-limit (without tag), and refuses hash mismatch', () async {
      // Offline
      final offlineClient = MockClient.streaming((_, __) async {
        throw const SocketException('No route');
      });
      final offUpd = AppUpdaterService(
        skipPlatformInit: true,
        versionOverride: '2.1.0',
        buildNumberOverride: 2215,
        httpClient: offlineClient,
      );
      expect(await offUpd.checkForUpdates(forceRefresh: true), UpdateCheckStatus.offline);
      expect(offUpd.statusMessage, contains('offline'));

      // 404 release not found
      final notFoundClient = MockClient.streaming((_, __) async {
        return http.StreamedResponse(const Stream.empty(), 404);
      });
      final nfUpd = AppUpdaterService(
        skipPlatformInit: true,
        versionOverride: '2.1.0',
        buildNumberOverride: 2215,
        httpClient: notFoundClient,
      );
      expect(await nfUpd.checkForUpdates(forceRefresh: true), UpdateCheckStatus.noReleases);

      // 429 rate limited when API returns 429 and HEAD failed
      final rlClient = MockClient.streaming((req, _) async {
        if (req.url.host == 'api.github.com') {
          return http.StreamedResponse(const Stream.empty(), 429);
        }
        return http.StreamedResponse(const Stream.empty(), 500);
      });
      final rlUpd = AppUpdaterService(
        skipPlatformInit: true,
        versionOverride: '2.1.0',
        buildNumberOverride: 2215,
        httpClient: rlClient,
      );
      expect(await rlUpd.checkForUpdates(forceRefresh: true), UpdateCheckStatus.rateLimited);

      // 429 API with valid HEAD redirect tag STILL detects update!
      final rlWithHeadClient = MockClient.streaming((req, _) async {
        if (req.method == 'HEAD') {
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {
              'location':
                  'https://github.com/bhargavakrishna2607/Iky-Bot/releases/tag/v2.2.0',
            },
          );
        }
        if (req.url.path.endsWith('/latest.json')) {
          return http.StreamedResponse(const Stream.empty(), 404);
        }
        return http.StreamedResponse(const Stream.empty(), 429);
      });
      final rlHeadUpd = AppUpdaterService(
        skipPlatformInit: true,
        versionOverride: '2.1.0',
        buildNumberOverride: 2215,
        httpClient: rlWithHeadClient,
      );
      expect(
        await rlHeadUpd.checkForUpdates(forceRefresh: true),
        UpdateCheckStatus.updateAvailable,
      );
      expect(rlHeadUpd.lastCheckSource, 'head_redirect_only');
      expect(rlHeadUpd.latestRelease?.version, '2.2.0');

      // Hash mismatch blocks install
      final tmpDir = Directory.systemTemp.createTempSync('iky_sha_fail_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));
      final badApkClient = MockClient.streaming((req, _) async {
        if (req.method == 'HEAD') {
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {
              'location':
                  'https://github.com/bhargavakrishna2607/Iky-Bot/releases/tag/v2.2.0',
            },
          );
        }
        if (req.url.path.endsWith('/latest.json')) {
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({
              'versionName': '2.2.0',
              'build': 220,
              'apks': {
                'arm64-v8a': {
                  'name': 'IkyBot-2.2.0-arm64-v8a.apk',
                  'sha256':
                      'deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef',
                },
              },
            }))),
            200,
          );
        }
        return http.StreamedResponse(
          Stream.value(utf8.encode('corrupted-apk-bytes')),
          200,
        );
      });
      final badUpd = AppUpdaterService(
        skipPlatformInit: true,
        versionOverride: '2.1.0',
        buildNumberOverride: 2215,
        httpClient: badApkClient,
        supportedAbisOverride: const ['arm64-v8a'],
        cacheDirOverride: () async => tmpDir,
      );
      await badUpd.checkForUpdates(forceRefresh: true);
      final installed = await badUpd.downloadAndInstallUpdate();
      expect(installed, isFalse);
      expect(badUpd.downloadStage, ApkDownloadStage.error);
      expect(badUpd.downloadError, contains('checksum'));
    });

    test(
      'Version comparison honors versionName + normalized build & ABI selection',
      () {
        expect(
          AppUpdaterService.compareVersionAndBuild('2.0.9', 2214, 'v2.1.0+215'),
          lessThan(0),
        );
        expect(
          AppUpdaterService.compareVersionAndBuild('2.1.0', 2215, 'v2.1.0+215'),
          0,
        );
        expect(
          AppUpdaterService.selectApkAsset(
            const [
              ReleaseAsset(name: 'IkyBot-2.1.1-arm64-v8a.apk', downloadUrl: 'u1'),
              ReleaseAsset(name: 'IkyBot-2.1.1-armeabi-v7a.apk', downloadUrl: 'u2'),
            ],
            const ['armeabi-v7a'],
          )?.name,
          'IkyBot-2.1.1-armeabi-v7a.apk',
        );
      },
    );
  });
}
