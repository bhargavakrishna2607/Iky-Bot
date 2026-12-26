import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../utils/latency_tracker.dart';
import '../utils/performance_tracker.dart';
import '../utils/startup_trace.dart';
import 'app_updater_service.dart';
import 'diagnostic_log_service.dart';
import 'safe_logger.dart';
import 'secret_store_service.dart';

enum FeedbackType {
  bug,
  slowOrLaggy,
  wrongOrCutoffReply,
  idea,
  other,
}

extension FeedbackTypeX on FeedbackType {
  String get wireKey {
    switch (this) {
      case FeedbackType.bug:
        return 'bug';
      case FeedbackType.slowOrLaggy:
        return 'slow_or_laggy';
      case FeedbackType.wrongOrCutoffReply:
        return 'wrong_or_cutoff_reply';
      case FeedbackType.idea:
        return 'idea';
      case FeedbackType.other:
        return 'other';
    }
  }

  String get label {
    switch (this) {
      case FeedbackType.bug:
        return 'Bug';
      case FeedbackType.slowOrLaggy:
        return 'Slow or laggy';
      case FeedbackType.wrongOrCutoffReply:
        return 'Wrong or cut-off reply';
      case FeedbackType.idea:
        return 'Idea';
      case FeedbackType.other:
        return 'Other';
    }
  }
}

class PickedScreenshot {
  final String path;
  final String name;
  final int bytes;

  const PickedScreenshot({
    required this.path,
    required this.name,
    required this.bytes,
  });
}

class FeedbackSubmitResult {
  final bool sentDirectly;
  final bool queuedOffline;
  final bool openedShareSheet;
  final String? referenceId;
  final String message;

  const FeedbackSubmitResult({
    this.sentDirectly = false,
    this.queuedOffline = false,
    this.openedShareSheet = false,
    this.referenceId,
    required this.message,
  });
}

/// Captures ONLY fatal crashes (`REASON_CRASH`, `REASON_CRASH_NATIVE`,
/// `REASON_ANR`, or fatal uncaught Dart errors) plus the last 30 safe
/// breadcrumbs (screen names & action names only — never text content).
/// Never sends automatically — prompts the user on next launch.
class CrashReportStore {
  static final CrashReportStore instance = CrashReportStore._();
  static const MethodChannel _systemChannel = MethodChannel('iky/system');
  static const String _fileName = 'pending_crash_report.json';
  static const String _prefHandledExitTs = 'iky_last_handled_exit_ts_ms';
  static const int _maxStackChars = 2400;
  static const int _maxBreadcrumbs = 30;

  CrashReportStore._();

  Directory? _dirOverride;
  Future<Map<String, dynamic>> Function()? _exitInfoOverride;
  Map<String, dynamic>? _pending;
  int? _pendingExitTs;
  bool _loaded = false;
  final List<String> _breadcrumbs = [];

  Map<String, dynamic>? get pendingCrash => _pending;
  bool get hasPendingCrash => _pending != null;
  List<String> get breadcrumbs => List.unmodifiable(_breadcrumbs);

  @visibleForTesting
  void setDirOverrideForTest(Directory? dir) {
    _dirOverride = dir;
    _loaded = false;
    _pending = null;
    _pendingExitTs = null;
    _breadcrumbs.clear();
  }

  @visibleForTesting
  void setExitInfoOverrideForTest(
    Future<Map<String, dynamic>> Function()? fn,
  ) {
    _exitInfoOverride = fn;
    _loaded = false;
    _pending = null;
    _pendingExitTs = null;
  }

  /// Records a safe navigation/action breadcrumb (screen & action names only).
  void recordBreadcrumb(String screen, String action) {
    final s = screen.replaceAll(RegExp(r'[^A-Za-z0-9_./\- ]'), '').trim();
    final a = action.replaceAll(RegExp(r'[^A-Za-z0-9_./\- ]'), '').trim();
    if (s.isEmpty && a.isEmpty) return;
    final ts = DateTime.now().toUtc().toIso8601String().substring(11, 19);
    _breadcrumbs.add('$ts $s:$a');
    if (_breadcrumbs.length > _maxBreadcrumbs) {
      _breadcrumbs.removeAt(0);
    }
  }

  /// Returns true only when an exit reason string represents a real fatal exit.
  static bool isFatalExitReason(String? reasonName) {
    return reasonName == 'REASON_CRASH' ||
        reasonName == 'REASON_CRASH_NATIVE' ||
        reasonName == 'REASON_ANR';
  }

  /// Filters out benign non-fatal Flutter framework warnings (layout overflows,
  /// image hiccups, disposed widget setState) that must never trigger a crash dialog.
  static bool isFatalDartError(Object error, {String? library}) {
    final msg = error.toString().toLowerCase();
    if (msg.contains('renderflex overflowed') ||
        msg.contains('setstate() called after dispose') ||
        msg.contains('widget was disposed') ||
        msg.contains('socketexception') ||
        msg.contains('timeoutexception') ||
        msg.contains('clientexception') ||
        msg.contains('handshakeexception') ||
        msg.contains('networkimageloadexception') ||
        msg.contains('missingpluginexception') ||
        msg.contains('platformexception')) {
      return false;
    }
    if ((library ?? '').toLowerCase().contains('rendering library')) {
      return false;
    }
    return true;
  }

  Future<File?> _crashFile() async {
    try {
      final dir = _dirOverride ?? await getApplicationSupportDirectory();
      if (!dir.existsSync()) dir.createSync(recursive: true);
      return File('${dir.path}/$_fileName');
    } catch (_) {
      return null;
    }
  }

