import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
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
import '../utils/time_formatter.dart';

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

  String _userName = '';
  String _userPronunciation = '';
  bool _onboardingDone = false;
  bool _prefsLoaded = false;
  ThemeMode _themeMode = ThemeMode.system;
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
  })  : _secrets = secrets,
        _db = db,
        _email = email,
        _googleAuth = googleAuth,
        _calendar = calendar,
        _voice = voice,
        _notifications = notifications,
        _skipPlatformInit = skipPlatformInit {
    TimeFormatter.defaultUse24Hour = _use24HourFormat;
    if (skipPlatformInit) {
      _prefsLoaded = true;
      _onboardingDone = true;
    } else {
      _init();
    }
  }

  String get userName => _userName;
  String get userPronunciation => _userPronunciation;
  String get spokenName => _userPronunciation.trim().isNotEmpty
      ? _userPronunciation.trim()
      : _userName.trim();
  bool get onboardingDone => _onboardingDone;
  bool get prefsLoaded => _prefsLoaded;
  ThemeMode get themeMode => _themeMode;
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

  Future<void> initialize() => _init();

  Future<void> _init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _userName = normalizeDisplayName(prefs.getString('iky_user_name') ?? '');
      _userPronunciation =
          (prefs.getString('iky_user_pronunciation') ?? '').trim();
      _onboardingDone = prefs.getBool('iky_onboarding_done') ?? false;
      final themeStr = prefs.getString('iky_theme_mode') ?? 'system';
      _themeMode = _parseThemeMode(themeStr);
      _appLockEnabled = prefs.getBool('iky_app_lock') ?? false;
      _hideRecentsPreview = prefs.getBool('iky_hide_recents') ?? false;
      _isAppLocked = _appLockEnabled && _onboardingDone;
      SafeLogger.registerSensitiveName(_userName);
      _use24HourFormat = prefs.getBool('iky_use_24h') ?? false;
      TimeFormatter.defaultUse24Hour = _use24HourFormat;
      _learnFromChats = prefs.getBool('iky_learn_from_chats') ?? true;

      final bh = prefs.getInt('iky_briefing_hour') ?? 8;
      final bm = prefs.getInt('iky_briefing_minute') ?? 30;
      _briefingTime = TimeOfDay(hour: bh, minute: bm);
      final th = prefs.getInt('iky_todo_reminder_hour') ?? 9;
      final tm = prefs.getInt('iky_todo_reminder_minute') ?? 0;
      _defaultTodoReminderTime = TimeOfDay(hour: th, minute: tm);
    } catch (_) {}
    await _calendar.initialize();
    await _syncWindowSecurityFlag();
    _prefsLoaded = true;
    notifyListeners();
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
    if (_skipPlatformInit) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final val = mode == ThemeMode.light
          ? 'light'
          : (mode == ThemeMode.dark ? 'dark' : 'system');
      await prefs.setString('iky_theme_mode', val);
    } catch (_) {}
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
    if (_skipPlatformInit) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('iky_use_24h', value);
    } catch (_) {}
  }

  Future<void> setLearnFromChats(bool value) async {
    _learnFromChats = value;
    notifyListeners();
    if (_skipPlatformInit) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('iky_learn_from_chats', value);
    } catch (_) {}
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

    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('iky_user_name', cleanName);
        if (cleanPron.isEmpty) {
          await prefs.remove('iky_user_pronunciation');
        } else {
          await prefs.setString('iky_user_pronunciation', cleanPron);
        }
      } catch (_) {}
    }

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
    _isAppLocked = false;
    notifyListeners();
    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('iky_onboarding_done', true);
        await prefs.setString('iky_user_name', _userName);
        if (_userPronunciation.isEmpty) {
          await prefs.remove('iky_user_pronunciation');
        } else {
          await prefs.setString('iky_user_pronunciation', _userPronunciation);
        }
      } catch (_) {}
    }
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

    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt('iky_briefing_hour', time.hour);
        await prefs.setInt('iky_briefing_minute', time.minute);
      } catch (_) {}
    }
  }

  Future<void> setDefaultTodoReminderTime(TimeOfDay time) async {
    _defaultTodoReminderTime = time;
    notifyListeners();
    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt('iky_todo_reminder_hour', time.hour);
        await prefs.setInt('iky_todo_reminder_minute', time.minute);
      } catch (_) {}
    }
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
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('iky_app_lock', enable);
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
    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('iky_hide_recents', enable);
      } catch (_) {}
      await _syncWindowSecurityFlag();
    }
  }

  void markAppBackgrounded({DateTime? nowOverride}) {
    if (!_appLockEnabled || !_onboardingDone) return;
    _backgroundedAt ??= nowOverride ?? DateTime.now();
  }

  void onAppResumed({DateTime? nowOverride}) {
    final bgAt = _backgroundedAt;
    _backgroundedAt = null;
    if (!_appLockEnabled || !_onboardingDone || bgAt == null) return;
    final elapsed = (nowOverride ?? DateTime.now()).difference(bgAt);
    if (elapsed >= appLockBackgroundTimeout) {
      _isAppLocked = true;
      notifyListeners();
    }
  }

  Future<void> deleteAllUserData({VoidCallback? onAfterReset}) async {
    await _voice.stopSpeaking();
    await _voice.invalidateAllCache();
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
    if (!_skipPlatformInit) {
      await DiagnosticLogService.instance.clear();
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.clear();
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
    _onboardingDone = false;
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
}
