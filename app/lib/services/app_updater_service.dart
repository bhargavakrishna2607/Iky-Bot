import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'diagnostic_log_service.dart';
import 'local_notification_service.dart';

enum UpdateCheckStatus {
  idle,
  checking,
  upToDate,
  updateAvailable,
  aheadOfLatest,
  noReleases,
  offline,
  rateLimited,
  unknown,
}

enum ApkDownloadStage {
  idle,
  downloading,
  verifying,
  readyToInstall,
  needsInstallPermission,
  installing,
  error,
}

class ReleaseAsset {
  final String name;
  final String downloadUrl;
  final int sizeBytes;

  const ReleaseAsset({
    required this.name,
    required this.downloadUrl,
    this.sizeBytes = 0,
  });

  factory ReleaseAsset.fromJson(Map<String, dynamic> json) {
    return ReleaseAsset(
      name: (json['name'] ?? '').toString(),
      downloadUrl: (json['browser_download_url'] ?? '').toString(),
      sizeBytes: (json['size'] as num?)?.toInt() ?? 0,
    );
  }
}

class ReleaseInfo {
  final String tagName;
  final String version;
  final int? buildNumber;
  final String releaseNotes;
  final String htmlUrl;
  final List<ReleaseAsset> assets;

  const ReleaseInfo({
    required this.tagName,
    required this.version,
    this.buildNumber,
    required this.releaseNotes,
    required this.htmlUrl,
    this.assets = const [],
  });

  String get versionKey =>
      buildNumber != null ? '$version+$buildNumber' : version;

  factory ReleaseInfo.fromGitHubJson(Map<String, dynamic> json) {
    final rawTag = (json['tag_name'] ?? '').toString().trim();
    final parsed = AppUpdaterService.parseVersionAndBuild(
      rawTag,
      body: (json['body'] ?? '').toString(),
    );
    final rawNotes = (json['body'] ?? '').toString();
    final htmlUrl = (json['html_url'] ?? AppUpdaterService.releasesPageUrl)
        .toString()
        .trim();
    final rawAssets = (json['assets'] as List<dynamic>? ?? []);
    final assets = rawAssets
        .whereType<Map>()
        .map((a) => ReleaseAsset.fromJson(Map<String, dynamic>.from(a)))
        .where((a) => a.name.isNotEmpty && a.downloadUrl.isNotEmpty)
        .toList();
    return ReleaseInfo(
      tagName: rawTag,
      version: parsed.version,
      buildNumber: parsed.buildNumber,
      releaseNotes: AppUpdaterService.plainTextSummary(rawNotes, maxLines: 12),
      htmlUrl: htmlUrl.isNotEmpty ? htmlUrl : AppUpdaterService.releasesPageUrl,
      assets: assets,
    );
  }
}

/// Token-free GitHub Releases updater against `bhargavakrishna2607/Iky-Bot`.
/// Checks silently on startup (max once per 6h) and via 12h WorkManager task,
/// deduplicates update notifications per version, downloads ABI-matched APKs
/// with progress + SHA-256 verification against SHA256SUMS.txt, and installs
/// via Android FileProvider.
class AppUpdaterService extends ChangeNotifier {
  static const String githubRepo = 'bhargavakrishna2607/Iky-Bot';
  static const String latestReleaseApiUrl =
      'https://api.github.com/repos/$githubRepo/releases/latest';
  static const String releasesPageUrl =
      'https://github.com/$githubRepo/releases/latest';
  static const String latestJsonUrl =
      'https://github.com/$githubRepo/releases/latest/download/latest.json';

  static String releaseAssetDownloadUrl(String tag, String fileName) =>
      'https://github.com/$githubRepo/releases/download/$tag/$fileName';

  static const Duration cacheTtl = Duration(hours: 6);
  static const Duration autoCheckInterval = Duration(hours: 6);
  static const Duration remindLaterDuration = Duration(days: 2);

  static const MethodChannel _systemChannel = MethodChannel('iky/system');

  static const String _prefCacheJson = 'iky_updater_cached_json';
  static const String _prefCacheStatus = 'iky_updater_cached_status';
  static const String _prefCacheAtMs = 'iky_updater_cached_at_ms';
  static const String _prefLastCheckedAtMs = 'iky_updater_last_checked_at_ms';
  static const String _prefAutoCheckedAtMs = 'iky_updater_auto_checked_at_ms';
  static const String _prefDismissedVersion = 'iky_updater_dismissed_version';
  static const String _prefSkippedVersion = 'iky_updater_skipped_version';
  static const String _prefRemindUntilMs = 'iky_updater_remind_until_ms';
  static const String _prefNotifiedVersion = 'iky_updater_notified_version';
  static const String _prefLastSeenVersion = 'iky_last_seen_app_version';
  static const String _prefWhatsNewShownPrefix = 'iky_whats_new_shown_';

  static const String default209ReleaseNotes =
      '• Iky Live full-screen voice mode with live waveform & tap-to-interrupt\n'
      '• Edit, copy & regenerate messages in Chat with compact markdown\n'
      '• Dedicated Reminders tab so deleted reminders never come back\n'
      '• Faster replies & shorter spoken summaries\n'
      '• Lock screen voice action, optional Hey Iky wake word & smarter mic';

  static const String downloadInstallHint =
      'When the download finishes, open it and tap Install. Android may ask you to allow installs from this source.';

  final bool _skipPlatformInit;
  final String? _versionOverride;
  final int? _buildNumberOverride;
  final String? _apiUrlOverride;
  final http.Client? _httpClient;
  final Future<bool> Function(Uri uri)? _launchUrlOverride;
  final List<String>? _supportedAbisOverride;
  final DateTime Function() _now;
  final Future<bool> Function(String version)? _notifyUpdateOverride;
  final Future<Directory> Function()? _cacheDirOverride;
  final Future<bool> Function()? _canInstallOverride;
  final Future<bool> Function()? _openInstallSettingsOverride;
  final Future<bool> Function(String path)? _installApkOverride;

  String _currentVersion = '2.2.4';
  String _buildNumber = '222';
  int _rawInstalledBuild = 222;
  UpdateCheckStatus _status = UpdateCheckStatus.idle;
  ReleaseInfo? _latestRelease;
  String? _dismissedVersion;
  String? _skippedVersion;
  int _remindUntilMs = 0;
  String? _cachedChecksumText;
  String? _downloadHint;

  ApkDownloadStage _downloadStage = ApkDownloadStage.idle;
  double _downloadProgress = 0.0;
  String? _downloadedApkPath;
  String? _downloadedAssetName;
  String? _downloadError;
  bool _shouldShowWhatsNew = false;

