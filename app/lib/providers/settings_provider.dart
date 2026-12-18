import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/alarm_audio_service.dart';
import '../services/background_worker.dart';
import '../services/calendar_service.dart';
import '../services/diagnostic_log_service.dart';
import '../services/email_service.dart';
import '../services/google_auth_service.dart';
import '../services/local_db_service.dart';
import '../services/local_notification_service.dart';
import '../services/safe_logger.dart';
import '../services/secret_store_service.dart';
import '../services/voice_service.dart';
import '../utils/performance_tracker.dart';
import '../utils/startup_trace.dart';
import '../utils/time_formatter.dart';

enum SmoothModePreference { auto, on, off }

class SettingsProvider extends ChangeNotifier {
  final SecretStoreService _secrets;
  final LocalDbService _db;
  final EmailService _email;
  final GoogleAuthService? _googleAuth;
  final CalendarService _calendar;
  final VoiceService _voice;
  final LocalNotificationService? _notifications;
  final bool _skipPlatformInit;

  static final RegExp _validNameRegex = RegExp(
    r"^[\p{L}\s\-']+$",
    unicode: true,
  );

  /// Validates display names: 1..24 chars, Unicode letters/spaces/hyphens/apostrophes.
  static String? validateName(String raw) {
    final clean = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (clean.isEmpty) return 'Enter your name to continue';
    if (clean.length > 24) return 'Name must be 24 characters or fewer';
    if (!_validNameRegex.hasMatch(clean)) {
      return "Use letters, spaces, hyphens (-), or apostrophes (') only";
    }
    return null;
  }

  /// Converts ALL-CAPS or all-lowercase names into tidy Title Case
  /// while leaving mixed-case names (e.g. McDonald, DeShawn) exact.
  static String normalizeDisplayName(String raw) {
    final collapsed = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (collapsed.isEmpty) return '';
    return collapsed.split(' ').map((word) {
      if (word.isEmpty) return word;
      final isAllUpper = word == word.toUpperCase();
      final isAllLower = word == word.toLowerCase();
      if (isAllUpper || isAllLower) {
        if (word.length == 1) return word.toUpperCase();
        return '${word[0].toUpperCase()}${word.substring(1).toLowerCase()}';
      }
      return word;
    }).join(' ');
  }

  static const MethodChannel _systemChannel = MethodChannel('iky/system');
  static const Duration appLockBackgroundTimeout = Duration(seconds: 30);
  static const String _backupFileName = 'iky_profile_backup.json';
  static const String _prefFirstRunMarker = 'iky_setup_marker_v1';

  @visibleForTesting
  Future<Directory> Function()? profileDirOverride;
  @visibleForTesting
  Future<SharedPreferences> Function()? prefsOverride;

  String _userName = '';
  String _userPronunciation = '';
  bool _onboardingDone = false;
  bool _hasSetupMarker = false;
  bool _prefsLoaded = false;
  String? _initError;
  ThemeMode _themeMode = ThemeMode.system;
  SmoothModePreference _smoothMode = SmoothModePreference.auto;
  bool _appLockEnabled = false;
  bool _hideRecentsPreview = false;
  bool _isAppLocked = false;
  DateTime? _backgroundedAt;
  bool _use24HourFormat = false;
  bool _learnFromChats = true;
  TimeOfDay _briefingTime = const TimeOfDay(hour: 8, minute: 30);
  TimeOfDay _defaultTodoReminderTime = const TimeOfDay(hour: 9, minute: 0);
  void Function()? onProfileNameChanged;

  SettingsProvider({
    required SecretStoreService secrets,
    required LocalDbService db,
    required EmailService email,
    GoogleAuthService? googleAuth,
    required CalendarService calendar,
    required VoiceService voice,
    LocalNotificationService? notifications,
    bool skipPlatformInit = false,
    bool autoInit = true,
  })  : _secrets = secrets,
        _db = db,
        _email = email,
        _googleAuth = googleAuth,
        _calendar = calendar,
        _voice = voice,
        _notifications = notifications,
        _skipPlatformInit = skipPlatformInit {
    TimeFormatter.defaultUse24Hour = _use24HourFormat;
    PerformanceTracker.instance.addListener(_onPerfTrackerChanged);
    if (skipPlatformInit) {
      _prefsLoaded = true;
      _onboardingDone = true;
      _hasSetupMarker = true;
    } else if (autoInit) {
      _init();
    }
  }

