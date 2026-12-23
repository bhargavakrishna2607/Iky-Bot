import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../utils/startup_trace.dart';
import 'diagnostic_log_service.dart';
import 'safe_logger.dart';

/// Unified result for user-supplied API key verification (Gemini & ElevenLabs).
class ApiKeyVerifyResult {
  final bool ok;
  final String message;
  final String? model;
  final int? statusCode;
  final String kind;

  const ApiKeyVerifyResult({
    required this.ok,
    required this.message,
    this.model,
    this.statusCode,
    this.kind = 'other',
  });
}

/// Secret categories stored encrypted in Android Keystore via FlutterSecureStorage.
enum SecretKeyType {
  geminiApiKey,
  elevenLabsApiKey,
  picovoiceAccessKey,
  gmailAddress,
  gmailAppPassword,
  calendarIcalUrl,
  googleEmail,
  googleAccessToken,
}

/// Holds encrypted user-supplied API keys, linked credentials, and the database key
/// inside Android Keystore. Public builds compile with zero vendor keys.
class SecretStoreService extends ChangeNotifier {
  static const String _buildGeminiKey = String.fromEnvironment('GEMINI_API_KEY');
  static const String _buildGeminiModel = String.fromEnvironment('GEMINI_MODEL');
  static const String _buildElevenLabsKey =
      String.fromEnvironment('ELEVENLABS_API_KEY');
  static const String _buildProxyUrl = String.fromEnvironment('PROXY_URL');
  static const String _buildProxyToken =
      String.fromEnvironment('PROXY_APP_TOKEN');
  static const String _buildGmailAddress =
      String.fromEnvironment('GMAIL_ADDRESS');
  static const String _buildGmailAppPassword =
      String.fromEnvironment('GMAIL_APP_PASSWORD');
  static const String _buildCalendarIcalUrl =
      String.fromEnvironment('CALENDAR_ICAL_URL');
  static const String _buildGoogleWebClientId =
      String.fromEnvironment('GOOGLE_WEB_CLIENT_ID');

  static const String kGeminiApiKey = 'iky_secret_gemini_api_key';
  static const String kElevenLabsApiKey = 'iky_secret_elevenlabs_api_key';
  static const String kPicovoiceAccessKey = 'iky_secret_picovoice_access_key';
  static const String kGmailAddress = 'iky_secret_gmail_address';
  static const String kGmailAppPassword = 'iky_secret_gmail_app_password';
  static const String kImapHost = 'iky_secret_imap_host';
  static const String kImapPort = 'iky_secret_imap_port';
  static const String kImapSsl = 'iky_secret_imap_ssl';
  static const String kSmtpHost = 'iky_secret_smtp_host';
  static const String kSmtpPort = 'iky_secret_smtp_port';
  static const String kCalendarIcalUrl = 'iky_secret_calendar_ical_url';
  static const String kGoogleEmail = 'iky_secret_google_email';
  static const String kGoogleAccessToken = 'iky_secret_google_access_token';
  static const String kDiscoveredGeminiModel = 'iky_discovered_gemini_model';
  static const String kGeminiKeyHealthAt = 'iky_gemini_key_health_at_ms';
  static const String kGeminiKeyHealthMsg = 'iky_gemini_key_health_msg';
  static const String kGeminiKeyRejected = 'iky_gemini_key_rejected';
  static const String kDbEncryptionKey = 'iky_secret_db_key_v1';
  static const String _prefGoogleEmailBackup = 'iky_connected_google_email';
  static const String _prefAppPasswordEmailBackup = 'iky_connected_app_email';
  static const String _prefDevImportedGemini = 'iky_dev_imported_gemini_v1';
  static const String _prefDevImportedEleven = 'iky_dev_imported_eleven_v1';

  static const String defaultGeminiModel = 'gemini-3.1-flash-lite';
  static const String aliceElevenLabsVoiceId = 'Xb7hH8MSUJpSbSDYk0k2';
  static const String defaultElevenLabsVoiceId = aliceElevenLabsVoiceId;

  static const AndroidOptions _androidOptions = AndroidOptions(
    encryptedSharedPreferences: true,
  );

  final FlutterSecureStorage? _storage;
  final bool _skipPlatformInit;
  final Map<String, String> _cache = {};
  bool _loaded = false;
  Future<void>? _initInFlight;