  /// Normalizes Flutter ABI-split Android versionCodes (e.g. `2208 -> 208`,
  /// `1209 -> 209`) while keeping already-normalized build numbers intact.
  static int normalizeBuildNumber(int raw) {
    if (raw >= 1000) return raw % 1000;
    return raw;
  }

  AppUpdaterService({
    bool skipPlatformInit = false,
    String? versionOverride,
    int? buildNumberOverride,
    String? apiUrlOverride,
    http.Client? httpClient,
    Future<bool> Function(Uri uri)? launchUrlOverride,
    List<String>? supportedAbisOverride,
    DateTime Function()? nowOverride,
    Future<bool> Function(String version)? notifyUpdateOverride,
    Future<Directory> Function()? cacheDirOverride,
    Future<bool> Function()? canInstallOverride,
    Future<bool> Function()? openInstallSettingsOverride,
    Future<bool> Function(String path)? installApkOverride,
  })  : _skipPlatformInit = skipPlatformInit,
        _versionOverride = versionOverride,
        _buildNumberOverride = buildNumberOverride,
        _apiUrlOverride = apiUrlOverride,
        _httpClient = httpClient,
        _launchUrlOverride = launchUrlOverride,
        _supportedAbisOverride = supportedAbisOverride,
        _now = nowOverride ?? DateTime.now,
        _notifyUpdateOverride = notifyUpdateOverride,
        _cacheDirOverride = cacheDirOverride,
        _canInstallOverride = canInstallOverride,
        _openInstallSettingsOverride = openInstallSettingsOverride,
        _installApkOverride = installApkOverride {
    if (versionOverride != null && versionOverride.trim().isNotEmpty) {
      final parsed = parseVersionAndBuild(versionOverride);
      _currentVersion = parsed.version;
      if (parsed.buildNumber != null) {
        _rawInstalledBuild = parsed.buildNumber!;
        _buildNumber = normalizeBuildNumber(parsed.buildNumber!).toString();
      }
    }
    if (buildNumberOverride != null) {
      _rawInstalledBuild = buildNumberOverride;
      _buildNumber = normalizeBuildNumber(buildNumberOverride).toString();
    }
  }

  String get currentVersion => _currentVersion;
  String get buildNumber => _buildNumber;
  int get rawInstalledBuild => _rawInstalledBuild;
  int get currentBuildInt => int.tryParse(_buildNumber.trim()) ?? 0;
  String _lastCheckSource = 'none';
  int? _lastCheckStatusCode;
  int? _lastCheckDurationMs;
  int? _lastCheckedAtMs;
  final List<String> _lastCheckDetails = [];
  String get lastCheckSource => _lastCheckSource;
  int? get lastCheckStatusCode => _lastCheckStatusCode;
  int? get lastCheckDurationMs => _lastCheckDurationMs;
  DateTime? get lastCheckedAt => _lastCheckedAtMs != null && _lastCheckedAtMs! > 0
      ? DateTime.fromMillisecondsSinceEpoch(_lastCheckedAtMs!)
      : null;
  String get lastCheckDetailsText => _lastCheckDetails.isEmpty
      ? 'No update check recorded yet.'
      : _lastCheckDetails.join('\n');
  UpdateCheckStatus get status => _status;
  ReleaseInfo? get latestRelease => _latestRelease;
  String? get downloadHint => _downloadHint;
  String? get cachedChecksumText => _cachedChecksumText;

  ApkDownloadStage get downloadStage => _downloadStage;
  double get downloadProgress => _downloadProgress;
  String? get downloadedApkPath => _downloadedApkPath;
  String? get downloadedAssetName => _downloadedAssetName;
  String? get downloadError => _downloadError;
  bool get isVersionSkipped =>
      _latestRelease != null && _skippedVersion == _latestRelease!.version;
  bool get shouldShowWhatsNew => _shouldShowWhatsNew;

  String get whatsNewNotes {
    if (_latestRelease != null &&
        _latestRelease!.version == _currentVersion &&
        _latestRelease!.releaseNotes.trim().isNotEmpty) {
      return _latestRelease!.releaseNotes;
    }
    return default209ReleaseNotes;
  }

  bool get hasAvailableUpdate =>
      _status == UpdateCheckStatus.updateAvailable && _latestRelease != null;

  bool get showSettingsDot => hasAvailableUpdate && !isVersionSkipped;

  bool get showHomeBanner =>
      hasAvailableUpdate &&
      !isVersionSkipped &&
      _dismissedVersion != _latestRelease!.version &&
      _now().millisecondsSinceEpoch >= _remindUntilMs;

  ReleaseAsset? get checksumAsset {
    final assets = _latestRelease?.assets;
    if (assets == null) return null;
    for (final a in assets) {
      if (a.name.toUpperCase() == 'SHA256SUMS.TXT') return a;
    }
    return null;
  }

  String get statusMessage {
    switch (_status) {
      case UpdateCheckStatus.idle:
        return 'Tap Check for updates to see if a newer build is available.';
      case UpdateCheckStatus.checking:
        return 'Checking...';
      case UpdateCheckStatus.upToDate:
        return "You're on the latest version (v$_currentVersion).";
      case UpdateCheckStatus.updateAvailable:
        final latest = _latestRelease?.version ?? '';
        final b = _latestRelease?.buildNumber;
        final suffix = b != null ? ' (build $b)' : '';
        return 'Version $latest$suffix is available (you have $_currentVersion)';
      case UpdateCheckStatus.aheadOfLatest:
        return "You're on a newer build than the latest release.";
      case UpdateCheckStatus.noReleases:
        return 'Release not found yet.';
      case UpdateCheckStatus.offline:
        return "You're offline or GitHub couldn't be reached. Check your connection.";
      case UpdateCheckStatus.rateLimited:
        return 'GitHub rate limit reached. Open the release page or try again shortly.';
      case UpdateCheckStatus.unknown:
        return "Couldn't read release version info right now.";
    }
  }