  static String sanitizeStack(Object error, StackTrace? stack) {
    final errLine = FeedbackPrivacySanitizer.scrub(error.toString());
    final trimmedErr = errLine.length > 320 ? errLine.substring(0, 320) : errLine;
    final rawStack = (stack ?? StackTrace.empty).toString();
    final lines = rawStack
        .split('\n')
        .take(20)
        .map(FeedbackPrivacySanitizer.scrub)
        .join('\n');
    final combined = '$trimmedErr\n$lines'.trim();
    if (combined.length > _maxStackChars) {
      return combined.substring(0, _maxStackChars);
    }
    return combined;
  }

  Future<void> recordCrash(
    Object error,
    StackTrace? stack, {
    String source = 'flutter',
    bool fatal = true,
    String? exitReason,
  }) async {
    if (!fatal) return;
    try {
      final file = await _crashFile();
      if (file == null) return;
      final payload = <String, dynamic>{
        'timestamp': DateTime.now().toUtc().toIso8601String(),
        'source': source,
        'fatal': true,
        'exit_reason': exitReason ?? 'FATAL_DART_ERROR',
        'summary': sanitizeStack(error, stack),
        if (_breadcrumbs.isNotEmpty)
          'breadcrumbs': List<String>.from(_breadcrumbs),
      };
      await file.writeAsString(jsonEncode(payload));
      _pending = payload;
      _loaded = true;
    } catch (_) {}
  }

  Future<Map<String, dynamic>> _readLastExitInfo() async {
    if (_exitInfoOverride != null) return _exitInfoOverride!();
    if (kIsWeb || !Platform.isAndroid) {
      return const {'supported': false, 'isFatal': false};
    }
    try {
      final raw = await _systemChannel
          .invokeMapMethod<String, dynamic>('getLastExitInfo');
      if (raw != null) return Map<String, dynamic>.from(raw);
    } catch (_) {}
    return const {'supported': false, 'isFatal': false};
  }

  /// Checks Android ApplicationExitInfo (API 30+) plus any saved fatal Dart crash.
  /// Clears stale non-fatal files so swipe-away, force-stop, low-memory background
  /// kills, and app updates NEVER show a false "closed unexpectedly" dialog.
  Future<Map<String, dynamic>?> loadPending() async {
    if (_loaded) return _pending;
    _loaded = true;

    Map<String, dynamic>? savedDart;
    try {
      final file = await _crashFile();
      if (file != null && file.existsSync()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map<String, dynamic> && decoded['fatal'] == true) {
          savedDart = decoded;
        } else {
          await file.delete();
        }
      }
    } catch (_) {}

    final exitInfo = await _readLastExitInfo();
    final supported = exitInfo['supported'] == true;
    final exitFatal = exitInfo['isFatal'] == true;
    final exitReason = (exitInfo['reasonName'] ?? '').toString();
    final exitDesc = FeedbackPrivacySanitizer.scrub(
      (exitInfo['description'] ?? '').toString(),
    );
    final exitTs = (exitInfo['timestampMs'] as num?)?.toInt();

    if (supported) {
      int handledTs = 0;
      try {
        final prefs = await SharedPreferences.getInstance();
        handledTs = prefs.getInt(_prefHandledExitTs) ?? 0;
      } catch (_) {}

      if (exitFatal && exitTs != null && exitTs > 0 && exitTs != handledTs) {
        _pendingExitTs = exitTs;
        _pending = <String, dynamic>{
          'timestamp': DateTime.fromMillisecondsSinceEpoch(exitTs, isUtc: true)
              .toIso8601String(),
          'source': savedDart?['source'] ?? 'android_exit_info',
          'fatal': true,
          'exit_reason': exitReason.isNotEmpty ? exitReason : 'REASON_CRASH',
          if (exitDesc.isNotEmpty) 'exit_description': exitDesc,
          'summary': savedDart?['summary'] ?? 'Previous exit: $exitReason',
          if (savedDart?['breadcrumbs'] != null)
            'breadcrumbs': savedDart!['breadcrumbs']
          else if (_breadcrumbs.isNotEmpty)
            'breadcrumbs': List<String>.from(_breadcrumbs),
        };
        return _pending;
      }

      // Non-fatal OS exit (user swipe-away, force-stop, update, low-mem kill):
      // NEVER show a false crash dialog unless a genuine fatal Dart error is pending.
      if (savedDart != null && isFatalExitReason(savedDart['exit_reason']?.toString())) {
        _pending = savedDart;
        return _pending;
      }
      if (savedDart != null && exitReason == 'REASON_PACKAGE_UPDATED') {
        await clearPending();
        return null;
      }
      if (savedDart != null &&
          exitFatal == false &&
          (exitReason == 'REASON_USER_REQUESTED' ||
              exitReason == 'REASON_USER_STOPPED' ||
              exitReason == 'REASON_LOW_MEMORY' ||
              exitReason == 'REASON_EXIT_SELF')) {
        await clearPending();
        return null;
      }
    }