  String get userName => _userName;
  String get userPronunciation => _userPronunciation;
  String get spokenName => _userPronunciation.trim().isNotEmpty
      ? _userPronunciation.trim()
      : _userName.trim();
  bool get onboardingDone => _onboardingDone;
  bool get hasSetupMarker => _hasSetupMarker;
  bool get prefsLoaded => _prefsLoaded;
  String? get initError => _initError;
  ThemeMode get themeMode => _themeMode;
  SmoothModePreference get smoothMode => _smoothMode;
  bool get isSmoothModeActive =>
      _smoothMode == SmoothModePreference.on ||
      (_smoothMode == SmoothModePreference.auto &&
          PerformanceTracker.instance.autoSmoothEngaged);
  String get smoothModeLabel {
    switch (_smoothMode) {
      case SmoothModePreference.auto:
        return PerformanceTracker.instance.autoSmoothEngaged
            ? 'Auto (simplified)'
            : 'Auto';
      case SmoothModePreference.on:
        return 'On';
      case SmoothModePreference.off:
        return 'Off';
    }
  }

  void _onPerfTrackerChanged() {
    if (_smoothMode == SmoothModePreference.auto) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    PerformanceTracker.instance.removeListener(_onPerfTrackerChanged);
    super.dispose();
  }
  bool get appLockEnabled => _appLockEnabled;
  bool get hideRecentsToggle => _hideRecentsPreview;
  bool get hideRecentsPreview => _appLockEnabled || _hideRecentsPreview;
  bool get isAppLocked => _isAppLocked;
  bool get use24HourFormat => _use24HourFormat;
  bool get learnFromChats => _learnFromChats;
  TimeOfDay get briefingTime => _briefingTime;
  TimeOfDay get defaultTodoReminderTime => _defaultTodoReminderTime;
  String get defaultTodoReminderHhMm =>
      '${_defaultTodoReminderTime.hour.toString().padLeft(2, '0')}:${_defaultTodoReminderTime.minute.toString().padLeft(2, '0')}';

  bool get emailConnected => _secrets.hasGmail;
  bool get hasGoogleClientId => _secrets.hasGoogleClientIdDefine;
  String get emailAddress => _secrets.activeEmailAddress;
  String get emailAuthMode => _secrets.emailAuthMode;
  bool get calendarConnected => _calendar.isConfigured;
  bool get calendarDeviceGranted => _calendar.hasPermission;
  bool get calendarPermanentlyDenied => _calendar.isPermanentlyDenied;
  bool get googleCalendarConnected => _calendar.isGoogleCalendarReady;
  int get syncedCalendarsCount => _calendar.syncedCalendarCount;
  List<DeviceCalendarInfo> get writableCalendars =>
      _calendar.writableCalendars;
  DeviceCalendarInfo? get selectedWritableCalendar =>
      _calendar.selectedWritableCalendar;

  Future<SharedPreferences> _getPrefs() {
    if (prefsOverride != null) return prefsOverride!();
    return SharedPreferences.getInstance();
  }

