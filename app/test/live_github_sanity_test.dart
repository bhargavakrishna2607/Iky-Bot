import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:iky_bot/services/app_updater_service.dart';

const bool _runLiveTests = bool.fromEnvironment('RUN_LIVE_TESTS');

void main() {
  test(
    'Live read-only sanity check parses public GitHub release JSON (cli/cli)',
    skip: _runLiveTests
        ? false
        : 'Skipped by default; pass --dart-define=RUN_LIVE_TESTS=true to run live network check.',
    () async {
      final client = http.Client();
      try {
        final resp = await client.get(
          Uri.parse('https://api.github.com/repos/cli/cli/releases/latest'),
          headers: {
            'Accept': 'application/vnd.github+json',
            'User-Agent': 'IkyBot-Test',
          },
        ).timeout(const Duration(seconds: 12));
        expect(resp.statusCode, 200);
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        final parsed = ReleaseInfo.fromGitHubJson(decoded);
        expect(parsed.tagName, isNotEmpty);
        expect(AppUpdaterService.parseSemver(parsed.version), isNotNull);
        expect(parsed.assets, isNotEmpty);
      } finally {
        client.close();
      }
    },
  );
}
