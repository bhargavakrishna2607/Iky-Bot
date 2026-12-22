import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../utils/latency_tracker.dart';
import 'gemini_agent_service.dart';
import 'secret_store_service.dart';

class SpeedCheckItem {
  final String label;
  final String status; // 'good', 'warn', 'error', 'skipped'
  final String summary;
  final String? fixHint;
  final int? ttfbMs;
  final int? totalMs;
  final int? httpStatus;

  const SpeedCheckItem({
    required this.label,
    required this.status,
    required this.summary,
    this.fixHint,
    this.ttfbMs,
    this.totalMs,
    this.httpStatus,
  });

  Map<String, dynamic> toJson() => {
        'label': label,
        'status': status,
        'summary': summary,
        if (ttfbMs != null) 'ttfb_ms': ttfbMs,
        if (totalMs != null) 'total_ms': totalMs,
        if (httpStatus != null) 'http_status': httpStatus,
      };
}

class SpeedCheckReport {
  final DateTime ranAt;
  final SpeedCheckItem internet;
  final SpeedCheckItem gemini;
  final SpeedCheckItem elevenLabs;

  const SpeedCheckReport({
    required this.ranAt,
    required this.internet,
    required this.gemini,
    required this.elevenLabs,
  });

  Map<String, dynamic> toJson() => {
        'ran_at': ranAt.toUtc().toIso8601String(),
        'internet': internet.toJson(),
        'gemini': gemini.toJson(),
        'eleven_labs': elevenLabs.toJson(),
      };
}

/// Runs a lightweight real connectivity, Gemini TTFB/total, and optional
/// ElevenLabs reachability check. Never prints or returns secrets.
class SpeedCheckService {
  final SecretStoreService _secrets;
  final http.Client? _httpClient;

  SpeedCheckService(this._secrets, {http.Client? httpClient})
      : _httpClient = httpClient;

  static String _fmtSec(int ms) =>
      ms >= 1000 ? '${(ms / 1000).toStringAsFixed(1)} s' : '$ms ms';

  Future<SpeedCheckReport> run() async {
    final client = _httpClient ?? http.Client();
    try {
      final internet = await _checkInternet(client);
      final gemini = await _checkGemini(client);
      final elevenLabs = await _checkElevenLabs(client);
      final report = SpeedCheckReport(
        ranAt: DateTime.now(),
        internet: internet,
        gemini: gemini,
        elevenLabs: elevenLabs,
      );
      LatencyTracker.instance.recordSpeedCheck(report.toJson());
      return report;
    } finally {
      if (_httpClient == null) client.close();
    }
  }

  Future<SpeedCheckItem> _checkInternet(http.Client client) async {
    final sw = Stopwatch()..start();
    try {
      final resp = await client
          .head(Uri.parse('https://clients3.google.com/generate_204'))
          .timeout(const Duration(seconds: 6));
      sw.stop();
      final ms = sw.elapsedMilliseconds;
      if (resp.statusCode >= 200 && resp.statusCode < 400) {
        if (ms <= 450) {
          return SpeedCheckItem(
            label: 'Internet',
            status: 'good',
            summary: 'Connected (${_fmtSec(ms)}) — fast',
            totalMs: ms,
            httpStatus: resp.statusCode,
          );
        }
        return SpeedCheckItem(
          label: 'Internet',
          status: 'warn',
          summary: 'Your internet is slow (${_fmtSec(ms)})',
          fixHint: 'Try switching between Wi-Fi and mobile data.',
          totalMs: ms,
          httpStatus: resp.statusCode,
        );
      }
      return SpeedCheckItem(
        label: 'Internet',
        status: 'warn',
        summary: 'Unexpected network response (${resp.statusCode})',
        fixHint: 'Check captive portal login or switch networks.',
        totalMs: ms,
        httpStatus: resp.statusCode,
      );
    } on TimeoutException {
      return const SpeedCheckItem(
        label: 'Internet',
        status: 'error',
        summary: 'Internet check timed out',
        fixHint: 'Your connection may be stalled. Check Wi-Fi or mobile data.',
      );
    } on SocketException {
      return const SpeedCheckItem(
        label: 'Internet',
        status: 'error',
        summary: 'No internet connection',
        fixHint: 'Turn on Wi-Fi or mobile data and try again.',
      );
    } catch (_) {
      return const SpeedCheckItem(
        label: 'Internet',
        status: 'error',
        summary: 'Could not reach the internet',
        fixHint: 'Check your connection and retry.',
      );
    }
  }