    _pending = savedDart;
    return _pending;
  }

  Future<void> clearPending() async {
    final tsToMark = _pendingExitTs;
    _pending = null;
    _pendingExitTs = null;
    _loaded = true;
    try {
      if (tsToMark != null && tsToMark > 0) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt(_prefHandledExitTs, tsToMark);
      }
    } catch (_) {}
    try {
      final file = await _crashFile();
      if (file != null && file.existsSync()) {
        await file.delete();
      }
    } catch (_) {}
  }

  void installGlobalHandlers() {
    final prevFlutter = FlutterError.onError;
    FlutterError.onError = (details) {
      if (isFatalDartError(details.exception, library: details.library)) {
        DiagnosticLogService.instance.log(
          'Crash',
          'Fatal Flutter error: ${details.exception.runtimeType}',
        );
      }
      prevFlutter?.call(details);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      if (isFatalDartError(error)) {
        unawaited(recordCrash(error, stack, source: 'platform_async', fatal: true));
      }
      return false;
    };
  }
}

/// Strictly scrubs secrets, emails, phone numbers, and profile names from any
/// feedback/diagnostic payload before previewing, saving, or sending.
class FeedbackPrivacySanitizer {
  FeedbackPrivacySanitizer._();

  static final RegExp _rxAiza = RegExp(r'AIza[0-9A-Za-z_\-]{16,}');
  static final RegExp _rxAq = RegExp(r'AQ\.[0-9A-Za-z_\-]{16,}');
  static final RegExp _rxSk = RegExp(r'sk_[0-9A-Za-z]{16,}');
  static final RegExp _rxGh = RegExp(r'(?:ghp_|github_pat_)[0-9A-Za-z_]{12,}');
  static final RegExp _rxBearer = RegExp(
    r'Bearer\s+[A-Za-z0-9\-_\.~+/=]{12,}',
    caseSensitive: false,
  );
  static final RegExp _rxEmail =
      RegExp(r'[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}');
  static final RegExp _rxPhone =
      RegExp(r'(?<!\d)(?:\+?\d[\d\s\-]{7,}\d)(?!\d)');
  static final RegExp _rxSecretKv = RegExp(
    r'(password|passwd|app_password|api[_\-]?key|token|xi-api-key|secret)\s*[:=]\s*[^\s,;"]+',
    caseSensitive: false,
  );

  static String scrub(String raw, {List<String> bannedTerms = const []}) {
    var out = SafeLogger.redact(raw);
    out = out.replaceAll(_rxAiza, '[REDACTED_KEY]');
    out = out.replaceAll(_rxAq, '[REDACTED_KEY]');
    out = out.replaceAll(_rxSk, '[REDACTED_KEY]');
    out = out.replaceAll(_rxGh, '[REDACTED_GH]');
    out = out.replaceAll(_rxBearer, 'Bearer [REDACTED_TOKEN]');
    out = out.replaceAll(_rxSecretKv, r'$1=[REDACTED]');
    out = out.replaceAll(_rxEmail, '[REDACTED_EMAIL]');
    out = out.replaceAllMapped(_rxPhone, (m) {
      final rawMatch = m.group(0) ?? '';
      // Avoid mangling ISO dates like 2026-12-22
      if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(rawMatch.trim())) {
        return rawMatch;
      }
      final digits = rawMatch.replaceAll(RegExp(r'\D'), '');
      if (digits.length >= 9) return '[REDACTED_PHONE]';
      return rawMatch;
    });
    for (final term in bannedTerms) {
      final clean = term.trim();
      if (clean.length >= 2) {
        out = out.replaceAll(
          RegExp(RegExp.escape(clean), caseSensitive: false),
          '[REDACTED]',
        );
      }
    }
    return out;
  }

  static dynamic scrubDeep(dynamic value, {List<String> bannedTerms = const []}) {
    if (value is String) {
      return scrub(value, bannedTerms: bannedTerms);
    }
    if (value is List) {
      return value.map((e) => scrubDeep(e, bannedTerms: bannedTerms)).toList();
    }
    if (value is Map) {
      final map = <String, dynamic>{};
      value.forEach((k, v) {
        map[k.toString()] = scrubDeep(v, bannedTerms: bannedTerms);
      });
      return map;
    }
    return value;
  }
}

enum _FeedbackPostStatus {
  sent,
  rateLimited,
  conflict,
  inProgress,
  rejected,
  failed,
}

enum FeedbackReportLocalStatus { sent, queued, failed }

class FeedbackReportSummary {
  final String id;
  final String typeLabel;
  final String messageSnippet;
  final FeedbackReportLocalStatus status;
  final String createdAtIso;

  const FeedbackReportSummary({
    required this.id,
    required this.typeLabel,
    required this.messageSnippet,
    required this.status,
    required this.createdAtIso,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'type_label': typeLabel,
        'message_snippet': messageSnippet,
        'status': status.name,
        'created_at': createdAtIso,
      };

  factory FeedbackReportSummary.fromJson(Map<String, dynamic> json) {
    final stRaw = (json['status'] ?? 'sent').toString();
    final st = FeedbackReportLocalStatus.values.firstWhere(
      (e) => e.name == stRaw,
      orElse: () => FeedbackReportLocalStatus.sent,
    );
    return FeedbackReportSummary(
      id: (json['id'] ?? '').toString(),
      typeLabel: (json['type_label'] ?? 'Feedback').toString(),
      messageSnippet: (json['message_snippet'] ?? '').toString(),
      status: st,
      createdAtIso: (json['created_at'] ?? '').toString(),
    );
  }
}

/// Builds bounded (<= 16 KB), privacy-safe diagnostic JSON snapshots for feedback reports.
class FeedbackService {
  static const MethodChannel _systemChannel = MethodChannel('iky/system');
  static const String _buildFeedbackEndpoint =
      String.fromEnvironment('FEEDBACK_ENDPOINT');
  static const String _buildFeedbackEmail =
      String.fromEnvironment('FEEDBACK_EMAIL');
  static const String _prefQueueKey = 'iky_feedback_offline_queue_v1';
  static const String _prefMyReportsKey = 'iky_feedback_my_reports_v1';
  static const String _prefInstallIdKey = 'iky_feedback_install_id_v1';
  static const int maxDiagnosticsBytes = 16 * 1024;
  static const int maxScreenshotBytes = 1572864; // 1.5 MiB
  static const int maxQueueItems = 10;
  static const int maxMyReports = 30;
  static const int minMessageChars = 10;