  Future<File?> _backupJsonFile() async {
    if (_skipPlatformInit && profileDirOverride == null) return null;
    try {
      final dir = profileDirOverride != null
          ? await profileDirOverride!()
          : await getApplicationSupportDirectory();
      return File(p.join(dir.path, _backupFileName));
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> _toProfileSnapshot() {
    final themeVal = _themeMode == ThemeMode.light
        ? 'light'
        : (_themeMode == ThemeMode.dark ? 'dark' : 'system');
    return {
      'version': 1,
      'onboarding_done': _onboardingDone || _hasSetupMarker,
      'setup_marker': _hasSetupMarker || _onboardingDone,
      'user_name': _userName,
      'user_pronunciation': _userPronunciation,
      'theme_mode': themeVal,
      'smooth_mode': _smoothMode.name,
      'app_lock': _appLockEnabled,
      'hide_recents': _hideRecentsPreview,
      'use_24h': _use24HourFormat,
      'learn_from_chats': _learnFromChats,
      'briefing_hour': _briefingTime.hour,
      'briefing_minute': _briefingTime.minute,
      'todo_reminder_hour': _defaultTodoReminderTime.hour,
      'todo_reminder_minute': _defaultTodoReminderTime.minute,
    };
  }

  void _applyProfileSnapshot(Map<String, dynamic> m) {
    final name = normalizeDisplayName((m['user_name'] ?? '').toString());
    if (name.isNotEmpty) {
      _userName = name;
      SafeLogger.registerSensitiveName(_userName);
    }
    final pron = (m['user_pronunciation'] ?? '').toString().trim();
    if (pron.isNotEmpty) _userPronunciation = pron;
    final done = m['onboarding_done'] == true || m['setup_marker'] == true;
    if (done) {
      _onboardingDone = true;
      _hasSetupMarker = true;
    }
    if (m['theme_mode'] != null) {
      _themeMode = _parseThemeMode(m['theme_mode'].toString());
    }
    if (m['smooth_mode'] != null) {
      _smoothMode = _parseSmoothMode(m['smooth_mode'].toString());
    }
    if (m['app_lock'] is bool) _appLockEnabled = m['app_lock'] as bool;
    if (m['hide_recents'] is bool) {
      _hideRecentsPreview = m['hide_recents'] as bool;
    }
    if (m['use_24h'] is bool) {
      _use24HourFormat = m['use_24h'] as bool;
      TimeFormatter.defaultUse24Hour = _use24HourFormat;
    }
    if (m['learn_from_chats'] is bool) {
      _learnFromChats = m['learn_from_chats'] as bool;
    }
    final bh = (m['briefing_hour'] as num?)?.toInt();
    final bm = (m['briefing_minute'] as num?)?.toInt();
    if (bh != null && bm != null) {
      _briefingTime = TimeOfDay(hour: bh, minute: bm);
    }
    final th = (m['todo_reminder_hour'] as num?)?.toInt();
    final tm = (m['todo_reminder_minute'] as num?)?.toInt();
    if (th != null && tm != null) {
      _defaultTodoReminderTime = TimeOfDay(hour: th, minute: tm);
    }
    _isAppLocked = _appLockEnabled && _onboardingDone;
  }

  Future<Map<String, dynamic>?> _readAtomicBackupJson() async {
    try {
      final f = await _backupJsonFile();
      if (f == null || !f.existsSync()) return null;
      final raw = f.readAsStringSync();
      if (raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (e) {
      DiagnosticLogService.instance.log(
        'Profile',
        'Profile backup JSON read error (${e.runtimeType})',
      );
    }
    return null;
  }

  Future<void> _persistDurableProfile({bool mirrorDb = true}) async {
    if (_skipPlatformInit &&
        prefsOverride == null &&
        profileDirOverride == null) {
      return;
    }
    final snap = _toProfileSnapshot();
    try {
      final prefs = await _getPrefs();
      await prefs.setBool('iky_onboarding_done', _onboardingDone);
      await prefs.setBool(_prefFirstRunMarker, _hasSetupMarker || _onboardingDone);
      await prefs.setString('iky_user_name', _userName);
      if (_userPronunciation.isEmpty) {
        await prefs.remove('iky_user_pronunciation');
      } else {
        await prefs.setString('iky_user_pronunciation', _userPronunciation);
      }
      await prefs.setString('iky_theme_mode', snap['theme_mode'] as String);
      await prefs.setBool('iky_app_lock', _appLockEnabled);
      await prefs.setBool('iky_hide_recents', _hideRecentsPreview);
      await prefs.setBool('iky_use_24h', _use24HourFormat);
      await prefs.setBool('iky_learn_from_chats', _learnFromChats);
      await prefs.setInt('iky_briefing_hour', _briefingTime.hour);
      await prefs.setInt('iky_briefing_minute', _briefingTime.minute);
      await prefs.setInt('iky_todo_reminder_hour', _defaultTodoReminderTime.hour);
      await prefs.setInt('iky_todo_reminder_minute', _defaultTodoReminderTime.minute);
    } catch (e) {
      DiagnosticLogService.instance.log(
        'Profile',
        'SharedPreferences save error (${e.runtimeType})',
      );
    }

    try {
      final f = await _backupJsonFile();
      if (f != null) {
        if (!await f.parent.exists()) {
          await f.parent.create(recursive: true);
        }
        final tmp = File('${f.path}.tmp');
        await tmp.writeAsString(jsonEncode(snap), flush: true);
        await tmp.rename(f.path);
      }
    } catch (e) {
      DiagnosticLogService.instance.log(
        'Profile',
        'Atomic backup JSON write failed (${e.runtimeType})',
      );
    }

    if (mirrorDb) {
      await _db.saveProfileSnapshot(snap);
    }
  }

  Future<void> initialize() => _init();

  Future<void> _init() async {
    _initError = null;
    bool prefsOk = false;
    String prefsFailReason = '';
    SharedPreferences? prefs;
    Map<String, dynamic>? backupJson;

    await Future.wait([
      () async {
        try {
          prefs = await _getPrefs().timeout(const Duration(milliseconds: 1500));
          prefsOk = true;
        } catch (e) {
          prefsFailReason = e.runtimeType.toString();
          DiagnosticLogService.instance.log(
            'Profile',
            'SharedPreferences load failed ($prefsFailReason)',
          );
        }
      }(),
      () async {
        backupJson = await _readAtomicBackupJson();
      }(),
    ]);

    String source = 'fresh';
    if (prefsOk && prefs != null) {
      _userName =
          normalizeDisplayName(prefs!.getString('iky_user_name') ?? '');
      _userPronunciation =
          (prefs!.getString('iky_user_pronunciation') ?? '').trim();
      final donePref = prefs!.getBool('iky_onboarding_done') ?? false;
      final markerPref = prefs!.getBool(_prefFirstRunMarker) ?? false;
      _onboardingDone = donePref || markerPref;
      _hasSetupMarker = markerPref || donePref;
      final themeStr = prefs!.getString('iky_theme_mode') ?? 'system';
      _themeMode = _parseThemeMode(themeStr);
      _smoothMode =
          _parseSmoothMode(prefs!.getString('iky_smooth_mode') ?? 'auto');
      _appLockEnabled = prefs!.getBool('iky_app_lock') ?? false;
      _hideRecentsPreview = prefs!.getBool('iky_hide_recents') ?? false;
      _isAppLocked = _appLockEnabled && _onboardingDone;
      SafeLogger.registerSensitiveName(_userName);
      _use24HourFormat = prefs!.getBool('iky_use_24h') ?? false;
      TimeFormatter.defaultUse24Hour = _use24HourFormat;
      _learnFromChats = prefs!.getBool('iky_learn_from_chats') ?? true;

      final bh = prefs!.getInt('iky_briefing_hour') ?? 8;
      final bm = prefs!.getInt('iky_briefing_minute') ?? 30;
      _briefingTime = TimeOfDay(hour: bh, minute: bm);
      final th = prefs!.getInt('iky_todo_reminder_hour') ?? 9;
      final tm = prefs!.getInt('iky_todo_reminder_minute') ?? 0;
      _defaultTodoReminderTime = TimeOfDay(hour: th, minute: tm);
      if (_onboardingDone) source = 'prefs';
    }

    // Recover from atomic JSON backup if Prefs failed or came up missing onboarding/name
    if (backupJson != null &&
        (!_onboardingDone || _userName.trim().isEmpty)) {
      final bDone = backupJson!['onboarding_done'] == true ||
          backupJson!['setup_marker'] == true;
      final bName = (backupJson!['user_name'] ?? '').toString().trim();
      if (bDone || bName.isNotEmpty) {
        _applyProfileSnapshot(backupJson!);
        source = 'atomic_json';
        DiagnosticLogService.instance.log(
          'Profile',
          'Recovered profile/onboarding state from atomic backup JSON (prefsOk=$prefsOk).',
        );
        if (prefsOk) {
          await _persistDurableProfile(mirrorDb: false);
        }
      }
    }

    // Never treat a storage read failure as "fresh install" unless another
    // durable backup succeeded.
    if (!prefsOk && !_onboardingDone) {
      // Wait for DB mirror check during syncDbProfileMirror if DB can recover,
      // or surface recovery UI if DB also has no snapshot.
      _initError = 'Could not read saved settings ($prefsFailReason).';
      _prefsLoaded = false;
      StartupTrace.instance.mark(
        'settings_profile_load',
        detail: 'failed=$prefsFailReason',
      );
      notifyListeners();
      return;
    }

    // Ensure atomic backup exists when already onboarded on older upgrades
    if (_onboardingDone && backupJson == null) {
      await _persistDurableProfile(mirrorDb: false);
    }

    await _loadReturnAndRecentPrefs();

    StartupTrace.instance.mark(
      'settings_profile_load',
      detail: 'source=$source, done=$_onboardingDone',
    );
    await _syncWindowSecurityFlag();
    _prefsLoaded = true;
    notifyListeners();
  }

  /// Syncs profile state against SQLCipher `meta_flags` after DB opens.
  /// Recovers onboarding/profile if Prefs & JSON backup were missing while DB
  /// holds saved profile or user records, and mirrors updates back into DB.
  Future<void> syncDbProfileMirror() async {
    try {
      final dbSnap = await _db.loadProfileSnapshot();
      if (!_onboardingDone) {
        final dbDone = dbSnap != null &&
            (dbSnap['onboarding_done'] == true || dbSnap['setup_marker'] == true);
        if (dbDone) {
          _applyProfileSnapshot(dbSnap);
          _initError = null;
          _prefsLoaded = true;
          DiagnosticLogService.instance.log(
            'Profile',
            'Restored profile/onboarding from encrypted DB mirror.',
          );
          await _persistDurableProfile(mirrorDb: false);
          notifyListeners();
          return;
        }
        final hasUserData = await _db.hasSavedUserContent();
        if (hasUserData || _secrets.hasGemini) {
          // Only promote to onboarded if we ALSO have existing DB content, or if
          // prefs failed with error while keys already existed (avoid falsely
          // skipping real fresh dev builds that have baked keys unless data exists
          // or prefs failed).
          if (hasUserData || _initError != null) {
            _onboardingDone = true;
            _hasSetupMarker = true;
            if (dbSnap != null) _applyProfileSnapshot(dbSnap);
            _initError = null;
            _prefsLoaded = true;
            DiagnosticLogService.instance.log(
              'Profile',
              'Detected existing user data in DB ($hasUserData); restored setup marker.',
            );
            await _persistDurableProfile(mirrorDb: true);
            notifyListeners();
            return;
          }
        }
      } else if (dbSnap == null) {
        await _db.saveProfileSnapshot(_toProfileSnapshot());
      }
    } catch (e) {
      DiagnosticLogService.instance.log(
        'Profile',
        'DB profile mirror sync error (${e.runtimeType})',
      );
    }
    if (_initError != null && !_onboardingDone) {
      // Allow retry UI to remain visible when storage genuinely failed
      notifyListeners();
    }
  }

  Future<void> _syncWindowSecurityFlag() async {
    if (_skipPlatformInit) return;
    try {
      await _systemChannel.invokeMethod<bool>(
        'setSecureScreen',
        {'enable': hideRecentsPreview},
      );
    } catch (_) {}
  }

  ReturnNewChatPolicy _returnNewChatPolicy = ReturnNewChatPolicy.after2Minutes;
  DateTime? _chatBackgroundedAt;
  Duration? _pendingResumeElapsed;
  final Set<String> _dismissedRecentIds = <String>{};

  ReturnNewChatPolicy get returnNewChatPolicy => _returnNewChatPolicy;
  Set<String> get dismissedRecentIds => Set<String>.unmodifiable(_dismissedRecentIds);

  static ReturnNewChatPolicy _parseReturnNewChatPolicy(String? raw) {
    switch ((raw ?? '').trim()) {
      case 'immediately':
        return ReturnNewChatPolicy.immediately;
      case 'after15Minutes':
        return ReturnNewChatPolicy.after15Minutes;
      case 'never':
        return ReturnNewChatPolicy.never;
      default:
        return ReturnNewChatPolicy.after2Minutes;
    }
  }

  Future<void> _loadReturnAndRecentPrefs() async {
    if (_skipPlatformInit && prefsOverride == null) return;
    try {
      final prefs = await _getPrefs();
      final rawPolicy = prefs.getString('iky_return_new_chat_policy');
      if (rawPolicy != null) {
        _returnNewChatPolicy = _parseReturnNewChatPolicy(rawPolicy);
      }
      final rawDismissed = prefs.getStringList('iky_dismissed_recent_ids');
      if (rawDismissed != null) {
        _dismissedRecentIds
          ..clear()
          ..addAll(rawDismissed.where((e) => e.trim().isNotEmpty));
      }
    } catch (_) {}
  }

  Future<void> setReturnNewChatPolicy(ReturnNewChatPolicy policy) async {
    _returnNewChatPolicy = policy;
    notifyListeners();
    if (!_skipPlatformInit || prefsOverride != null) {
      try {
        final prefs = await _getPrefs();
        await prefs.setString('iky_return_new_chat_policy', policy.name);
      } catch (_) {}
    }
  }

  Future<void> _persistDismissedRecentIds() async {
    if (_skipPlatformInit && prefsOverride == null) return;
    try {
      final prefs = await _getPrefs();
      await prefs.setStringList(
        'iky_dismissed_recent_ids',
        _dismissedRecentIds.toList(),
      );
    } catch (_) {}
  }

  Future<void> dismissRecentConversation(String convId) async {
    if (convId.isEmpty) return;
    if (_dismissedRecentIds.add(convId)) {
      notifyListeners();
      await _persistDismissedRecentIds();
    }
  }

  Future<void> dismissAllRecentConversations(Iterable<String> convIds) async {
    bool changed = false;
    for (final id in convIds) {
      if (id.isNotEmpty && _dismissedRecentIds.add(id)) {
        changed = true;
      }
    }
    if (changed) {
      notifyListeners();
      await _persistDismissedRecentIds();
    }
  }

  Future<void> restoreRecentConversation(String convId) async {
    if (_dismissedRecentIds.remove(convId)) {
      notifyListeners();
      await _persistDismissedRecentIds();
    }
  }

  Future<void> unhideRecentOnNewActivity(String convId) async {
    if (_dismissedRecentIds.remove(convId)) {
      notifyListeners();
      await _persistDismissedRecentIds();
    }
  }

  bool shouldStartNewChatForElapsed(Duration? elapsed) {
    switch (_returnNewChatPolicy) {
      case ReturnNewChatPolicy.immediately:
        return elapsed != null;
      case ReturnNewChatPolicy.after2Minutes:
        return elapsed != null && elapsed >= const Duration(minutes: 2);
      case ReturnNewChatPolicy.after15Minutes:
        return elapsed != null && elapsed >= const Duration(minutes: 15);
      case ReturnNewChatPolicy.never:
        return false;
    }
  }

  ThemeMode _parseThemeMode(String raw) {
    switch (raw) {
      case 'light':
        return ThemeMode.light;
      case 'dark':
        return ThemeMode.dark;
      default:
        return ThemeMode.system;
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    _themeMode = mode;
    notifyListeners();
    await _persistDurableProfile();
  }

  static SmoothModePreference _parseSmoothMode(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'on':
        return SmoothModePreference.on;
      case 'off':
        return SmoothModePreference.off;
      default:
        return SmoothModePreference.auto;
    }
  }

  Future<void> setSmoothMode(SmoothModePreference mode) async {
    _smoothMode = mode;
    notifyListeners();
    if (!_skipPlatformInit || prefsOverride != null) {
      try {
        final prefs = await _getPrefs();
        await prefs.setString('iky_smooth_mode', mode.name);
      } catch (_) {}
    }
    await _persistDurableProfile();
  }

  Future<void> setUse24HourFormat(bool value) async {
    _use24HourFormat = value;
    TimeFormatter.defaultUse24Hour = value;
    notifyListeners();
    final tasks = await _db.listTasks();
    await _notifications?.syncScheduledTasks(
      tasks,
      voiceService: _voice,
      spokenName: spokenName,
    );
    await _persistDurableProfile();
  }

  Future<void> setLearnFromChats(bool value) async {
    _learnFromChats = value;
    notifyListeners();
    await _persistDurableProfile();
  }

  bool get spokenShortSummary => _voice.shortSummaryMode;

  Future<void> setSpokenShortSummary(bool value) async {
    await _voice.setShortSummaryMode(value);
    notifyListeners();
  }

  /// Updates the user's saved name & optional spoken pronunciation, clears stale
  /// cached TTS audio, and re-caches all scheduled reminders with the new name.
  Future<void> setProfileName({
    required String name,
    String? pronunciation,
  }) async {
    final cleanName = normalizeDisplayName(name);
    if (validateName(cleanName) != null) return;
    final cleanPron = (pronunciation ?? _userPronunciation).trim();
    final changed = cleanName != _userName || cleanPron != _userPronunciation;
    _userName = cleanName;
    _userPronunciation = cleanPron;
    SafeLogger.registerSensitiveName(cleanName);
    notifyListeners();

    await _persistDurableProfile();

    if (changed) {
      await _voice.invalidateAllCache();
      final tasks = await _db.listTasks();
      await _notifications?.syncScheduledTasks(
        tasks,
        voiceService: _voice,
        spokenName: spokenName,
      );
      onProfileNameChanged?.call();
    }
  }

  Future<void> setUserName(String name) => setProfileName(name: name);

  Future<void> completeOnboarding({
    String? name,
    String? pronunciation,
  }) async {
    final incomingName = normalizeDisplayName(name ?? '');
    final incomingPron = (pronunciation ?? '').trim();
    final changed = (incomingName.isNotEmpty && incomingName != _userName) ||
        incomingPron != _userPronunciation;
    if (incomingName.isNotEmpty && validateName(incomingName) == null) {
      _userName = incomingName;
      _userPronunciation = incomingPron;
      SafeLogger.registerSensitiveName(incomingName);
    }
    _onboardingDone = true;
    _hasSetupMarker = true;
    _initError = null;
    _prefsLoaded = true;
    _isAppLocked = false;
    notifyListeners();
    await _persistDurableProfile();
    if (changed) {
      await _voice.invalidateAllCache();
      final tasks = await _db.listTasks();
      await _notifications?.syncScheduledTasks(
        tasks,
        voiceService: _voice,
        spokenName: spokenName,
      );
      onProfileNameChanged?.call();
    }
  }

  Future<void> replayOnboarding() async {
    _onboardingDone = false;
    notifyListeners();
  }

  Future<void> setBriefingTime(TimeOfDay time) async {
    _briefingTime = time;
    final hh = time.hour.toString().padLeft(2, '0');
    final mm = time.minute.toString().padLeft(2, '0');
    final tasks = await _db.listTasks();
    for (final t in tasks.where((t) => t.taskType == 'briefing')) {
      await _db.updateTask(
        taskId: t.id,
        timeOfDay: '$hh:$mm',
        cronExpression: '${time.minute} ${time.hour} * * *',
      );
    }
    final refreshed = await _db.listTasks();
    await _notifications?.syncScheduledTasks(
      refreshed,
      voiceService: _voice,
      spokenName: spokenName,
    );
    notifyListeners();
    await _persistDurableProfile();
  }

  Future<void> setDefaultTodoReminderTime(TimeOfDay time) async {
    _defaultTodoReminderTime = time;
    notifyListeners();
    await _persistDurableProfile();
  }

  Future<GoogleAuthResult> connectWithGoogle() async {
    if (_googleAuth == null) {
      return const GoogleAuthResult(
        ok: false,
        message: 'Google Sign-In is unavailable in this mode.',
      );
    }
    final res = await _googleAuth!.signIn();
    notifyListeners();
    return res;
  }

  Future<Map<String, dynamic>> verifyAndLinkEmail(
    String address,
    String appPassword, {
    String? imapHost,
    int? imapPort,
    bool? imapUseSsl,
    String? smtpHost,
    int? smtpPort,
  }) async {
    final res = await _email.verifyCredentials(
      address: address,
      appPassword: appPassword,
      host: imapHost,
      port: imapPort,
      useSsl: imapUseSsl,
    );
    if (res['ok'] == true) {
      await _secrets.saveLinkedAccounts(
        gmailAddress: address.trim(),
        gmailAppPassword: imapHost == null || imapHost == EmailService.imapHost
            ? appPassword
            : appPassword.trim(),
        imapHost: (imapHost ?? EmailService.imapHost).trim(),
        imapPort: imapPort ?? ((imapUseSsl ?? true) ? 993 : 143),
        imapUseSsl: imapUseSsl ?? true,
        smtpHost: smtpHost?.trim() ?? '',
        smtpPort: smtpPort ?? 587,
      );
    }
    notifyListeners();
    return res;
  }

  Future<void> disconnectEmail() async {
    await _googleAuth?.signOut();
    await _secrets.clearGmail();
    await _email.invalidateCacheAndClosePool();
    notifyListeners();
  }

  Future<bool> requestCalendarAccess() async {
    final res = await requestCalendarAccessWithStatus();
    return res == CalendarPermResult.granted;
  }

  Future<CalendarPermResult> requestCalendarAccessWithStatus() async {
    final res = await _calendar.requestPermissionWithStatus();
    await _notifications?.refreshPermissionStatus();
    notifyListeners();
    return res;
  }

  Future<bool> openPhoneAppSettings() => _calendar.openPhoneAppSettings();

  Future<void> refreshCalendarAccess() async {
    await _calendar.checkPermission();
    await _notifications?.refreshPermissionStatus();
    notifyListeners();
  }

  Future<void> setSelectedWritableCalendarId(String id) async {
    await _calendar.setSelectedWritableCalendarId(id);
    notifyListeners();
  }

  Future<({bool ok, String message})> enableGoogleCalendarRest() async {
    final res = await _calendar.enableGoogleCalendarRest();
    notifyListeners();
    return res;
  }

  Future<void> requestAllPermissions() async {
    await _notifications?.requestAllFriendlyPermissions();
    await _calendar.checkPermission();
    notifyListeners();
  }

  Future<bool> toggleAppLock(bool enable) async {
    if (_skipPlatformInit) {
      _appLockEnabled = enable;
      notifyListeners();
      return true;
    }
    final auth = LocalAuthentication();
    try {
      final supported = await auth.isDeviceSupported();
      if (!supported) {
        return false;
      }
      if (enable) {
        final ok = await auth.authenticate(
          localizedReason: 'Confirm fingerprint or PIN to turn on App Lock',
          options: const AuthenticationOptions(biometricOnly: false),
        );
        if (!ok) return false;
      }
      _appLockEnabled = enable;
      await _persistDurableProfile();
      await _syncWindowSecurityFlag();
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> toggleHideRecentsPreview(bool enable) async {
    _hideRecentsPreview = enable;
    notifyListeners();
    await _persistDurableProfile();
    await _syncWindowSecurityFlag();
  }

  void markAppBackgrounded({DateTime? nowOverride}) {
    final now = nowOverride ?? DateTime.now();
    _pendingResumeElapsed = null;
    if (_onboardingDone) {
      _chatBackgroundedAt ??= now;
    }
    if (!_appLockEnabled || !_onboardingDone) return;
    _backgroundedAt ??= now;
  }

  Duration? consumeResumeElapsedForNewChat({DateTime? nowOverride}) {
    if (_chatBackgroundedAt != null) {
      final elapsed =
          (nowOverride ?? DateTime.now()).difference(_chatBackgroundedAt!);
      _chatBackgroundedAt = null;
      _pendingResumeElapsed = null;
      return elapsed;
    }
    final pending = _pendingResumeElapsed;
    _pendingResumeElapsed = null;
    return pending;
  }

  void onAppResumed({DateTime? nowOverride}) {
    final now = nowOverride ?? DateTime.now();
    if (_chatBackgroundedAt != null) {
      _pendingResumeElapsed = now.difference(_chatBackgroundedAt!);
      _chatBackgroundedAt = null;
    }
    final bgAt = _backgroundedAt;
    _backgroundedAt = null;
    if (!_appLockEnabled || !_onboardingDone || bgAt == null) return;
    final elapsed = now.difference(bgAt);
    if (elapsed >= appLockBackgroundTimeout) {
      _isAppLocked = true;
      notifyListeners();
    }
  }

  Future<void> deleteAllUserData({VoidCallback? onAfterReset}) async {
    await _voice.stopSpeaking();
    await _voice.invalidateAllCache();
    await _email.invalidateCacheAndClosePool();
    await _notifications?.cancelAllNotifications();
    if (!_skipPlatformInit) {
      await AlarmAudioService.cancelAllScheduledAlarms();
      await BackgroundWorkerService.cancelAll();
      try {
        await _googleAuth?.signOut();
      } catch (_) {}
    }
    await _secrets.clearAllSecrets();
    await _db.wipeAllData();
    if (!_skipPlatformInit || prefsOverride != null || profileDirOverride != null) {
      await DiagnosticLogService.instance.clear();
      try {
        final prefs = await _getPrefs();
        await prefs.clear();
      } catch (_) {}
      try {
        final f = await _backupJsonFile();
        if (f != null && await f.exists()) {
          await f.delete();
        }
      } catch (_) {}
    } else {
      await DiagnosticLogService.instance.clearInMemoryOnly();
    }

    _userName = '';
    _userPronunciation = '';
    SafeLogger.registerSensitiveName('');
    _appLockEnabled = false;
    _hideRecentsPreview = false;
    _isAppLocked = false;
    _backgroundedAt = null;
    _chatBackgroundedAt = null;
    _pendingResumeElapsed = null;
    _returnNewChatPolicy = ReturnNewChatPolicy.after2Minutes;
    _dismissedRecentIds.clear();
    _onboardingDone = false;
    _hasSetupMarker = false;
    _initError = null;
    _prefsLoaded = true;
    _themeMode = ThemeMode.system;
    _use24HourFormat = false;
    TimeFormatter.defaultUse24Hour = false;
    _learnFromChats = true;
    _briefingTime = const TimeOfDay(hour: 8, minute: 30);
    _defaultTodoReminderTime = const TimeOfDay(hour: 9, minute: 0);
    await _syncWindowSecurityFlag();
    onAfterReset?.call();
    notifyListeners();
  }

  Future<bool> unlockApp() async {
    if (!_appLockEnabled || _skipPlatformInit) {
      _isAppLocked = false;
      notifyListeners();
      return true;
    }
    final auth = LocalAuthentication();
    try {
      final ok = await auth.authenticate(
        localizedReason: 'Unlock Iky',
        options: const AuthenticationOptions(
          biometricOnly: false,
          stickyAuth: true,
        ),
      );
      if (ok) {
        _isAppLocked = false;
        notifyListeners();
      }
      return ok;
    } catch (_) {
      return false;
    }
  }

  void lockIfEnabled() {
    if (_appLockEnabled && _onboardingDone) {
      _isAppLocked = true;
      notifyListeners();
    }
  }

  Future<bool> scheduleOneMinuteSpokenReminder() async {
    if (_notifications == null) return false;
    final cleanSpoken = spokenName;
    final cleanDisplay = _userName.trim();
    final spoken = cleanSpoken.isNotEmpty
        ? 'Hey $cleanSpoken, your one-minute reminder just went off.'
        : 'Your one-minute reminder just went off.';
    return _notifications!.scheduleSpokenOneShot(
      id: 95001,
      delay: const Duration(minutes: 1),
      title: 'Quick Reminder',
      body: '1-minute spoken reminder',
      payload: 'reminder_1m',
      voiceService: _voice,
      spokenText: spoken,
      spokenName: cleanSpoken,
      userName: cleanDisplay,
    );
  }

  Future<bool> scheduleThirtySecondSpokenReminder() async {
    if (_notifications == null) return false;
    final cleanSpoken = spokenName;
    final cleanDisplay = _userName.trim();
    final spoken = cleanSpoken.isNotEmpty
        ? 'Hey $cleanSpoken, your 30-second spoken reminder is working.'
        : 'Your 30-second spoken reminder is working.';
    return _notifications!.scheduleSpokenOneShot(
      id: 95030,
      delay: const Duration(seconds: 30),
      title: 'Test Reminder',
      body: '30-second spoken reminder',
      payload: 'reminder_30s',
      voiceService: _voice,
      spokenText: spoken,
      spokenName: cleanSpoken,
      userName: cleanDisplay,
    );
  }
}

enum ReturnNewChatPolicy {
  immediately,
  after2Minutes,
  after15Minutes,
  never,
}

extension ReturnNewChatPolicyDisplay on ReturnNewChatPolicy {
  String get label {
    switch (this) {
      case ReturnNewChatPolicy.immediately:
        return 'Immediately';
      case ReturnNewChatPolicy.after2Minutes:
        return 'After 2 minutes';
      case ReturnNewChatPolicy.after15Minutes:
        return 'After 15 minutes';
      case ReturnNewChatPolicy.never:
        return 'Never';
    }
  }
}