  SecretStoreService({
    bool skipPlatformInit = false,
    FlutterSecureStorage? storageOverride,
  })  : _skipPlatformInit = skipPlatformInit,
        _storage = storageOverride ??
            (skipPlatformInit
                ? null
                : const FlutterSecureStorage(aOptions: _androidOptions));

  bool get loaded => _loaded;

  /// Normalizes user-pasted keys by stripping surrounding whitespace, newlines, and quotes.
  static String cleanSecretInput(String raw) {
    var s = raw.replaceAll(RegExp(r'[\r\n]+'), '').trim();
    if (s.length >= 2) {
      if ((s.startsWith('"') && s.endsWith('"')) ||
          (s.startsWith("'") && s.endsWith("'")) ||
          (s.startsWith('`') && s.endsWith('`'))) {
        s = s.substring(1, s.length - 1).trim();
      }
    }
    return s;
  }

  /// Returns a redacted representation suitable for Settings display without revealing the secret.
  static String maskKey(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return '';
    if (s.length <= 8) return '••••••••';
    return '${s.substring(0, 4)}••••${s.substring(s.length - 4)}';
  }

  ({String storageKey, String compileDefault, bool stripSpaces}) _descriptor(
    SecretKeyType type,
  ) {
    switch (type) {
      case SecretKeyType.geminiApiKey:
        return (
          storageKey: kGeminiApiKey,
          compileDefault: _buildGeminiKey,
          stripSpaces: false,
        );
      case SecretKeyType.elevenLabsApiKey:
        return (
          storageKey: kElevenLabsApiKey,
          compileDefault: _buildElevenLabsKey,
          stripSpaces: false,
        );
      case SecretKeyType.gmailAddress:
        return (
          storageKey: kGmailAddress,
          compileDefault: _buildGmailAddress,
          stripSpaces: false,
        );
      case SecretKeyType.gmailAppPassword:
        return (
          storageKey: kGmailAppPassword,
          compileDefault: _buildGmailAppPassword,
          stripSpaces: true,
        );
      case SecretKeyType.calendarIcalUrl:
        return (
          storageKey: kCalendarIcalUrl,
          compileDefault: _buildCalendarIcalUrl,
          stripSpaces: false,
        );
      case SecretKeyType.googleEmail:
        return (
          storageKey: kGoogleEmail,
          compileDefault: '',
          stripSpaces: false,
        );
      case SecretKeyType.googleAccessToken:
        return (
          storageKey: kGoogleAccessToken,
          compileDefault: '',
          stripSpaces: false,
        );
      case SecretKeyType.picovoiceAccessKey:
        return (
          storageKey: kPicovoiceAccessKey,
          compileDefault: '',
          stripSpaces: false,
        );
    }
  }

  String _getSecure(String storageKey, String buildDefault) {
    final stored = _cache[storageKey];
    if (stored != null && stored.trim().isNotEmpty) {
      return stored.trim();
    }
    final def = buildDefault.trim();
    return def.isNotEmpty ? def : '';
  }

  /// Unified async secret accessor safe across main UI and background isolates
  /// (alarms, notifications, WorkManager). Reads Android Keystore via
  /// FlutterSecureStorage and falls back to non-empty compile-time defaults
  /// only when running a developer build.
  Future<String> readSecret(
    SecretKeyType type, {
    bool forceRefresh = false,
  }) async {
    if (type == SecretKeyType.geminiApiKey && _testGeminiOverride != null) {
      return _testGeminiOverride!.trim();
    }
    if (type == SecretKeyType.elevenLabsApiKey &&
        _testElevenOverride != null) {
      return _testElevenOverride!.trim();
    }

    final d = _descriptor(type);
    if (!forceRefresh) {
      final cached = _cache[d.storageKey];
      if (cached != null && cached.trim().isNotEmpty) {
        final v = d.stripSpaces
            ? cached.replaceAll(RegExp(r'\s+'), '')
            : cached.trim();
        if (v.isNotEmpty) return v;
      }
    }

    final storage = _storage ??
        (_skipPlatformInit
            ? null
            : const FlutterSecureStorage(aOptions: _androidOptions));
    if (storage != null) {
      final readRes = await _readStorageWithRetry(storage, d.storageKey);
      if (readRes.value != null && readRes.value!.isNotEmpty) {
        final clean = d.stripSpaces
            ? readRes.value!.replaceAll(RegExp(r'\s+'), '')
            : readRes.value!.trim();
        _cache[d.storageKey] = clean;
        return clean;
      }
      if (readRes.failed) {
        final cachedFallback = _cache[d.storageKey];
        if (cachedFallback != null && cachedFallback.trim().isNotEmpty) {
          return d.stripSpaces
              ? cachedFallback.replaceAll(RegExp(r'\s+'), '')
              : cachedFallback.trim();
        }
      }
    }

    final def = d.compileDefault.trim();
    if (def.isNotEmpty) {
      return d.stripSpaces ? def.replaceAll(RegExp(r'\s+'), '') : def;
    }
    return '';
  }