  final http.Client? _httpClient;
  final String _endpointOverride;
  final String _feedbackEmailOverride;
  final bool _skipPlatformInit;
  final Future<Map<String, dynamic>> Function()? _deviceEnvOverride;
  final Future<Map<String, String>> Function()? _permissionStatesOverride;
  final Future<bool> Function(Map<String, dynamic> args)? _shareOverride;
  final Future<bool> Function(Uri uri)? _launchMailtoOverride;

  FeedbackService({
    http.Client? httpClient,
    String? endpointOverride,
    String? feedbackEmailOverride,
    bool skipPlatformInit = false,
    Future<Map<String, dynamic>> Function()? deviceEnvOverride,
    Future<Map<String, String>> Function()? permissionStatesOverride,
    Future<bool> Function(Map<String, dynamic> args)? shareOverride,
    Future<bool> Function(Uri uri)? launchMailtoOverride,
  })  : _httpClient = httpClient,
        _endpointOverride = endpointOverride ?? _buildFeedbackEndpoint,
        _feedbackEmailOverride = feedbackEmailOverride ?? _buildFeedbackEmail,
        _skipPlatformInit = skipPlatformInit,
        _deviceEnvOverride = deviceEnvOverride,
        _permissionStatesOverride = permissionStatesOverride,
        _shareOverride = shareOverride,
        _launchMailtoOverride = launchMailtoOverride;

  String get endpointUrl => _endpointOverride.trim();
  bool get hasDirectEndpoint => endpointUrl.startsWith('https://');
  Uri get submitUri {
    final parsed = Uri.parse(endpointUrl);
    if (parsed.path.isEmpty || parsed.path == '/') {
      return parsed.replace(path: '/v1/reports');
    }
    return parsed;
  }