  Future<SpeedCheckItem> _checkGemini(http.Client client) async {
    final key = _secrets.geminiApiKey;
    if (key.isEmpty && !_secrets.hasProxy) {
      return const SpeedCheckItem(
        label: 'AI (Gemini)',
        status: 'skipped',
        summary: 'No Gemini key added yet',
        fixHint: 'Tap "Add key" above to connect Gemini.',
      );
    }

    final model = _secrets.geminiModel;
    final useProxy = _secrets.hasProxy;
    final uri = useProxy
        ? Uri.parse('${_secrets.proxyUrl}/gemini')
        : Uri.parse(
            'https://generativelanguage.googleapis.com/v1beta/models/$model:streamGenerateContent?alt=sse',
          );
    final headers = useProxy
        ? <String, String>{
            'Authorization': 'Bearer ${_secrets.proxyToken}',
            'Content-Type': 'application/json',
          }
        : <String, String>{
            'x-goog-api-key': key,
            'X-Android-Package': GeminiAgentService.androidPackageName,
            'X-Android-Cert': GeminiAgentService.releaseCertSha1,
            'Content-Type': 'application/json',
          };
    final innerPayload = {
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': 'Reply with OK.'}
          ],
        }
      ],
      'generationConfig': {
        'maxOutputTokens': 8,
        'temperature': 0,
      },
    };
    final body = useProxy
        ? jsonEncode({'model': model, 'stream': true, 'payload': innerPayload})
        : jsonEncode(innerPayload);

    final sw = Stopwatch()..start();
    try {
      final req = http.Request('POST', uri)
        ..headers.addAll(headers)
        ..body = body;
      final streamed =
          await client.send(req).timeout(const Duration(seconds: 10));
      final ttfb = sw.elapsedMilliseconds;
      final code = streamed.statusCode;

      if (code == 200) {
        await streamed.stream.drain<void>().timeout(const Duration(seconds: 8));
        sw.stop();
        final total = sw.elapsedMilliseconds;
        LatencyTracker.instance.recordGeminiStatus(statusCode: 200, model: model);
        if (total <= 2500) {
          return SpeedCheckItem(
            label: 'AI (Gemini)',
            status: 'good',
            summary: 'Gemini replied in ${_fmtSec(total)} — good (first byte ${_fmtSec(ttfb)})',
            ttfbMs: ttfb,
            totalMs: total,
            httpStatus: 200,
          );
        }
        return SpeedCheckItem(
          label: 'AI (Gemini)',
          status: 'warn',
          summary: 'Gemini replied in ${_fmtSec(total)} — slow (first byte ${_fmtSec(ttfb)})',
          fixHint: 'Responses may feel slower right now due to network or Google load.',
          ttfbMs: ttfb,
          totalMs: total,
          httpStatus: 200,
        );
      }

      await streamed.stream.drain<void>().timeout(const Duration(seconds: 2));
      LatencyTracker.instance.recordGeminiStatus(statusCode: code, model: model);

      if (code == 429) {
        return const SpeedCheckItem(
          label: 'AI (Gemini)',
          status: 'error',
          summary: 'Your free Gemini daily limit is used up — it resets daily',
          fixHint: 'Wait for the daily reset, or switch to another key / check usage in Google AI Studio.',
          httpStatus: 429,
        );
      }
      if (code == 401 || code == 403) {
        return SpeedCheckItem(
          label: 'AI (Gemini)',
          status: 'error',
          summary: 'Gemini rejected this key ($code)',
          fixHint: 'Open "Change key" and double-check your API key and region.',
          httpStatus: code,
        );
      }
      if (code == 404) {
        return SpeedCheckItem(
          label: 'AI (Gemini)',
          status: 'error',
          summary: 'Selected model ($model) is unavailable right now',
          fixHint: 'Tap "Change key" to re-verify and pick an active flash model.',
          httpStatus: 404,
        );
      }
      return SpeedCheckItem(
        label: 'AI (Gemini)',
        status: 'error',
        summary: 'Gemini returned HTTP $code',
        fixHint: 'Try again shortly.',
        httpStatus: code,
      );
    } on TimeoutException {
      LatencyTracker.instance.recordGeminiStatus(statusCode: null, isTimeout: true, model: model);
      return const SpeedCheckItem(
        label: 'AI (Gemini)',
        status: 'error',
        summary: 'Gemini timed out after 10 s',
        fixHint: 'Your internet may be slow or Google is busy. Try again.',
      );
    } on SocketException {
      return const SpeedCheckItem(
        label: 'AI (Gemini)',
        status: 'error',
        summary: 'Could not reach Gemini (offline)',
        fixHint: 'Check Wi-Fi or mobile data.',
      );
    } catch (_) {
      return const SpeedCheckItem(
        label: 'AI (Gemini)',
        status: 'error',
        summary: 'Gemini speed check failed',
        fixHint: 'Try again in a moment.',
      );
    }
  }

  Future<SpeedCheckItem> _checkElevenLabs(http.Client client) async {
    final key = _secrets.elevenlabsApiKey;
    if (key.isEmpty && !_secrets.hasProxy) {
      return const SpeedCheckItem(
        label: 'Voice (ElevenLabs)',
        status: 'skipped',
        summary: 'Skipped (no voice key added)',
      );
    }
    final sw = Stopwatch()..start();
    try {
      final resp = await client
          .get(
            Uri.parse('https://api.elevenlabs.io/v1/user'),
            headers: key.isNotEmpty ? {'xi-api-key': key} : const {},
          )
          .timeout(const Duration(seconds: 6));
      sw.stop();
      final ms = sw.elapsedMilliseconds;
      if (resp.statusCode == 200) {
        return SpeedCheckItem(
          label: 'Voice (ElevenLabs)',
          status: ms <= 1500 ? 'good' : 'warn',
          summary: 'ElevenLabs reachable (${_fmtSec(ms)})',
          totalMs: ms,
          httpStatus: 200,
        );
      }
      if (resp.statusCode == 401 || resp.statusCode == 403) {
        return SpeedCheckItem(
          label: 'Voice (ElevenLabs)',
          status: 'warn',
          summary: 'ElevenLabs responded (${resp.statusCode}) — check key permissions',
          fixHint: 'Ensure your key has Text to Speech permission.',
          totalMs: ms,
          httpStatus: resp.statusCode,
        );
      }
      if (resp.statusCode == 429) {
        return SpeedCheckItem(
          label: 'Voice (ElevenLabs)',
          status: 'error',
          summary: 'ElevenLabs quota/rate limit reached',
          fixHint: 'Voice will return when your credits reset.',
          totalMs: ms,
          httpStatus: 429,
        );
      }
      return SpeedCheckItem(
        label: 'Voice (ElevenLabs)',
        status: 'warn',
        summary: 'ElevenLabs returned HTTP ${resp.statusCode}',
        totalMs: ms,
        httpStatus: resp.statusCode,
      );
    } on TimeoutException {
      return const SpeedCheckItem(
        label: 'Voice (ElevenLabs)',
        status: 'error',
        summary: 'ElevenLabs timed out',
        fixHint: 'Spoken replies may lag on this connection.',
      );
    } catch (_) {
      return const SpeedCheckItem(
        label: 'Voice (ElevenLabs)',
        status: 'error',
        summary: 'Could not reach ElevenLabs',
        fixHint: 'Check your connection.',
      );
    }
  }
}