  Future<void> initialize() async {
    if (!_skipPlatformInit) {
      if (_versionOverride == null) {
        try {
          final info = await PackageInfo.fromPlatform();
          if (info.version.isNotEmpty) {
            _currentVersion = normalizeVersion(info.version);
          }
          if (_buildNumberOverride == null && info.buildNumber.isNotEmpty) {
            final parsedRaw = int.tryParse(info.buildNumber.trim());
            if (parsedRaw != null) {
              _rawInstalledBuild = parsedRaw;
              _buildNumber = normalizeBuildNumber(parsedRaw).toString();
            } else {
              _buildNumber = info.buildNumber;
            }
          }
        } catch (_) {}
      }
      try {
        final prefs = await SharedPreferences.getInstance();
        _dismissedVersion = prefs.getString(_prefDismissedVersion);
        _skippedVersion = prefs.getString(_prefSkippedVersion);
        _remindUntilMs = prefs.getInt(_prefRemindUntilMs) ?? 0;

        final lastSeen = prefs.getString(_prefLastSeenVersion);
        final onboardingDone = prefs.getBool('iky_onboarding_done') ?? false;
        final shownThisVer =
            prefs.getBool('$_prefWhatsNewShownPrefix$_currentVersion') ?? false;
        if (!shownThisVer &&
            onboardingDone &&
            ((lastSeen != null &&
                    lastSeen.isNotEmpty &&
                    lastSeen != _currentVersion) ||
                lastSeen == null)) {
          _shouldShowWhatsNew = true;
        } else if (lastSeen == null && !onboardingDone) {
          await prefs.setString(_prefLastSeenVersion, _currentVersion);
          await prefs.setBool('$_prefWhatsNewShownPrefix$_currentVersion', true);
        }

        final cachedJson = prefs.getString(_prefCacheJson);
        final cachedAtMs = prefs.getInt(_prefCacheAtMs) ?? 0;
        final lastCheckedMs = prefs.getInt(_prefLastCheckedAtMs);
        if (lastCheckedMs != null && lastCheckedMs > 0) {
          _lastCheckedAtMs = lastCheckedMs;
        } else if (cachedAtMs > 0) {
          _lastCheckedAtMs = cachedAtMs;
        }
        final cachedStatus = prefs.getInt(_prefCacheStatus);
        final age = _now()
            .difference(DateTime.fromMillisecondsSinceEpoch(cachedAtMs));
        if (age <= cacheTtl && cachedJson != null && cachedJson.isNotEmpty) {
          _applyCachedPayload(_decodeJsonObject(cachedJson));
        } else if (age <= cacheTtl && cachedStatus == 404) {
          _status = UpdateCheckStatus.noReleases;
        }
      } catch (e) {
        _recordDiag('cache_init_error', '$e');
      }
    }
    notifyListeners();
  }

  static Map<String, dynamic> _decodeJsonObject(String raw) {
    final clean = raw.startsWith('\uFEFF') ? raw.substring(1) : raw;
    return jsonDecode(clean.trim()) as Map<String, dynamic>;
  }

  void _applyCachedPayload(Map<String, dynamic> decoded) {
    if (decoded.containsKey('apks') &&
        (decoded.containsKey('versionName') || decoded.containsKey('version'))) {
      final parsed = parseLatestJson(decoded);
      if (parsed.info.version.isNotEmpty) {
        if (parsed.checksumsText.isNotEmpty) {
          _cachedChecksumText = parsed.checksumsText;
        }
        _applyReleaseInfo(parsed.info);
        return;
      }
    }
    _applyReleaseJson(decoded);
  }

  void _recordDiag(String step, String detail) {
    final line = '$step -> $detail';
    _lastCheckDetails.add(line);
    DiagnosticLogService.instance.log('Updater', line);
  }