  Future<String> _getOrCreateInstallId() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final existing = (prefs.getString(_prefInstallIdKey) ?? '').trim();
      if (existing.isNotEmpty) return existing;
      final rng = Random.secure();
      const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
      final id = 'inst-${List.generate(16, (_) => chars[rng.nextInt(chars.length)]).join()}';
      await prefs.setString(_prefInstallIdKey, id);
      return id;
    } catch (_) {
      return '';
    }
  }

  Future<List<FeedbackReportSummary>> getMyReports() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getStringList(_prefMyReportsKey) ?? const [];
      final out = <FeedbackReportSummary>[];
      for (final item in raw) {
        try {
          out.add(FeedbackReportSummary.fromJson(
            jsonDecode(item) as Map<String, dynamic>,
          ));
        } catch (_) {}
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<void> _recordMyReport({
    required String id,
    required String typeLabel,
    required String message,
    required FeedbackReportLocalStatus status,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final existing = await getMyReports();
      final clean = FeedbackPrivacySanitizer.scrub(message.trim())
          .replaceAll(RegExp(r'\s+'), ' ');
      final snippet = clean.length > 72 ? '${clean.substring(0, 72)}…' : clean;
      final updated = <FeedbackReportSummary>[
        FeedbackReportSummary(
          id: id,
          typeLabel: typeLabel,
          messageSnippet: snippet,
          status: status,
          createdAtIso: DateTime.now().toUtc().toIso8601String(),
        ),
        ...existing.where((r) => r.id != id),
      ];
      final trimmed = updated.take(maxMyReports).toList();
      await prefs.setStringList(
        _prefMyReportsKey,
        trimmed.map((r) => jsonEncode(r.toJson())).toList(),
      );
    } catch (_) {}
  }

  Future<void> _updateMyReportStatus(
    String id,
    FeedbackReportLocalStatus status,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final existing = await getMyReports();
      final updated = existing
          .map((r) => r.id == id
              ? FeedbackReportSummary(
                  id: r.id,
                  typeLabel: r.typeLabel,
                  messageSnippet: r.messageSnippet,
                  status: status,
                  createdAtIso: r.createdAtIso,
                )
              : r)
          .toList();
      await prefs.setStringList(
        _prefMyReportsKey,
        updated.map((r) => jsonEncode(r.toJson())).toList(),
      );
    } catch (_) {}
  }
  String get feedbackEmail => _feedbackEmailOverride.trim();
  bool get hasFeedbackEmail =>
      feedbackEmail.isNotEmpty && feedbackEmail.contains('@');
  bool get hasDeveloperDestination => hasDirectEndpoint || hasFeedbackEmail;
  String get destinationSummaryLabel => hasDirectEndpoint
      ? 'Direct upload to developer'
      : (hasFeedbackEmail
          ? 'Email draft to $feedbackEmail'
          : 'Not configured');

  static String generateReferenceId() {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final rng = Random.secure();
    final suffix = List.generate(8, (_) => chars[rng.nextInt(chars.length)]).join();
    return 'IKY-$suffix';
  }

  static String storageBandForBytes(int bytes) {
    if (bytes < 0) return 'unknown';
    final gb = bytes / (1024 * 1024 * 1024);
    if (gb < 1) return '<1GB';
    if (gb < 4) return '1-4GB';
    if (gb < 16) return '4-16GB';
    if (gb < 64) return '16-64GB';
    return '64GB+';
  }

  static String formatTimezoneOffset(int minutes) {
    final sign = minutes >= 0 ? '+' : '-';
    final abs = minutes.abs();
    final hh = (abs ~/ 60).toString().padLeft(2, '0');
    final mm = (abs % 60).toString().padLeft(2, '0');
    return 'UTC$sign$hh:$mm';
  }

  Future<Map<String, dynamic>> _readDeviceEnv() async {
    if (_deviceEnvOverride != null) return _deviceEnvOverride!();
    if (_skipPlatformInit || kIsWeb || !Platform.isAndroid) {
      return {
        'brand': 'Unknown',
        'model': PerformanceTracker.instance.deviceModel,
        'androidRelease': 'Unknown',
        'sdkInt': 0,
        'abi': 'arm64-v8a',
        'batterySaver': false,
        'networkType': 'unknown',
        'freeStorageBytes': -1,
        'installSource': 'GitHub / direct install',
        'timezoneOffsetMinutes': DateTime.now().timeZoneOffset.inMinutes,
        'ignoringBatteryOptimizations': false,
      };
    }
    try {
      final raw = await _systemChannel
          .invokeMapMethod<String, dynamic>('getDeviceEnvSnapshot');
      if (raw != null) return Map<String, dynamic>.from(raw);
    } catch (_) {}
    return {};
  }

  Future<Map<String, String>> _readPermissions(
    Map<String, dynamic> deviceEnv,
  ) async {
    if (_permissionStatesOverride != null) {
      return _permissionStatesOverride!();
    }
    if (_skipPlatformInit || kIsWeb || !Platform.isAndroid) {
      return const {
        'notifications': 'unknown',
        'exact_alarms': 'unknown',
        'microphone': 'unknown',
        'calendar': 'unknown',
        'battery_optimization': 'unknown',
      };
    }
    Future<String> statusOf(Permission p) async {
      try {
        final s = await p.status;
        if (s.isGranted) return 'granted';
        if (s.isPermanentlyDenied) return 'permanently_denied';
        if (s.isDenied) return 'denied';
        return s.name;
      } catch (_) {
        return 'unknown';
      }
    }

    final ignoringBat = deviceEnv['ignoringBatteryOptimizations'] == true;
    return {
      'notifications': await statusOf(Permission.notification),
      'exact_alarms': await statusOf(Permission.scheduleExactAlarm),
      'microphone': await statusOf(Permission.microphone),
      'calendar': await statusOf(Permission.calendarFullAccess),
      'battery_optimization': ignoringBat ? 'exempt' : 'optimized',
    };
  }

  /// Builds a concise 1-line app info summary for "Copy app info".
  Future<String> buildAppInfoSummary({
    AppUpdaterService? updater,
  }) async {
    final env = await _readDeviceEnv();
    final ver = updater?.currentVersion ?? '2.2.1';
    final build = updater?.buildNumber ?? '219';
    final brand = (env['brand'] ?? '').toString().trim();
    final model = (env['model'] ?? 'Android').toString().trim();
    final rel = (env['androidRelease'] ?? '').toString().trim();
    final deviceLabel =
        [if (brand.isNotEmpty) brand, model].join(' ').trim();
    return 'Iky v$ver ($build) | $deviceLabel | Android $rel';
  }

  /// Builds the privacy-scrubbed diagnostics JSON map (guaranteed <= 16 KB).
  Future<Map<String, dynamic>> buildDiagnosticsPayload({
    AppUpdaterService? updater,
    SecretStoreService? secrets,
    bool emailConnected = false,
    bool wakeWordOn = false,
    String userNameToScrub = '',
    String userPronunciationToScrub = '',
    List<String> extraBannedTerms = const [],
    String? screenSize,
  }) async {
    final env = await _readDeviceEnv();
    final perms = await _readPermissions(env);
    final perf = PerformanceTracker.instance;
    final view = PlatformDispatcher.instance.views.firstOrNull;
    final screen = screenSize ??
        (view != null
            ? '${(view.physicalSize.width / view.devicePixelRatio).round()}x${(view.physicalSize.height / view.devicePixelRatio).round()}'
            : 'unknown');
    final locale = PlatformDispatcher.instance.locale.toLanguageTag();
    final tzMin = (env['timezoneOffsetMinutes'] as num?)?.toInt() ??
        DateTime.now().timeZoneOffset.inMinutes;
    final freeBytes = (env['freeStorageBytes'] as num?)?.toInt() ?? -1;

    final perfBuckets = <String, dynamic>{};
    for (final s in perf.snapshotBuckets().take(8)) {
      perfBuckets[s.key] = {
        'n': s.frameCount,
        'p50_ms': double.parse(s.totalP50Ms.toStringAsFixed(1)),
        'p90_ms': double.parse(s.totalP90Ms.toStringAsFixed(1)),
        'jank_16_pct': double.parse(s.over16Pct.toStringAsFixed(1)),
        'jank_33_pct': double.parse(s.over33Pct.toStringAsFixed(1)),
      };
    }

    final startupLines = StartupTrace.instance.reportLines.take(12).toList();
    final crash = await CrashReportStore.instance.loadPending();

    final rawPayload = <String, dynamic>{
      'schema': 'iky_diagnostics_v1',
      'generated_at': DateTime.now().toUtc().toIso8601String(),
      'app': {
        'version': updater?.currentVersion ?? '2.2.1',
        'build': updater?.buildNumber ?? '219',
        'version_code': updater?.rawInstalledBuild ?? 219,
        'install_source':
            (env['installSource'] ?? 'GitHub / direct install').toString(),
      },
      'device': {
        'brand': (env['brand'] ?? 'unknown').toString(),
        'model': (env['model'] ?? 'unknown').toString(),
        'android_version': (env['androidRelease'] ?? 'unknown').toString(),
        'abi': (env['abi'] ?? 'unknown').toString(),
        'screen_size': screen,
        'refresh_rate_hz': perf.refreshRateHz.round(),
        'locale': locale,
        'timezone_offset': formatTimezoneOffset(tzMin),
        'free_storage_band': storageBandForBytes(freeBytes),
        'battery_saver': env['batterySaver'] == true,
        'network_type': (env['networkType'] ?? 'unknown').toString(),
      },
      'startup': {
        'summary': startupLines,
      },
      'performance': {
        'auto_smooth_engaged': perf.autoSmoothEngaged,
        'total_frames': perf.totalRecordedFrames,
        'buckets': perfBuckets,
      },
      'latency': LatencyTracker.instance.buildDiagnosticsSummary(maxReplies: 20),
      'updater': {
        'status': updater?.status.name ?? 'unknown',
        'latest_tag': updater?.latestRelease?.tagName,
        'source': updater?.lastCheckSource ?? 'none',
        'http_status': updater?.lastCheckStatusCode,
        'timing_ms': updater?.lastCheckDurationMs,
      },
      'permissions': perms,
      'features': {
        'voice_key_present': secrets?.hasElevenLabs ?? false,
        'gemini_key_present': secrets?.hasGemini ?? false,
        'email_connected': emailConnected,
        'wake_word_on': wakeWordOn,
      },
      if (crash != null) 'pending_crash': crash,
    };

    final banned = <String>[
      if (userNameToScrub.trim().isNotEmpty) userNameToScrub.trim(),
      if (userPronunciationToScrub.trim().isNotEmpty)
        userPronunciationToScrub.trim(),
      ...extraBannedTerms,
    ];
    final scrubbed =
        FeedbackPrivacySanitizer.scrubDeep(rawPayload, bannedTerms: banned)
            as Map<String, dynamic>;

    // Enforce <= 16 KB hard ceiling by trimming verbose lists first
    var encoded = jsonEncode(scrubbed);
    if (utf8.encode(encoded).length > maxDiagnosticsBytes) {
      scrubbed.remove('pending_crash');
      (scrubbed['startup'] as Map<String, dynamic>)['summary'] =
          startupLines.take(4).toList();
      encoded = jsonEncode(scrubbed);
    }
    if (utf8.encode(encoded).length > maxDiagnosticsBytes) {
      (scrubbed['performance'] as Map<String, dynamic>)['buckets'] = {};
    }
    return scrubbed;
  }

  Map<String, dynamic> buildReportEnvelope({
    required String referenceId,
    required FeedbackType type,
    required String userMessage,
    required bool includeDiagnostics,
    Map<String, dynamic>? diagnostics,
    bool includeReportedReply = false,
    String? reportedReplyText,
    bool hasScreenshot = false,
    String userNameToScrub = '',
  }) {
    final banned = userNameToScrub.trim().isNotEmpty
        ? <String>[userNameToScrub.trim()]
        : const <String>[];
    final cleanMsg =
        FeedbackPrivacySanitizer.scrub(userMessage.trim(), bannedTerms: banned);
    return <String, dynamic>{
      'reference_id': referenceId,
      'type': type.wireKey,
      'type_label': type.label,
      'message': cleanMsg.length > 2000 ? cleanMsg.substring(0, 2000) : cleanMsg,
      'has_screenshot': hasScreenshot,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      if (includeReportedReply &&
          reportedReplyText != null &&
          reportedReplyText.trim().isNotEmpty)
        'reported_reply': reportedReplyText.trim().length > 2000
            ? reportedReplyText.trim().substring(0, 2000)
            : reportedReplyText.trim(),
      if (includeDiagnostics && diagnostics != null) 'diagnostics': diagnostics,
    };
  }

  Future<PickedScreenshot?> pickScreenshotCompressed() async {
    if (_skipPlatformInit || kIsWeb || !Platform.isAndroid) return null;
    try {
      final raw = await _systemChannel
          .invokeMapMethod<String, dynamic>('pickImageCompressed');
      if (raw == null || raw['ok'] != true) return null;
      final path = (raw['path'] ?? '').toString();
      if (path.isEmpty) return null;
      return PickedScreenshot(
        path: path,
        name: (raw['name'] ?? 'screenshot.jpg').toString(),
        bytes: (raw['bytes'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return null;
    }
  }

  Future<bool> shareViaSheet({
    required Map<String, dynamic> reportEnvelope,
    PickedScreenshot? screenshot,
    bool addressToDeveloper = false,
  }) async {
    final refId = (reportEnvelope['reference_id'] ?? 'IKY-0000').toString();
    final typeLabel = (reportEnvelope['type_label'] ?? 'Feedback').toString();
    final userMsg = (reportEnvelope['message'] ?? '').toString();
    final prettyJson = const JsonEncoder.withIndent('  ').convert(reportEnvelope);
    final summary = StringBuffer()
      ..writeln('Iky Feedback Report ($refId) — $typeLabel')
      ..writeln(userMsg.isEmpty ? '(No extra message)' : userMsg)
      ..writeln()
      ..writeln('Attached: iky_report_$refId.json');
    final useEmail = addressToDeveloper && hasFeedbackEmail;

    final args = <String, dynamic>{
      'title': 'Iky $typeLabel ($refId)',
      'body': summary.toString().trim(),
      'fileName': 'iky_report_$refId.json',
      'fileContent': prettyJson,
      'mimeType': 'application/json',
      if (useEmail) 'recipientEmail': feedbackEmail,
      if (screenshot != null && screenshot.path.isNotEmpty)
        'imagePath': screenshot.path,
    };

    bool shared = false;
    if (_shareOverride != null) {
      shared = await _shareOverride!(args);
    } else if (!_skipPlatformInit && !kIsWeb && Platform.isAndroid) {
      try {
        shared =
            await _systemChannel.invokeMethod<bool>('shareReportFile', args) ??
                false;
      } catch (_) {
        shared = false;
      }
    }
    if (shared) return true;

    // Fallback to mailto: URI when pre-addressed email share fails/is unavailable.
    if (useEmail) {
      final shortBody = summary.toString().trim();
      final clippedBody =
          shortBody.length > 900 ? shortBody.substring(0, 900) : shortBody;
      final mailUri = Uri(
        scheme: 'mailto',
        path: feedbackEmail,
        queryParameters: {
          'subject': 'Iky $typeLabel ($refId)',
          'body': clippedBody,
        },
      );
      try {
        if (_launchMailtoOverride != null) {
          return await _launchMailtoOverride!(mailUri);
        }
        if (!_skipPlatformInit) {
          return await launchUrl(mailUri, mode: LaunchMode.externalApplication);
        }
      } catch (_) {}
    }
    return false;
  }

  Future<FeedbackSubmitResult> submitFeedback({
    required FeedbackType type,
    required String message,
    required bool includeDiagnostics,
    Map<String, dynamic>? diagnostics,
    bool includeReportedReply = false,
    String? reportedReplyText,
    PickedScreenshot? screenshot,
    String userNameToScrub = '',
    bool preferShareSheet = false,
  }) async {
    final refId = generateReferenceId();
    final envelope = buildReportEnvelope(
      referenceId: refId,
      type: type,
      userMessage: message,
      includeDiagnostics: includeDiagnostics,
      diagnostics: diagnostics,
      includeReportedReply: includeReportedReply,
      reportedReplyText: reportedReplyText,
      hasScreenshot: screenshot != null,
      userNameToScrub: userNameToScrub,
    );

    if (preferShareSheet) {
      final shared = await shareViaSheet(
        reportEnvelope: envelope,
        screenshot: screenshot,
        addressToDeveloper: false,
      );
      return FeedbackSubmitResult(
        openedShareSheet: shared,
        referenceId: refId,
        message: shared
            ? 'Opening share sheet ($refId)'
            : 'Report ready ($refId) — share sheet unavailable here.',
      );
    }

    if (hasDirectEndpoint) {
      // Attempt direct HTTPS POST to configured Cloudflare Worker
      final outcome = await _postEnvelope(envelope, screenshot: screenshot);
      if (outcome == _FeedbackPostStatus.sent) {
        await _recordMyReport(
          id: refId,
          typeLabel: type.label,
          message: message,
          status: FeedbackReportLocalStatus.sent,
        );
        DiagnosticLogService.instance
            .log('Feedback', 'Sent direct report $refId');
        return FeedbackSubmitResult(
          sentDirectly: true,
          referenceId: refId,
          message: 'Thanks! Report $refId sent',
        );
      }

      if (outcome == _FeedbackPostStatus.rateLimited) {
        await _recordMyReport(
          id: refId,
          typeLabel: type.label,
          message: message,
          status: FeedbackReportLocalStatus.failed,
        );
        return FeedbackSubmitResult(
          queuedOffline: false,
          referenceId: refId,
          message:
              'Too many reports sent recently. Please try again in a bit ($refId).',
        );
      }

      if (outcome == _FeedbackPostStatus.conflict) {
        await _recordMyReport(
          id: refId,
          typeLabel: type.label,
          message: message,
          status: FeedbackReportLocalStatus.failed,
        );
        return FeedbackSubmitResult(
          queuedOffline: false,
          referenceId: refId,
          message:
              'This report reference was already used with different details ($refId). Please send again.',
        );
      }

      if (outcome == _FeedbackPostStatus.rejected) {
        await _recordMyReport(
          id: refId,
          typeLabel: type.label,
          message: message,
          status: FeedbackReportLocalStatus.failed,
        );
        return FeedbackSubmitResult(
          queuedOffline: false,
          referenceId: refId,
          message:
              "Couldn't upload report ($refId). Please shorten the message or screenshot and try again.",
        );
      }

      if (outcome == _FeedbackPostStatus.inProgress) {
        await _enqueueOffline(envelope, screenshotPath: screenshot?.path);
        await _recordMyReport(
          id: refId,
          typeLabel: type.label,
          message: message,
          status: FeedbackReportLocalStatus.queued,
        );
        return FeedbackSubmitResult(
          queuedOffline: true,
          referenceId: refId,
          message:
              'Report delivery is still in progress ($refId). Saved to retry automatically.',
        );
      }

      // Queue for automatic retry when offline/timeout/5xx (UI shows Share another way link)
      await _enqueueOffline(envelope, screenshotPath: screenshot?.path);
      await _recordMyReport(
        id: refId,
        typeLabel: type.label,
        message: message,
        status: FeedbackReportLocalStatus.queued,
      );
      return FeedbackSubmitResult(
        queuedOffline: true,
        referenceId: refId,
        message: "Saved offline — we'll retry sending $refId automatically.",
      );
    }

    if (hasFeedbackEmail) {
      final opened = await shareViaSheet(
        reportEnvelope: envelope,
        screenshot: screenshot,
        addressToDeveloper: true,
      );
      return FeedbackSubmitResult(
        openedShareSheet: opened,
        referenceId: refId,
        message: opened
            ? 'Opening email draft to developer ($refId)'
            : 'Report ready ($refId) — email app unavailable here.',
      );
    }

    final shared = await shareViaSheet(
      reportEnvelope: envelope,
      screenshot: screenshot,
      addressToDeveloper: false,
    );
    return FeedbackSubmitResult(
      openedShareSheet: shared,
      referenceId: refId,
      message: shared
          ? 'Opening share sheet ($refId)'
          : 'Report ready ($refId) — share sheet unavailable here.',
    );
  }

  /// Sends a minimal diagnostic test report (for the hidden 7-tap Diagnostics sheet).
  Future<FeedbackSubmitResult> sendTestReport({
    AppUpdaterService? updater,
    SecretStoreService? secrets,
    bool emailConnected = false,
    bool wakeWordOn = false,
  }) async {
    final diag = await buildDiagnosticsPayload(
      updater: updater,
      secrets: secrets,
      emailConnected: emailConnected,
      wakeWordOn: wakeWordOn,
    );
    return submitFeedback(
      type: FeedbackType.other,
      message: 'Test report from Diagnostics',
      includeDiagnostics: true,
      diagnostics: diag,
    );
  }

  Future<_FeedbackPostStatus> _postEnvelope(
    Map<String, dynamic> envelope, {
    PickedScreenshot? screenshot,
  }) async {
    final client = _httpClient ?? http.Client();
    try {
      final payload = Map<String, dynamic>.from(envelope);
      final installId = await _getOrCreateInstallId();
      if (installId.isNotEmpty) {
        payload['install_id'] = installId;
      }
      if (screenshot != null && screenshot.path.isNotEmpty) {
        final f = File(screenshot.path);
        if (f.existsSync() && f.lengthSync() <= maxScreenshotBytes) {
          payload['screenshot_jpeg_base64'] = base64Encode(await f.readAsBytes());
        }
      }
      final resp = await client
          .post(
            submitUri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        return _FeedbackPostStatus.sent;
      }
      if (resp.statusCode == 429) {
        return _FeedbackPostStatus.rateLimited;
      }
      if (resp.statusCode == 409) {
        try {
          final decoded = jsonDecode(resp.body);
          if (decoded is Map && decoded['in_progress'] == true) {
            return _FeedbackPostStatus.inProgress;
          }
        } catch (_) {}
        return _FeedbackPostStatus.conflict;
      }
      if (resp.statusCode == 400 || resp.statusCode == 413) {
        return _FeedbackPostStatus.rejected;
      }
      return _FeedbackPostStatus.failed;
    } catch (_) {
      return _FeedbackPostStatus.failed;
    } finally {
      if (_httpClient == null) client.close();
    }
  }

  Future<void> _enqueueOffline(
    Map<String, dynamic> envelope, {
    String? screenshotPath,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = List<String>.from(prefs.getStringList(_prefQueueKey) ?? const []);
      list.add(jsonEncode({
        'envelope': envelope,
        if (screenshotPath != null) 'screenshot_path': screenshotPath,
      }));
      while (list.length > maxQueueItems) {
        list.removeAt(0);
      }
      await prefs.setStringList(_prefQueueKey, list);
    } catch (_) {}
  }

  Future<int> getPendingQueueCount() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getStringList(_prefQueueKey) ?? const []).length;
    } catch (_) {
      return 0;
    }
  }

  Future<int> retryPendingQueue() async {
    if (!hasDirectEndpoint) return 0;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getStringList(_prefQueueKey) ?? const [];
      if (raw.isEmpty) return 0;
      final remaining = <String>[];
      int sent = 0;
      for (final item in raw) {
        try {
          final decoded = jsonDecode(item) as Map<String, dynamic>;
          final env = Map<String, dynamic>.from(decoded['envelope'] as Map);
          final imgPath = decoded['screenshot_path']?.toString();
          final status = await _postEnvelope(
            env,
            screenshot: imgPath != null && imgPath.isNotEmpty
                ? PickedScreenshot(path: imgPath, name: 'queued.jpg', bytes: 0)
                : null,
          );
          if (status == _FeedbackPostStatus.sent) {
            sent++;
            final rid = (env['reference_id'] ?? '').toString();
            if (rid.isNotEmpty) {
              await _updateMyReportStatus(rid, FeedbackReportLocalStatus.sent);
            }
          } else if (status == _FeedbackPostStatus.conflict ||
              status == _FeedbackPostStatus.rejected) {
            final rid = (env['reference_id'] ?? '').toString();
            if (rid.isNotEmpty) {
              await _updateMyReportStatus(rid, FeedbackReportLocalStatus.failed);
            }
          } else {
            remaining.add(item);
          }
        } catch (_) {}
      }
      await prefs.setStringList(_prefQueueKey, remaining);
      return sent;
    } catch (_) {
      return 0;
    }
  }
}