  Future<({String? value, bool failed})> _readStorageWithRetry(
    FlutterSecureStorage storage,
    String key, {
    int maxAttempts = 3,
  }) async {
    Object? lastErr;
    for (int attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        final v = await storage.read(key: key);
        return (value: v?.trim(), failed: false);
      } catch (e) {
        lastErr = e;
        if (attempt < maxAttempts - 1) {
          await Future.delayed(Duration(milliseconds: 60 * (attempt + 1)));
        }
      }
    }
    SafeLogger.warn(
      'SecretStore',
      'Keystore read transient error for $key: ${lastErr?.runtimeType}',
    );
    DiagnosticLogService.instance.log(
      'Security',
      'Transient Keystore read error for $key (${lastErr?.runtimeType}); kept cached key state.',
    );
    return (value: null, failed: true);
  }

  String get geminiApiKey => _getSecure(kGeminiApiKey, _buildGeminiKey);

  String get geminiModel {
    final cached = _cache[kDiscoveredGeminiModel];
    if (cached != null && cached.trim().isNotEmpty) {
      return cached.trim();
    }
    final m = _buildGeminiModel.trim();
    if (m.isEmpty) {
      return defaultGeminiModel;
    }
    return m;
  }

  String get elevenlabsApiKey =>
      _getSecure(kElevenLabsApiKey, _buildElevenLabsKey);

  String get defaultVoiceId => defaultElevenLabsVoiceId;

  String get gmailAddress => _getSecure(kGmailAddress, _buildGmailAddress);
  String get gmailAppPassword =>
      _getSecure(kGmailAppPassword, _buildGmailAppPassword)
          .replaceAll(RegExp(r'\s+'), '');
  String get imapHost {
    final h = _getSecure(kImapHost, '');
    return h.isNotEmpty ? h : 'imap.gmail.com';
  }

  int get imapPort => int.tryParse(_getSecure(kImapPort, '')) ?? 993;
  bool get imapUseSsl => _getSecure(kImapSsl, '') != 'false';
  String get smtpHost {
    final s = _getSecure(kSmtpHost, '');
    if (s.isNotEmpty) return s;
    final i = imapHost;
    if (i == 'imap.gmail.com') return 'smtp.gmail.com';
    if (i.startsWith('imap.')) return 'smtp.${i.substring(5)}';
    return i;
  }

  int get smtpPort => int.tryParse(_getSecure(kSmtpPort, '')) ?? 587;
  bool get isCustomEmailProvider =>
      imapHost.isNotEmpty && imapHost != 'imap.gmail.com';
  String get calendarIcalUrl =>
      _getSecure(kCalendarIcalUrl, _buildCalendarIcalUrl);
  String get googleWebClientId => _buildGoogleWebClientId.trim();

  bool get hasCompiledKeyDefines =>
      _buildGeminiKey.trim().isNotEmpty ||
      _buildElevenLabsKey.trim().isNotEmpty ||
      _buildProxyToken.trim().isNotEmpty;
  bool get isDevBuildWithGeminiKey =>
      _testDevBuildWithKeys ?? _buildGeminiKey.trim().isNotEmpty;
  bool get isDevBuildWithElevenLabsKey =>
      _testDevBuildWithKeys ?? _buildElevenLabsKey.trim().isNotEmpty;
  bool get hasGoogleClientIdDefine => googleWebClientId.isNotEmpty;

  String get maskedGeminiKey => maskKey(effectiveGeminiKey);
  String get maskedElevenLabsKey => maskKey(effectiveElevenKey);

  int? _geminiHealthAtMs;
  String? _geminiHealthMsg;
  bool _geminiKeyRejected = false;

  DateTime? get geminiKeyLastVerifiedAt =>
      _geminiHealthAtMs != null && _geminiHealthAtMs! > 0
          ? DateTime.fromMillisecondsSinceEpoch(_geminiHealthAtMs!)
          : null;
  String? get geminiKeyLastVerifyResult => _geminiHealthMsg;
  bool get isGeminiKeyKnownRejected => _geminiKeyRejected;

  Future<void> recordGeminiKeyHealth({
    required bool ok,
    required String result,
  }) async {
    _geminiHealthAtMs = DateTime.now().millisecondsSinceEpoch;
    _geminiHealthMsg = result;
    _geminiKeyRejected = !ok &&
        (result.toLowerCase().contains('not accepted') ||
            result.toLowerCase().contains('invalid') ||
            result.toLowerCase().contains('permission') ||
            result.toLowerCase().contains('restricted'));
    notifyListeners();
    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt(kGeminiKeyHealthAt, _geminiHealthAtMs!);
        await prefs.setString(kGeminiKeyHealthMsg, _geminiHealthMsg!);
        await prefs.setBool(kGeminiKeyRejected, _geminiKeyRejected);
      } catch (_) {}
    }
  }

  Future<void> clearGeminiKeyHealth() async {
    _geminiHealthAtMs = null;
    _geminiHealthMsg = null;
    _geminiKeyRejected = false;
    notifyListeners();
    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(kGeminiKeyHealthAt);
        await prefs.remove(kGeminiKeyHealthMsg);
        await prefs.remove(kGeminiKeyRejected);
      } catch (_) {}
    }
  }

  String get googleEmail => _getSecure(kGoogleEmail, '');
  String get googleAccessToken => _getSecure(kGoogleAccessToken, '');

  String get proxyUrl {
    final raw = (_testProxyUrlOverride ?? _buildProxyUrl).trim();
    return raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
  }

  String get proxyToken => (_testProxyTokenOverride ?? _buildProxyToken).trim();

  bool get hasProxy {
    final u = proxyUrl.toLowerCase();
    return u.startsWith('https://') && proxyToken.isNotEmpty;
  }

  bool get hasGemini => hasProxy || effectiveGeminiKey.isNotEmpty;
  bool get hasElevenLabs => hasProxy || effectiveElevenKey.isNotEmpty;
  String get picovoiceAccessKey => _getSecure(kPicovoiceAccessKey, '');
  bool get hasPicovoiceKey => picovoiceAccessKey.isNotEmpty;
  String get maskedPicovoiceKey => maskKey(picovoiceAccessKey);
  bool get hasGoogleAuth => googleEmail.isNotEmpty;
  bool get hasGoogleToken =>
      googleEmail.isNotEmpty && googleAccessToken.isNotEmpty;
  bool get hasAppPassword =>
      gmailAddress.isNotEmpty && gmailAppPassword.isNotEmpty;
  bool get hasGmail => hasGoogleAuth || hasAppPassword;
  String get activeEmailAddress =>
      hasGoogleAuth ? googleEmail : gmailAddress;
  String get emailAuthMode => hasGoogleAuth
      ? 'Google Sign-In'
      : (hasAppPassword ? 'App Password' : 'Not connected');
  bool get hasCalendarFallback => calendarIcalUrl.isNotEmpty;

  Future<void> initialize() {
    if (_initInFlight != null) return _initInFlight!;
    final f = _initializeImpl();
    _initInFlight = f;
    return f.whenComplete(() {
      if (identical(_initInFlight, f)) {
        _initInFlight = null;
      }
    });
  }

  Future<void> _initializeImpl() async {
    if (_storage == null) {
      _loaded = true;
      notifyListeners();
      return;
    }
    final budgetSw = Stopwatch()..start();
    const totalBudget = Duration(milliseconds: 3200);
    const perAttemptTimeout = Duration(milliseconds: 2200);
    bool readAllFailed = false;
    Map<String, String> allValues = const {};

    for (int attempt = 0; attempt < 2; attempt++) {
      final remaining = totalBudget - budgetSw.elapsed;
      if (remaining <= Duration.zero) {
        readAllFailed = true;
        break;
      }
      final stepTimeout =
          remaining < perAttemptTimeout ? remaining : perAttemptTimeout;
      try {
        final raw = await _storage!.readAll().timeout(stepTimeout);
        allValues = raw;
        readAllFailed = false;
        break;
      } catch (e) {
        readAllFailed = true;
        SafeLogger.warn(
          'SecretStore',
          'Keystore readAll attempt ${attempt + 1} failed: ${e.runtimeType}',
        );
        if (attempt == 0 && budgetSw.elapsedMilliseconds < 2500) {
          await Future.delayed(const Duration(milliseconds: 80));
        }
      }
    }

    if (!readAllFailed) {
      for (final entry in allValues.entries) {
        final clean = entry.value.trim();
        if (clean.isNotEmpty) {
          _cache[entry.key] = clean;
        }
      }
    } else {
      DiagnosticLogService.instance.log(
        'Security',
        'Transient Keystore readAll error within budget; kept cached key state.',
      );
    }

    final geminiReadFailed =
        readAllFailed && (_cache[kGeminiApiKey] ?? '').trim().isEmpty;
    final elevenReadFailed =
        readAllFailed && (_cache[kElevenLabsApiKey] ?? '').trim().isEmpty;
    await importBakedDevKeysIfEmpty(
      geminiReadFailed: geminiReadFailed,
      elevenReadFailed: elevenReadFailed,
    );
    try {
      final prefs = await SharedPreferences.getInstance();
      if ((_cache[kGoogleEmail] ?? '').trim().isEmpty) {
        final backupEmail = prefs.getString(_prefGoogleEmailBackup) ?? '';
        if (backupEmail.trim().isNotEmpty) {
          _cache[kGoogleEmail] = backupEmail.trim();
        }
      }
      if ((_cache[kGmailAddress] ?? '').trim().isEmpty) {
        final backupAppEmail =
            prefs.getString(_prefAppPasswordEmailBackup) ?? '';
        if (backupAppEmail.trim().isNotEmpty) {
          _cache[kGmailAddress] = backupAppEmail.trim();
        }
      }
      _geminiHealthAtMs = prefs.getInt(kGeminiKeyHealthAt);
      _geminiHealthMsg = prefs.getString(kGeminiKeyHealthMsg);
      _geminiKeyRejected = prefs.getBool(kGeminiKeyRejected) ?? false;
    } catch (_) {}
    StartupTrace.instance.mark(
      'secure_storage_read_all',
      detail: 'keys=${_cache.length}, failed=$readAllFailed',
    );
    _loaded = true;
    notifyListeners();
  }

  /// Copies baked-in dev build keys into [FlutterSecureStorage] on first launch
  /// ONLY if secure storage is currently empty (never overwrites user-changed or
  /// user-removed keys), so a subsequent public update keeps keys working.
  Future<void> importBakedDevKeysIfEmpty({
    bool geminiReadFailed = false,
    bool elevenReadFailed = false,
    String? bakedGeminiOverride,
    String? bakedElevenOverride,
  }) async {
    if (_storage == null) return;
    final bakedGemini = (bakedGeminiOverride ?? _buildGeminiKey).trim();
    final bakedEleven = (bakedElevenOverride ?? _buildElevenLabsKey).trim();
    if (bakedGemini.isEmpty && bakedEleven.isEmpty) return;

    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (_) {}

    if (bakedGemini.isNotEmpty &&
        !geminiReadFailed &&
        (_cache[kGeminiApiKey] ?? '').trim().isEmpty &&
        !(prefs?.getBool(_prefDevImportedGemini) ?? false)) {
      try {
        await _writeKey(kGeminiApiKey, bakedGemini);
        await prefs?.setBool(_prefDevImportedGemini, true);
      } catch (_) {}
    }

    if (bakedEleven.isNotEmpty &&
        !elevenReadFailed &&
        (_cache[kElevenLabsApiKey] ?? '').trim().isEmpty &&
        !(prefs?.getBool(_prefDevImportedEleven) ?? false)) {
      try {
        await _writeKey(kElevenLabsApiKey, bakedEleven);
        await prefs?.setBool(_prefDevImportedEleven, true);
      } catch (_) {}
    }
  }

  /// Returns the random SQLCipher key from Android Keystore, generating once only
  /// when creating a brand-new database. Never rotates or overwrites an existing key
  /// if Keystore fails to read or if an encrypted DB file already exists on disk.
  Future<String> getOrCreateDatabaseKey({bool dbFileExists = false}) async {
    if (_initInFlight != null) {
      try {
        await _initInFlight;
      } catch (_) {}
    }
    final existing = (_cache[kDbEncryptionKey] ?? '').trim();
    if (existing.isNotEmpty) {
      StartupTrace.instance.mark('db_key_read', detail: 'source=cache');
      return existing;
    }

    bool readThrew = false;
    if (_storage != null) {
      for (int attempt = 0; attempt < 3; attempt++) {
        try {
          final stored =
              await _storage!.read(key: kDbEncryptionKey).timeout(const Duration(milliseconds: 2500));
          readThrew = false;
          if (stored != null && stored.trim().isNotEmpty) {
            _cache[kDbEncryptionKey] = stored.trim();
            StartupTrace.instance.mark('db_key_read', detail: 'source=keystore');
            return stored.trim();
          }
          break;
        } catch (e) {
          readThrew = true;
          SafeLogger.warn(
            'SecretStore',
            'DB key read attempt ${attempt + 1} failed: ${e.runtimeType}',
          );
          if (attempt < 2) {
            await Future.delayed(Duration(milliseconds: 80 * (attempt + 1)));
          }
        }
      }
    }

    if (readThrew) {
      throw StateError(
        'Keystore failed while reading database encryption key; refusing to overwrite key.',
      );
    }
    if (dbFileExists) {
      throw StateError(
        'Encrypted database exists on disk but key is missing from Keystore; refusing destructive key rotation.',
      );
    }

    final rng = Random.secure();
    final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
    final generated =
        bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    await _writeKey(kDbEncryptionKey, generated);
    StartupTrace.instance.mark('db_key_read', detail: 'source=generated');
    return generated;
  }

  /// Test-only helper to inject temporary config/keys in memory during tests.
  String? _testGeminiOverride;
  String? _testElevenOverride;
  String? _testProxyUrlOverride;
  String? _testProxyTokenOverride;
  bool? _testDevBuildWithKeys;
  void setTestOverrides({
    String? geminiKey,
    String? elevenLabsKey,
    String? proxyUrl,
    String? proxyToken,
    bool? devBuildWithKeys,
  }) {
    _testGeminiOverride = geminiKey;
    _testElevenOverride = elevenLabsKey;
    _testProxyUrlOverride = proxyUrl;
    _testProxyTokenOverride = proxyToken;
    _testDevBuildWithKeys = devBuildWithKeys;
    notifyListeners();
  }

  String get effectiveGeminiKey => _testGeminiOverride ?? geminiApiKey;
  String get effectiveElevenKey => _testElevenOverride ?? elevenlabsApiKey;

  Future<void> _writeKey(String key, String? val) async {
    if (val == null) return;
    final clean = val.trim();
    if (clean.isEmpty) {
      _cache.remove(key);
    } else {
      _cache[key] = clean;
    }
    if (_storage != null) {
      if (clean.isEmpty) {
        await _storage!.delete(key: key);
      } else {
        await _storage!.write(key: key, value: clean);
      }
    }
  }

  Future<void> saveGeminiApiKey(String key) async {
    final clean = cleanSecretInput(key);
    await _writeKey(kGeminiApiKey, clean);
    await clearGeminiKeyHealth();
    notifyListeners();
  }

  Future<void> removeGeminiApiKey({String reason = 'user_confirmed'}) async {
    _testGeminiOverride = null;
    await _writeKey(kGeminiApiKey, '');
    await _writeKey(kDiscoveredGeminiModel, '');
    await clearGeminiKeyHealth();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefDevImportedGemini, true);
    } catch (_) {}
    DiagnosticLogService.instance.log(
      'Security',
      'Removed Gemini API key (reason: $reason)',
    );
    notifyListeners();
  }

  Future<void> saveElevenLabsApiKey(String key) async {
    final clean = cleanSecretInput(key);
    await _writeKey(kElevenLabsApiKey, clean);
    notifyListeners();
  }

  Future<void> savePicovoiceAccessKey(String key) async {
    final clean = cleanSecretInput(key);
    await _writeKey(kPicovoiceAccessKey, clean);
    notifyListeners();
  }

  Future<void> removePicovoiceAccessKey({String reason = 'user_confirmed'}) async {
    await _writeKey(kPicovoiceAccessKey, '');
    DiagnosticLogService.instance.log(
      'Security',
      'Removed Picovoice AccessKey (reason: $reason)',
    );
    notifyListeners();
  }

  Future<void> removeElevenLabsApiKey({String reason = 'user_confirmed'}) async {
    _testElevenOverride = null;
    await _writeKey(kElevenLabsApiKey, '');
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefDevImportedEleven, true);
    } catch (_) {}
    DiagnosticLogService.instance.log(
      'Security',
      'Removed ElevenLabs voice key (reason: $reason)',
    );
    notifyListeners();
  }

  Future<void> saveDiscoveredGeminiModel(String model) async {
    final clean = model.trim();
    if (clean.isEmpty) return;
    await _writeKey(kDiscoveredGeminiModel, clean);
  }

  Future<void> saveLinkedAccounts({
    String? gmailAddress,
    String? gmailAppPassword,
    String? imapHost,
    int? imapPort,
    bool? imapUseSsl,
    String? smtpHost,
    int? smtpPort,
    String? calendarIcalUrl,
  }) async {
    await _writeKey(kGmailAddress, gmailAddress);
    if (gmailAppPassword != null) {
      await _writeKey(
        kGmailAppPassword,
        gmailAppPassword.replaceAll(RegExp(r'\s+'), ''),
      );
    }
    if (imapHost != null) await _writeKey(kImapHost, imapHost);
    if (imapPort != null) await _writeKey(kImapPort, imapPort.toString());
    if (imapUseSsl != null) {
      await _writeKey(kImapSsl, imapUseSsl ? 'true' : 'false');
    }
    if (smtpHost != null) await _writeKey(kSmtpHost, smtpHost);
    if (smtpPort != null) await _writeKey(kSmtpPort, smtpPort.toString());
    await _writeKey(kCalendarIcalUrl, calendarIcalUrl);
    if (_storage != null && gmailAddress != null) {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (gmailAddress.trim().isEmpty) {
          await prefs.remove(_prefAppPasswordEmailBackup);
        } else {
          await prefs.setString(
              _prefAppPasswordEmailBackup, gmailAddress.trim());
        }
      } catch (_) {}
    }
    notifyListeners();
  }

  Future<void> saveGoogleAccount({
    required String email,
    required String accessToken,
  }) async {
    await _writeKey(kGoogleEmail, email);
    await _writeKey(kGoogleAccessToken, accessToken);
    if (_storage != null && email.trim().isNotEmpty) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_prefGoogleEmailBackup, email.trim());
      } catch (_) {}
    }
    notifyListeners();
  }

  Future<void> clearGoogleAccount() async {
    await _writeKey(kGoogleEmail, '');
    await _writeKey(kGoogleAccessToken, '');
    if (_storage != null) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_prefGoogleEmailBackup);
      } catch (_) {}
    }
    notifyListeners();
  }

  Future<void> clearGmail() async {
    await clearGoogleAccount();
    await saveLinkedAccounts(
      gmailAddress: '',
      gmailAppPassword: '',
      imapHost: '',
      smtpHost: '',
    );
    await _writeKey(kImapPort, '');
    await _writeKey(kImapSsl, '');
    await _writeKey(kSmtpPort, '');
    notifyListeners();
  }

  /// Removes every secret stored in Android Keystore, linked email backups,
  /// and in-memory test overrides.
  Future<void> clearAllSecrets({String reason = 'delete_all_data'}) async {
    _cache.clear();
    _testGeminiOverride = null;
    _testElevenOverride = null;
    _testProxyUrlOverride = null;
    _testProxyTokenOverride = null;
    _testDevBuildWithKeys = null;
    DiagnosticLogService.instance.log(
      'Security',
      'Cleared all stored secrets (reason: $reason)',
    );
    if (_storage != null) {
      try {
        await _storage!.deleteAll();
      } catch (_) {}
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_prefGoogleEmailBackup);
        await prefs.remove(_prefAppPasswordEmailBackup);
        await prefs.remove(_prefDevImportedGemini);
        await prefs.remove(_prefDevImportedEleven);
      } catch (_) {}
    }
    notifyListeners();
  }
}