  Future<void> markWhatsNewSeen() async {
    _shouldShowWhatsNew = false;
    notifyListeners();
    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_prefLastSeenVersion, _currentVersion);
        await prefs.setBool('$_prefWhatsNewShownPrefix$_currentVersion', true);
      } catch (_) {}
    }
  }

  static ({String version, int? buildNumber}) parseVersionAndBuild(
    String rawTag, {
    String body = '',
  }) {
    var clean = rawTag.trim();
    if (clean.startsWith('v') || clean.startsWith('V')) {
      clean = clean.substring(1);
    }
    int? buildNum;
    final plusIdx = clean.indexOf('+');
    if (plusIdx != -1) {
      final afterPlus = clean.substring(plusIdx + 1).trim();
      buildNum = int.tryParse(
        RegExp(r'^(\d+)').firstMatch(afterPlus)?.group(1) ?? '',
      );
      clean = clean.substring(0, plusIdx);
    }
    final dashIdx = clean.indexOf('-');
    if (dashIdx != -1) {
      final suffix = clean.substring(dashIdx + 1);
      buildNum ??= int.tryParse(
        RegExp(r'build[._-]?(\d+)', caseSensitive: false)
                .firstMatch(suffix)
                ?.group(1) ??
            '',
      );
      clean = clean.substring(0, dashIdx);
    }
    if (buildNum == null && body.isNotEmpty) {
      final m = RegExp(
        r'(?:build(?:\s*number)?\s*[:#]\s*|\(\s*build\s+)(\d{2,})',
        caseSensitive: false,
      ).firstMatch(body);
      if (m != null) {
        buildNum = int.tryParse(m.group(1)!);
      }
    }
    return (version: clean.trim(), buildNumber: buildNum);
  }

  /// Strips leading "v", build metadata (+...), and prerelease tags (-...).
  static String normalizeVersion(String raw) {
    return parseVersionAndBuild(raw).version;
  }

  static List<int>? parseSemver(String raw) {
    final norm = normalizeVersion(raw);
    final match = RegExp(r'^(\d+)\.(\d+)(?:\.(\d+))?$').firstMatch(norm);
    if (match == null) return null;
    final major = int.tryParse(match.group(1)!);
    final minor = int.tryParse(match.group(2)!);
    final patch = int.tryParse(match.group(3) ?? '0');
    if (major == null || minor == null || patch == null) return null;
    return [major, minor, patch];
  }

  /// Returns `< 0` if `a < b`, `0` if equal, `> 0` if `a > b`, `null` if unparsable.
  static int? compareSemver(String a, String b) {
    final pa = parseSemver(a);
    final pb = parseSemver(b);
    if (pa == null || pb == null) return null;
    for (int i = 0; i < 3; i++) {
      if (pa[i] != pb[i]) return pa[i] - pb[i];
    }
    return 0;
  }

  /// Compares semantic version first, then normalized build numbers if versions match.
  static int? compareVersionAndBuild(
    String currentVer,
    int currentBuild,
    String targetRawTag, {
    String targetBody = '',
  }) {
    final parsed = parseVersionAndBuild(targetRawTag, body: targetBody);
    final semCmp = compareSemver(currentVer, parsed.version);
    if (semCmp == null) return null;
    if (semCmp != 0) return semCmp;
    final normCurrent = normalizeBuildNumber(currentBuild);
    if (parsed.buildNumber != null && normCurrent > 0) {
      final normTarget = normalizeBuildNumber(parsed.buildNumber!);
      return normCurrent.compareTo(normTarget);
    }
    return 0;
  }

  static const String fallbackReleaseNotes = 'Bug fixes and improvements.';

  /// Cleans release notes by removing GitHub "Full Changelog" lines, raw URLs,
  /// markdown syntax, and bullet artifacts. Returns [fallbackReleaseNotes] if
  /// nothing meaningful remains.
  static String plainTextSummary(String markdown, {int maxLines = 5}) {
    final lines = <String>[];
    for (final raw in markdown.replaceAll('\r\n', '\n').split('\n')) {
      var line = raw.trim();
      if (line.isEmpty) continue;
      if (RegExp(r'full\s+changelog', caseSensitive: false).hasMatch(line)) {
        continue;
      }
      // Convert [label](url) to label, then strip raw URLs
      line = line.replaceAllMapped(
        RegExp(r'\[([^\]]+)\]\(https?://[^)\s]+\)'),
        (m) => m.group(1) ?? '',
      );
      line = line.replaceAll(RegExp(r'https?://\S+'), '');
      // Strip horizontal rules, headings, blockquotes, list bullets, and formatting markers
      if (RegExp(r'^[-*_]{3,}$').hasMatch(line)) continue;
      line = line
          .replaceAll(RegExp(r'^\s*>+\s*'), '')
          .replaceAll(RegExp(r'^\s*#{1,6}\s*'), '')
          .replaceAll(RegExp(r'^\s*[-*•+]+\s*'), '')
          .replaceAll(RegExp(r'^\s*\d+[.)]\s*'), '')
          .replaceAll('**', '')
          .replaceAll('__', '')
          .replaceAll('~~', '')
          .replaceAll('`', '')
          .replaceAll('*', '')
          .replaceAll(RegExp(r'\s{2,}'), ' ')
          .trim();
      // Drop lines that have no alphanumeric words left (e.g. dangling ":" or bullets)
      if (!RegExp(r'[A-Za-z0-9]').hasMatch(line)) continue;
      lines.add(line);
      if (lines.length >= maxLines) break;
    }
    if (lines.isEmpty) return fallbackReleaseNotes;
    return lines.join('\n');
  }

  /// Parses SHA-256 hex digest matching [assetName] from a `SHA256SUMS.txt` body.
  static String? parseExpectedSha256(String? sumsText, String assetName) {
    if (sumsText == null || sumsText.trim().isEmpty) return null;
    final cleanAsset = p.basename(assetName).toLowerCase();
    for (final rawLine in sumsText.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final m = RegExp(r'^([a-fA-F0-9]{64})\s+\*?(.+)$').firstMatch(line);
      if (m != null) {
        final hash = m.group(1)!.toLowerCase();
        final file = p.basename(m.group(2)!.trim()).toLowerCase();
        if (file == cleanAsset) return hash;
      }
    }
    // Single-line SHA fallback
    final single = RegExp(r'\b([a-fA-F0-9]{64})\b').firstMatch(sumsText);
    if (sumsText.trim().split('\n').length == 1 && single != null) {
      return single.group(1)!.toLowerCase();
    }
    return null;
  }

  /// Picks the matching `.apk` asset for the device ABI, falling back to a
  /// universal `.apk` if present, and NEVER offering `armeabi-v7a` over an
  /// `arm64` install/device.
  static ReleaseAsset? selectApkAsset(
    List<ReleaseAsset> assets,
    List<String> supportedAbis,
  ) {
    final apks = assets
        .where((a) => a.name.toLowerCase().endsWith('.apk'))
        .toList();
    if (apks.isEmpty) return null;

    final lowerAbis =
        supportedAbis.map((a) => a.toLowerCase().trim()).toList();
    final prefersArm64 = lowerAbis.any((a) => a.contains('arm64'));

    for (final abi in lowerAbis) {
      if (prefersArm64 &&
          (abi.startsWith('armeabi') || abi.contains('v7a'))) {
        continue;
      }
      for (final asset in apks) {
        final name = asset.name.toLowerCase();
        if (name.contains(abi)) return asset;
        if (abi.startsWith('arm64') && name.contains('arm64-v8a')) {
          return asset;
        }
        if (!prefersArm64 &&
            abi.startsWith('armeabi') &&
            name.contains('armeabi-v7a')) {
          return asset;
        }
      }
    }

    if (apks.length == 1) {
      final onlyName = apks.first.name.toLowerCase();
      if (prefersArm64 &&
          (onlyName.contains('armeabi') || onlyName.contains('v7a'))) {
        return null;
      }
      return apks.first;
    }
    return null;
  }

  Future<List<String>> _getDeviceAbis() async {
    if (_supportedAbisOverride != null) return _supportedAbisOverride!;
    if (_skipPlatformInit || kIsWeb || !Platform.isAndroid) {
      return const ['arm64-v8a', 'armeabi-v7a'];
    }
    // If installed binary came from an arm64 split APK (versionCode 2000..2999),
    // restrict selection to arm64-v8a only.
    final installedIsArm64Split =
        _rawInstalledBuild >= 2000 && _rawInstalledBuild < 3000;
    try {
      final androidInfo = await DeviceInfoPlugin().androidInfo;
      if (androidInfo.supportedAbis.isNotEmpty) {
        if (installedIsArm64Split) {
          final arm64Only = androidInfo.supportedAbis
              .where((a) => a.toLowerCase().contains('arm64'))
              .toList();
          if (arm64Only.isNotEmpty) return arm64Only;
        }
        return androidInfo.supportedAbis;
      }
    } catch (_) {}
    if (installedIsArm64Split) return const ['arm64-v8a'];
    return const ['arm64-v8a', 'armeabi-v7a'];
  }

  /// Builds a [ReleaseInfo] and checksum table from a `latest.json` release manifest.
  static ({ReleaseInfo info, String checksumsText}) parseLatestJson(
    Map<String, dynamic> decoded, {
    String? tagOverride,
  }) {
    final verName = normalizeVersion(
      (decoded['versionName'] ?? decoded['version'] ?? '').toString(),
    );
    final buildNum = (decoded['build'] as num?)?.toInt();
    final rawTag = (tagOverride != null && tagOverride.trim().isNotEmpty)
        ? tagOverride.trim()
        : (verName.isNotEmpty ? 'v$verName' : '');
    final notes = plainTextSummary(
      (decoded['notes'] ?? decoded['body'] ?? '').toString(),
      maxLines: 12,
    );
    final assets = <ReleaseAsset>[];
    final sumLines = <String>[];
    final apks = decoded['apks'];
    if (apks is Map) {
      apks.forEach((abiKey, val) {
        if (val is Map) {
          final name = (val['name'] ?? '').toString().trim();
          final sha = (val['sha256'] ?? '').toString().trim().toLowerCase();
          if (name.isNotEmpty) {
            final dlUrl = (val['url'] ?? '').toString().trim().isNotEmpty
                ? (val['url'] as String).trim()
                : releaseAssetDownloadUrl(rawTag, name);
            assets.add(ReleaseAsset(
              name: name,
              downloadUrl: dlUrl,
              sizeBytes: (val['size'] as num?)?.toInt() ?? 0,
            ));
            if (sha.isNotEmpty) {
              sumLines.add('$sha  $name');
            }
          }
        }
      });
    }
    if (sumLines.isNotEmpty) {
      assets.add(ReleaseAsset(
        name: 'SHA256SUMS.txt',
        downloadUrl: releaseAssetDownloadUrl(rawTag, 'SHA256SUMS.txt'),
      ));
    }
    final info = ReleaseInfo(
      tagName: buildNum != null ? '$rawTag+$buildNum' : rawTag,
      version: verName,
      buildNumber: buildNum,
      releaseNotes: notes,
      htmlUrl: rawTag.isNotEmpty
          ? 'https://github.com/$githubRepo/releases/tag/$rawTag'
          : releasesPageUrl,
      assets: assets,
    );
    return (info: info, checksumsText: sumLines.join('\n'));
  }

  /// Extracts a release tag (e.g. `v2.1.0`) from a GitHub `/releases/latest` Location URL.
  static String? extractTagFromLocation(String? location) {
    if (location == null || location.trim().isEmpty) return null;
    final m = RegExp(r'/releases/tag/([^/?#]+)').firstMatch(location.trim());
    if (m == null) return null;
    return Uri.decodeComponent(m.group(1)!).trim();
  }

  String get bestDownloadUrl {
    final rel = _latestRelease;
    if (rel != null) {
      final apk = selectApkAsset(rel.assets, const ['arm64-v8a']);
      if (apk != null && apk.downloadUrl.isNotEmpty) return apk.downloadUrl;
      if (rel.htmlUrl.isNotEmpty) return rel.htmlUrl;
    }
    return releasesPageUrl;
  }

  void _applyReleaseInfo(ReleaseInfo info, {String rawBody = ''}) {
    _latestRelease = info;
    final cmp = compareVersionAndBuild(
      _currentVersion,
      currentBuildInt,
      info.tagName,
      targetBody: rawBody,
    );
    if (cmp == null) {
      _status = UpdateCheckStatus.unknown;
    } else if (cmp < 0) {
      _status = UpdateCheckStatus.updateAvailable;
    } else if (cmp > 0) {
      _status = UpdateCheckStatus.aheadOfLatest;
    } else {
      _status = UpdateCheckStatus.upToDate;
    }
  }

  void _applyReleaseJson(Map<String, dynamic> decoded) {
    final info = ReleaseInfo.fromGitHubJson(decoded);
    _applyReleaseInfo(info, rawBody: (decoded['body'] ?? '').toString());
  }

  void _applyTagOnlyFallback(String discoveredTag) {
    final parsed = parseVersionAndBuild(discoveredTag);
    final ver = parsed.version;
    final assets = ver.isNotEmpty
        ? <ReleaseAsset>[
            ReleaseAsset(
              name: 'IkyBot-$ver-arm64-v8a.apk',
              downloadUrl: releaseAssetDownloadUrl(
                discoveredTag,
                'IkyBot-$ver-arm64-v8a.apk',
              ),
            ),
            ReleaseAsset(
              name: 'IkyBot-$ver-armeabi-v7a.apk',
              downloadUrl: releaseAssetDownloadUrl(
                discoveredTag,
                'IkyBot-$ver-armeabi-v7a.apk',
              ),
            ),
            ReleaseAsset(
              name: 'SHA256SUMS.txt',
              downloadUrl: releaseAssetDownloadUrl(
                discoveredTag,
                'SHA256SUMS.txt',
              ),
            ),
          ]
        : const <ReleaseAsset>[];
    final fallbackInfo = ReleaseInfo(
      tagName: discoveredTag,
      version: ver,
      buildNumber: parsed.buildNumber,
      releaseNotes: '',
      htmlUrl: 'https://github.com/$githubRepo/releases/tag/$discoveredTag',
      assets: assets,
    );
    _applyReleaseInfo(fallbackInfo);
    _lastCheckSource = 'head_redirect_only';
  }

  /// Checks for updates without hitting the GitHub REST API rate limit by default:
  /// (a) HEAD `/releases/latest` (no redirect follow) to read Location tag;
  /// (b) GET `/releases/latest/download/latest.json`;
  /// (c) Fall back to GitHub REST API only if `latest.json` is missing/unavailable.
  Future<UpdateCheckStatus> checkForUpdates({
    bool forceRefresh = false,
    LocalNotificationService? notificationService,
  }) async {
    if (!forceRefresh && !_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final cachedAtMs = prefs.getInt(_prefCacheAtMs) ?? 0;
        final age = _now()
            .difference(DateTime.fromMillisecondsSinceEpoch(cachedAtMs));
        if (age < cacheTtl) {
          final cachedJson = prefs.getString(_prefCacheJson);
          final cachedStatus = prefs.getInt(_prefCacheStatus);
          if (cachedJson != null && cachedJson.isNotEmpty) {
            _applyCachedPayload(_decodeJsonObject(cachedJson));
            _lastCheckSource = 'cache';
            notifyListeners();
            return _status;
          }
          if (cachedStatus == 404) {
            _status = UpdateCheckStatus.noReleases;
            _lastCheckSource = 'cache';
            notifyListeners();
            return _status;
          }
        }
      } catch (_) {}
    }

    _status = UpdateCheckStatus.checking;
    _downloadHint = null;
    _lastCheckDetails.clear();
    _lastCheckSource = 'none';
    _lastCheckStatusCode = null;
    final overallSw = Stopwatch()..start();
    notifyListeners();

    final client = _httpClient ?? http.Client();
    String? discoveredTag;
    final uaHeaders = {'User-Agent': 'IkyBot-Android/$_currentVersion'};
    bool resolved = false;

    try {
      // If a test explicitly passed an apiUrlOverride, skip web HEAD/latest.json
      // and query that override URL directly.
      if (_apiUrlOverride == null) {
        // (a) HEAD releases/latest WITHOUT following redirects
        final headSw = Stopwatch()..start();
        try {
          final headReq = http.Request('HEAD', Uri.parse(releasesPageUrl))
            ..followRedirects = false
            ..headers.addAll(uaHeaders);
          final headResp =
              await client.send(headReq).timeout(const Duration(seconds: 8));
          headSw.stop();
          await headResp.stream.drain<void>();
          final loc =
              headResp.headers['location'] ?? headResp.headers['Location'];
          final etag = headResp.headers['etag'] ?? '';
          _lastCheckStatusCode = headResp.statusCode;
          _lastCheckDetails.add(
            'HEAD releases/latest -> HTTP ${headResp.statusCode} (${headSw.elapsedMilliseconds}ms)'
            '${loc != null ? ' loc=$loc' : ''}'
            '${etag.isNotEmpty ? ' etag=$etag' : ''}',
          );
          if (_isRedirectStatus(headResp.statusCode)) {
            discoveredTag = extractTagFromLocation(loc);
            if (discoveredTag != null) {
              _lastCheckSource = 'head_redirect';
            }
          } else if (headResp.statusCode == 404) {
            _latestRelease = null;
            _status = UpdateCheckStatus.noReleases;
            _lastCheckSource = 'head_redirect';
            resolved = true;
          }
        } on TimeoutException {
          headSw.stop();
          _lastCheckDetails
              .add('HEAD releases/latest -> timeout (${headSw.elapsedMilliseconds}ms)');
        } on SocketException catch (e) {
          _lastCheckDetails.add('HEAD releases/latest -> socket (${e.message})');
          _status = UpdateCheckStatus.offline;
          _lastCheckSource = 'head_redirect';
          resolved = true;
        } catch (e) {
          _recordDiag('HEAD releases/latest', '${e.runtimeType}: $e');
        }

        // (b) GET latest.json asset (no API rate limit)
        if (!resolved) {
          final jsonSw = Stopwatch()..start();
          final jsonUri = Uri.parse(
            discoveredTag != null
                ? releaseAssetDownloadUrl(discoveredTag, 'latest.json')
                : latestJsonUrl,
          );
          try {
            final jsonResp = await _getFollowingRedirects(
              client,
              jsonUri,
              headers: uaHeaders,
              timeout: const Duration(seconds: 8),
            );
            jsonSw.stop();
            final etag = jsonResp.headers['etag'] ?? '';
            _lastCheckStatusCode = jsonResp.statusCode;
            _lastCheckDetails.add(
              'GET latest.json -> HTTP ${jsonResp.statusCode} (${jsonSw.elapsedMilliseconds}ms)'
              '${etag.isNotEmpty ? ' etag=$etag' : ''}',
            );
            if (jsonResp.statusCode == 200) {
              final decoded = _decodeJsonObject(jsonResp.body);
              final parsed = parseLatestJson(
                decoded,
                tagOverride: discoveredTag,
              );
              if (parsed.info.version.isNotEmpty) {
                if (parsed.checksumsText.isNotEmpty) {
                  _cachedChecksumText = parsed.checksumsText;
                }
                _applyReleaseInfo(parsed.info);
                _lastCheckSource = 'latest_json';
                resolved = true;
                if (!_skipPlatformInit) {
                  try {
                    final prefs = await SharedPreferences.getInstance();
                    await prefs.setString(_prefCacheJson, jsonResp.body);
                    await prefs.setInt(_prefCacheStatus, 200);
                    await prefs.setInt(
                      _prefCacheAtMs,
                      _now().millisecondsSinceEpoch,
                    );
                  } catch (_) {}
                }
              } else {
                _recordDiag(
                  'GET latest.json',
                  'parsed empty versionName from keys=${decoded.keys.toList()}',
                );
              }
            }
          } on TimeoutException {
            jsonSw.stop();
            _recordDiag(
              'GET latest.json',
              'timeout (${jsonSw.elapsedMilliseconds}ms)',
            );
          } on SocketException catch (e) {
            _recordDiag('GET latest.json', 'socket (${e.message})');
            _status = UpdateCheckStatus.offline;
            _lastCheckSource = 'latest_json';
            resolved = true;
          } catch (e) {
            _recordDiag('GET latest.json', '${e.runtimeType}: $e');
          }
        }
      }

      // (c) Fallback to GitHub REST API if latest.json is missing or apiUrlOverride set
      if (!resolved) {
        try {
          final apiSw = Stopwatch()..start();
          final resp = await _getFollowingRedirects(
            client,
            Uri.parse(_apiUrlOverride ?? latestReleaseApiUrl),
            headers: {
              'Accept': 'application/vnd.github+json',
              ...uaHeaders,
            },
            timeout: const Duration(seconds: 10),
          );
          apiSw.stop();
          final rem = resp.headers['x-ratelimit-remaining'] ?? '';
          final etag = resp.headers['etag'] ?? '';
          _lastCheckSource = 'github_api';
          _lastCheckStatusCode = resp.statusCode;
          _lastCheckDetails.add(
            'GET api/releases/latest -> HTTP ${resp.statusCode} (${apiSw.elapsedMilliseconds}ms)'
            '${rem.isNotEmpty ? ' rate_rem=$rem' : ''}'
            '${etag.isNotEmpty ? ' etag=$etag' : ''}',
          );

          if (resp.statusCode == 200) {
            final decoded = _decodeJsonObject(resp.body);
            _applyReleaseJson(decoded);
            if (!_skipPlatformInit) {
              try {
                final prefs = await SharedPreferences.getInstance();
                await prefs.setString(_prefCacheJson, resp.body);
                await prefs.setInt(_prefCacheStatus, 200);
                await prefs.setInt(
                    _prefCacheAtMs, _now().millisecondsSinceEpoch);
              } catch (_) {}
            }
          } else if (resp.statusCode == 404 && discoveredTag == null) {
            _latestRelease = null;
            _status = UpdateCheckStatus.noReleases;
            if (!_skipPlatformInit) {
              try {
                final prefs = await SharedPreferences.getInstance();
                await prefs.remove(_prefCacheJson);
                await prefs.setInt(_prefCacheStatus, 404);
                await prefs.setInt(
                    _prefCacheAtMs, _now().millisecondsSinceEpoch);
              } catch (_) {}
            }
          } else if (discoveredTag != null) {
            _applyTagOnlyFallback(discoveredTag);
          } else if (resp.statusCode == 403 || resp.statusCode == 429) {
            _status = UpdateCheckStatus.rateLimited;
          } else {
            _status = UpdateCheckStatus.unknown;
          }
        } catch (apiErr) {
          _recordDiag('GET api/releases/latest', '${apiErr.runtimeType}: $apiErr');
          if (discoveredTag != null) {
            _applyTagOnlyFallback(discoveredTag);
          } else {
            rethrow;
          }
        }
      }

      if (_status == UpdateCheckStatus.updateAvailable &&
          notificationService != null) {
        await maybeNotifyUpdateAvailable(notificationService);
      }
    } on TimeoutException {
      _status = UpdateCheckStatus.offline;
      _recordDiag('Overall check', 'timeout');
    } on SocketException catch (e) {
      _status = UpdateCheckStatus.offline;
      _recordDiag('Overall check', 'socket (${e.message})');
    } on http.ClientException catch (e) {
      _status = UpdateCheckStatus.offline;
      _recordDiag('Overall check', 'client (${e.message})');
    } catch (e) {
      _status = UpdateCheckStatus.unknown;
      _recordDiag('Overall check', '${e.runtimeType}: $e');
    } finally {
      overallSw.stop();
      _lastCheckDurationMs = overallSw.elapsedMilliseconds;
      _lastCheckedAtMs = _now().millisecondsSinceEpoch;
      if (!_skipPlatformInit) {
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setInt(_prefLastCheckedAtMs, _lastCheckedAtMs!);
        } catch (_) {}
      }
      if (_httpClient == null) client.close();
    }
    notifyListeners();
    return _status;
  }

  /// Sends at most ONE notification per new version on the `App updates` channel.
  Future<bool> maybeNotifyUpdateAvailable(
    LocalNotificationService? notif,
  ) async {
    if (!hasAvailableUpdate || _latestRelease == null) return false;
    final rel = _latestRelease!;
    if (_skippedVersion == rel.version) return false;

    final notifyKey = rel.versionKey;
    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
      final lastNotified = prefs.getString(_prefNotifiedVersion);
      if (lastNotified == notifyKey) return false;
    } catch (_) {}

    bool sent = false;
    if (_notifyUpdateOverride != null) {
      sent = await _notifyUpdateOverride!(rel.version);
    } else if (notif != null) {
      sent = await notif.showUpdateAvailableNotification(version: rel.version);
    }
    if (sent) {
      try {
        await prefs?.setString(_prefNotifiedVersion, notifyKey);
      } catch (_) {}
    }
    return sent;
  }

  /// Runs silently on app launch at most once per 6 hours; never shows errors.
  Future<void> silentAutoCheckOnStartup({
    LocalNotificationService? notificationService,
  }) async {
    if (_skipPlatformInit) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final lastMs = prefs.getInt(_prefAutoCheckedAtMs) ?? 0;
      final age =
          _now().difference(DateTime.fromMillisecondsSinceEpoch(lastMs));
      if (age < autoCheckInterval) return;
      await prefs.setInt(_prefAutoCheckedAtMs, _now().millisecondsSinceEpoch);
      final res = await checkForUpdates(
        notificationService: notificationService,
      );
      if (res == UpdateCheckStatus.offline ||
          res == UpdateCheckStatus.rateLimited ||
          res == UpdateCheckStatus.unknown) {
        _status = UpdateCheckStatus.idle;
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> dismissHomeBanner() async {
    final ver = _latestRelease?.version;
    if (ver == null || ver.isEmpty) return;
    _dismissedVersion = ver;
    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_prefDismissedVersion, ver);
      } catch (_) {}
    }
    notifyListeners();
  }

  Future<void> remindMeLater() async {
    final untilMs = _now().add(remindLaterDuration).millisecondsSinceEpoch;
    _remindUntilMs = untilMs;
    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt(_prefRemindUntilMs, untilMs);
      } catch (_) {}
    }
    notifyListeners();
  }

  Future<void> skipThisVersion() async {
    final ver = _latestRelease?.version;
    if (ver == null || ver.isEmpty) return;
    _skippedVersion = ver;
    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_prefSkippedVersion, ver);
      } catch (_) {}
    }
    notifyListeners();
  }

  Future<bool> _openUri(Uri uri) async {
    try {
      if (_launchUrlOverride != null) {
        return await _launchUrlOverride!(uri);
      }
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  /// Downloads the ABI-matched `.apk` into cache/updates/, verifies its SHA-256
  /// against SHA256SUMS.txt from the same release, and invokes the Android installer.
  /// Refuses to install on checksum mismatch. Falls back to the release page on
  /// network/installer errors.
  Future<bool> downloadAndInstallUpdate() async {
    if (_downloadStage == ApkDownloadStage.downloading ||
        _downloadStage == ApkDownloadStage.verifying) {
      return false;
    }

    final abis = await _getDeviceAbis();
    final asset = selectApkAsset(_latestRelease?.assets ?? const [], abis);
    if (asset == null) {
      return downloadUpdate();
    }

    _downloadError = null;
    _cachedChecksumText = null;
    _downloadStage = ApkDownloadStage.downloading;
    _downloadProgress = 0.0;
    _downloadedAssetName = asset.name;
    notifyListeners();

    final client = _httpClient ?? http.Client();
    File? destFile;
    try {
      final sumAsset = checksumAsset;
      final sumText = sumAsset != null ? await fetchChecksumText() : null;
      final expectedSha = parseExpectedSha256(sumText, asset.name);
      if (sumAsset != null && expectedSha == null) {
        _downloadStage = ApkDownloadStage.error;
        _downloadError =
            'Could not verify checksum metadata for ${asset.name}. Please open the release page instead.';
        notifyListeners();
        return false;
      }

      final baseCacheDir = _cacheDirOverride != null
          ? await _cacheDirOverride!()
          : await getTemporaryDirectory();
      final updatesDir = Directory(p.join(baseCacheDir.path, 'updates'));
      if (!updatesDir.existsSync()) {
        updatesDir.createSync(recursive: true);
      }
      // Remove older cached APKs before writing the new one
      for (final entity in updatesDir.listSync()) {
        if (entity is File && entity.path.toLowerCase().endsWith('.apk')) {
          try {
            entity.deleteSync();
          } catch (_) {}
        }
      }
      destFile = File(p.join(updatesDir.path, p.basename(asset.name)));

      var nextUri = Uri.parse(asset.downloadUrl);
      late http.StreamedResponse streamed;
      for (int hop = 0; hop < 5; hop++) {
        final req = http.Request('GET', nextUri)
          ..followRedirects = true
          ..maxRedirects = 5
          ..headers['User-Agent'] = 'IkyBot-Android/$_currentVersion'
          ..headers['Accept'] = 'application/octet-stream';
        streamed = await client.send(req).timeout(const Duration(seconds: 25));
        if (_isRedirectStatus(streamed.statusCode)) {
          final loc = streamed.headers['location'] ?? streamed.headers['Location'];
          await streamed.stream.drain<void>();
          if (loc == null || loc.trim().isEmpty) break;
          nextUri = nextUri.resolve(loc.trim());
          continue;
        }
        break;
      }
      if (streamed.statusCode != 200) {
        throw HttpException('HTTP ${streamed.statusCode}');
      }

      final totalBytes = streamed.contentLength ?? asset.sizeBytes;
      int receivedBytes = 0;
      double lastNotifiedPct = -1;
      final sink = destFile.openWrite();
      try {
        await for (final chunk in streamed.stream) {
          sink.add(chunk);
          receivedBytes += chunk.length;
          if (totalBytes > 0) {
            final pct = (receivedBytes / totalBytes).clamp(0.0, 1.0);
            if (pct - lastNotifiedPct >= 0.02 || pct >= 1.0) {
              lastNotifiedPct = pct;
              _downloadProgress = pct;
              notifyListeners();
            }
          }
        }
      } finally {
        await sink.flush();
        await sink.close();
      }

      _downloadStage = ApkDownloadStage.verifying;
      _downloadProgress = 1.0;
      notifyListeners();

      final digest = await sha256.bind(destFile.openRead()).first;
      final actualSha = digest.toString().toLowerCase();
      if (expectedSha != null && actualSha != expectedSha) {
        try {
          if (destFile.existsSync()) destFile.deleteSync();
        } catch (_) {}
        _downloadedApkPath = null;
        _downloadStage = ApkDownloadStage.error;
        _downloadError =
            'Security check failed: downloaded APK checksum did not match SHA256SUMS.txt. Installation blocked.';
        notifyListeners();
        return false;
      }

      _downloadedApkPath = destFile.path;
      _downloadStage = ApkDownloadStage.readyToInstall;
      notifyListeners();
      return await launchDownloadedInstaller();
    } catch (_) {
      try {
        if (destFile != null && destFile.existsSync()) destFile.deleteSync();
      } catch (_) {}
      _downloadStage = ApkDownloadStage.error;
      _downloadError =
          'In-app download failed. You can open the GitHub release page to download it manually.';
      notifyListeners();
      return false;
    } finally {
      if (_httpClient == null) client.close();
    }
  }

  Future<bool> canRequestPackageInstalls() async {
    if (_canInstallOverride != null) return _canInstallOverride!();
    if (_skipPlatformInit || kIsWeb || !Platform.isAndroid) return true;
    try {
      return await _systemChannel
              .invokeMethod<bool>('canRequestPackageInstalls') ??
          true;
    } catch (_) {
      return true;
    }
  }

  Future<bool> openUnknownAppSourcesSettings() async {
    if (_openInstallSettingsOverride != null) {
      return _openInstallSettingsOverride!();
    }
    if (_skipPlatformInit || kIsWeb || !Platform.isAndroid) return false;
    try {
      return await _systemChannel
              .invokeMethod<bool>('openUnknownAppSourcesSettings') ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> launchDownloadedInstaller() async {
    final path = _downloadedApkPath;
    if (path == null || path.isEmpty) return false;
    final allowed = await canRequestPackageInstalls();
    if (!allowed) {
      _downloadStage = ApkDownloadStage.needsInstallPermission;
      notifyListeners();
      return false;
    }
    _downloadStage = ApkDownloadStage.installing;
    notifyListeners();
    bool launched = false;
    try {
      if (_installApkOverride != null) {
        launched = await _installApkOverride!(path);
      } else if (!_skipPlatformInit && !kIsWeb && Platform.isAndroid) {
        launched = await _systemChannel.invokeMethod<bool>(
              'installApk',
              {'filePath': path},
            ) ??
            false;
      }
    } catch (_) {
      launched = false;
    }
    if (!launched) {
      _downloadStage = ApkDownloadStage.error;
      _downloadError =
          'Could not start the Android package installer. Opening release page instead.';
      notifyListeners();
      await openReleasesPage();
      return false;
    }
    _downloadStage = ApkDownloadStage.readyToInstall;
    notifyListeners();
    return true;
  }

  /// Opens external browser APK URL / release page fallback.
  Future<bool> downloadUpdate() async {
    final abis = await _getDeviceAbis();
    final asset =
        selectApkAsset(_latestRelease?.assets ?? const [], abis);
    final url = asset?.downloadUrl ??
        _latestRelease?.htmlUrl ??
        releasesPageUrl;
    final launched = await _openUri(Uri.parse(url));
    if (launched) {
      _downloadHint = downloadInstallHint;
      notifyListeners();
    }
    return launched;
  }

  Future<bool> openReleaseNotes() async {
    final url = _latestRelease?.htmlUrl ?? releasesPageUrl;
    return _openUri(Uri.parse(url));
  }

  Future<bool> openReleasesPage() async {
    return _openUri(Uri.parse(releasesPageUrl));
  }

  static bool _isRedirectStatus(int statusCode) =>
      statusCode == 301 ||
      statusCode == 302 ||
      statusCode == 303 ||
      statusCode == 307 ||
      statusCode == 308;

  Future<http.Response> _getFollowingRedirects(
    http.Client client,
    Uri initialUri, {
    required Map<String, String> headers,
    required Duration timeout,
    int maxHops = 5,
  }) async {
    var uri = initialUri;
    for (int hop = 0; hop <= maxHops; hop++) {
      final resp = await client.get(uri, headers: headers).timeout(timeout);
      if (!_isRedirectStatus(resp.statusCode)) {
        return resp;
      }
      final loc = resp.headers['location'] ?? resp.headers['Location'];
      if (loc == null || loc.trim().isEmpty) {
        return resp;
      }
      uri = uri.resolve(loc.trim());
    }
    throw const HttpException('Too many redirects');
  }

  Future<String?> fetchChecksumText() async {
    if (_cachedChecksumText != null) return _cachedChecksumText;
    final asset = checksumAsset;
    if (asset == null) return null;
    final client = _httpClient ?? http.Client();
    try {
      final resp = await _getFollowingRedirects(
        client,
        Uri.parse(asset.downloadUrl),
        headers: {'User-Agent': 'IkyBot-Android/$_currentVersion'},
        timeout: const Duration(seconds: 8),
      );
      if (resp.statusCode == 200 && resp.body.trim().isNotEmpty) {
        _cachedChecksumText = resp.body.trim();
        return _cachedChecksumText;
      }
    } catch (_) {
    } finally {
      if (_httpClient == null) client.close();
    }
    return null;
  }
}
