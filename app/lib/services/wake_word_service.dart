import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:porcupine_flutter/porcupine_error.dart';
import 'package:porcupine_flutter/porcupine_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diagnostic_log_service.dart';
import 'secret_store_service.dart';

enum WakeWordStatus {
  off,
  needsKey,
  listening,
  pausedForSpeech,
  stoppedByAndroid,
  needsRestart,
  error,
}

/// Swappable offline wake-word engine interface so Porcupine can be swapped
/// without changing any UI, foreground service, or assistant wiring.
abstract class WakeWordEngine {
  Future<void> initialize({
    required String accessKey,
    required String keywordPath,
    required double sensitivity,
    required void Function() onDetected,
    required void Function(String reason) onError,
  });

  Future<void> start();
  Future<void> stop();
  Future<void> dispose();
}

class PorcupineWakeWordEngine implements WakeWordEngine {
  PorcupineManager? _manager;

  @override
  Future<void> initialize({
    required String accessKey,
    required String keywordPath,
    required double sensitivity,
    required void Function() onDetected,
    required void Function(String reason) onError,
  }) async {
    await dispose();
    try {
      _manager = await PorcupineManager.fromKeywordPaths(
        accessKey,
        [keywordPath],
        (int _) => onDetected(),
        sensitivities: [sensitivity.clamp(0.1, 0.99)],
        errorCallback: (PorcupineException e) {
          onError(e.message ?? e.runtimeType.toString());
        },
      );
    } on PorcupineException catch (e) {
      throw StateError(e.message ?? 'Could not initialize wake word engine.');
    }
  }

  @override
  Future<void> start() async {
    await _manager?.start();
  }

  @override
  Future<void> stop() async {
    await _manager?.stop();
  }

  @override
  Future<void> dispose() async {
    try {
      await _manager?.stop();
    } catch (_) {}
    try {
      await _manager?.delete();
    } catch (_) {}
    _manager = null;
  }
}

/// Manages optional hands-free `"Hey Iky"` wake word detection (OFF by default).
class WakeWordService extends ChangeNotifier {
  static const MethodChannel _systemChannel = MethodChannel('iky/system');
  static const String _prefEnabled = 'iky_wake_word_enabled';
  static const String _prefSensitivity = 'iky_wake_word_sensitivity';
  static const String _prefKeywordPath = 'iky_wake_word_ppn_path';
  static const String _prefKeywordName = 'iky_wake_word_ppn_name';

  final SecretStoreService _secrets;
  final bool _skipPlatformInit;

  WakeWordEngine? _engine;
  bool _enabled = false;
  double _sensitivity = 0.55;
  String _keywordPath = '';
  String _keywordName = '';
  bool _pausedForSpeech = false;
  bool _stoppedByAndroid = false;
  bool _needsRestart = false;
  String? _lastError;
  DateTime? _lastDetectedAt;

  VoidCallback? onWakeWordTriggered;

  @visibleForTesting
  WakeWordEngine Function()? engineFactoryOverride;
  @visibleForTesting
  Future<bool> Function()? micPermissionOverride;

  WakeWordService(
    this._secrets, {
    bool skipPlatformInit = false,
  })  : _skipPlatformInit = skipPlatformInit;

  bool get enabled => _enabled;
  double get sensitivity => _sensitivity;
  String get keywordPath => _keywordPath;
  String get keywordName => _keywordName;
  bool get hasKeywordFile => _keywordPath.isNotEmpty;
  bool get hasAccessKey => _secrets.hasPicovoiceKey;
  bool get pausedForSpeech => _pausedForSpeech;
  String? get lastError => _lastError;
  DateTime? get lastDetectedAt => _lastDetectedAt;

  WakeWordStatus get status {
    if (!_enabled) return WakeWordStatus.off;
    if (!hasAccessKey || !hasKeywordFile) return WakeWordStatus.needsKey;
    if (_pausedForSpeech) return WakeWordStatus.pausedForSpeech;
    if (_lastError != null && _lastError!.isNotEmpty) {
      return WakeWordStatus.error;
    }
    if (_stoppedByAndroid) return WakeWordStatus.stoppedByAndroid;
    if (_needsRestart) return WakeWordStatus.needsRestart;
    return WakeWordStatus.listening;
  }

  String get statusLabel {
    switch (status) {
      case WakeWordStatus.off:
        return 'Off';
      case WakeWordStatus.needsKey:
        return !hasAccessKey
            ? 'Needs Picovoice key'
            : 'Needs Hey Iky .ppn file';
      case WakeWordStatus.listening:
        return 'Listening for Hey Iky';
      case WakeWordStatus.pausedForSpeech:
        return 'Paused during voice reply';
      case WakeWordStatus.stoppedByAndroid:
        return 'Stopped by Android';
      case WakeWordStatus.needsRestart:
        return 'Needs restart';
      case WakeWordStatus.error:
        return 'Error';
    }
  }

  Future<void> initialize() async {
    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        _enabled = prefs.getBool(_prefEnabled) ?? false;
        _sensitivity = prefs.getDouble(_prefSensitivity) ?? 0.55;
        _keywordPath = prefs.getString(_prefKeywordPath) ?? '';
        _keywordName = prefs.getString(_prefKeywordName) ?? '';
      } catch (_) {}
    }

    if (_enabled) {
      await _syncNativeStatusOnLaunch();
      if (hasAccessKey && hasKeywordFile) {
        await startListeningIfConfigured();
      }
    }
    notifyListeners();
  }

  Future<void> _syncNativeStatusOnLaunch() async {
    if (_skipPlatformInit || kIsWeb) return;
    try {
      final raw = await _systemChannel
          .invokeMapMethod<String, dynamic>('getWakeWordNativeStatus');
      if (raw != null && raw['stoppedBySystem'] == true) {
        _stoppedByAndroid = true;
        _needsRestart = true;
        DiagnosticLogService.instance.log(
          'WakeWord',
          'Wake word foreground service was stopped by Android/OEM battery manager.',
        );
      }
    } catch (_) {}
  }

  Future<void> refreshNativeStatus() async {
    if (!_enabled) return;
    if (!_skipPlatformInit && !kIsWeb) {
      try {
        final raw = await _systemChannel
            .invokeMapMethod<String, dynamic>('getWakeWordNativeStatus');
        if (raw != null) {
          final running = raw['running'] == true;
          final stoppedBySys = raw['stoppedBySystem'] == true;
          if (stoppedBySys || (!running && _engine != null)) {
            _stoppedByAndroid = stoppedBySys;
            _needsRestart = !running;
          }
        }
      } catch (_) {}
    }
    notifyListeners();
  }

  Future<({bool ok, String message})> pickKeywordFile() async {
    if (_skipPlatformInit || kIsWeb) {
      return (ok: false, message: 'File picker unavailable here.');
    }
    try {
      final res =
          await _systemChannel.invokeMapMethod<String, dynamic>('pickWakeWordFile');
      if (res == null) {
        return (ok: false, message: 'No file selected.');
      }
      if (res['ok'] != true) {
        return (
          ok: false,
          message:
              (res['reason'] ?? 'Please pick a valid .ppn keyword file.').toString(),
        );
      }
      final path = (res['path'] ?? '').toString();
      final name = (res['name'] ?? 'hey_iky.ppn').toString();
      await setKeywordFile(path: path, name: name);
      return (ok: true, message: 'Loaded $name');
    } catch (e) {
      return (ok: false, message: 'Could not read keyword file (${e.runtimeType}).');
    }
  }

  Future<void> setKeywordFile({
    required String path,
    required String name,
  }) async {
    _keywordPath = path.trim();
    _keywordName = name.trim();
    _lastError = null;
    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_prefKeywordPath, _keywordPath);
        await prefs.setString(_prefKeywordName, _keywordName);
      } catch (_) {}
    }
    notifyListeners();
    if (_enabled) {
      await startListeningIfConfigured();
    }
  }

  Future<void> setSensitivity(double value) async {
    _sensitivity = value.clamp(0.2, 0.9);
    notifyListeners();
    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setDouble(_prefSensitivity, _sensitivity);
      } catch (_) {}
    }
    if (_enabled && hasAccessKey && hasKeywordFile) {
      await startListeningIfConfigured();
    }
  }

  Future<({bool ok, String message})> setEnabled(bool enable) async {
    _enabled = enable;
    _lastError = null;
    _stoppedByAndroid = false;
    _needsRestart = false;
    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_prefEnabled, enable);
      } catch (_) {}
    }
    if (!enable) {
      await _stopEngineAndForeground();
      notifyListeners();
      return (ok: true, message: 'Hey Iky wake word turned off.');
    }

    if (!hasAccessKey || !hasKeywordFile) {
      notifyListeners();
      return (
        ok: false,
        message:
            'Add your Picovoice AccessKey and Hey Iky .ppn file to start listening.',
      );
    }

    final res = await startListeningIfConfigured();
    if (!res.ok) {
      notifyListeners();
      return res;
    }
    notifyListeners();
    return (ok: true, message: 'Listening for Hey Iky.');
  }

  Future<({bool ok, String message})> startListeningIfConfigured() async {
    if (!_enabled) return (ok: false, message: 'Wake word is turned off.');
    final key = await _secrets.readSecret(SecretKeyType.picovoiceAccessKey);
    if (key.isEmpty) {
      _lastError = null;
      notifyListeners();
      return (ok: false, message: 'Add your Picovoice AccessKey first.');
    }
    if (_keywordPath.isEmpty) {
      _lastError = null;
      notifyListeners();
      return (ok: false, message: 'Choose your Hey Iky .ppn keyword file.');
    }
    if (!_skipPlatformInit && engineFactoryOverride == null) {
      final f = File(_keywordPath);
      if (!await f.exists()) {
        _lastError = 'Saved .ppn file could not be found. Pick it again.';
        notifyListeners();
        return (ok: false, message: _lastError!);
      }
    }

    final micOk = await _ensureMicPermission();
    if (!micOk) {
      _lastError = 'Microphone permission is required for Hey Iky.';
      notifyListeners();
      return (ok: false, message: _lastError!);
    }

    try {
      if (!_skipPlatformInit && !kIsWeb) {
        await _systemChannel.invokeMethod<bool>('startWakeWordForeground');
      }
      await _engine?.dispose();
      _engine = engineFactoryOverride != null
          ? engineFactoryOverride!()
          : PorcupineWakeWordEngine();
      await _engine!.initialize(
        accessKey: key,
        keywordPath: _keywordPath,
        sensitivity: _sensitivity,
        onDetected: _handleDetected,
        onError: (reason) {
          _lastError = reason;
          _needsRestart = true;
          DiagnosticLogService.instance.log('WakeWord', 'Engine error: $reason');
          notifyListeners();
        },
      );
      await _engine!.start();
      _lastError = null;
      _stoppedByAndroid = false;
      _needsRestart = false;
      _pausedForSpeech = false;
      notifyListeners();
      return (ok: true, message: 'Listening for Hey Iky.');
    } catch (e) {
      _lastError = 'Could not start wake word (${e.toString()}).';
      _needsRestart = true;
      await _stopEngineOnly();
      notifyListeners();
      return (ok: false, message: _lastError!);
    }
  }

  Future<bool> _ensureMicPermission() async {
    if (micPermissionOverride != null) return micPermissionOverride!();
    if (_skipPlatformInit || kIsWeb) return true;
    try {
      var st = await Permission.microphone.status;
      if (!st.isGranted && !st.isPermanentlyDenied) {
        st = await Permission.microphone.request();
      }
      return st.isGranted;
    } catch (_) {
      return false;
    }
  }

  void _handleDetected() {
    final now = DateTime.now();
    if (_lastDetectedAt != null &&
        now.difference(_lastDetectedAt!) < const Duration(seconds: 2)) {
      return;
    }
    _lastDetectedAt = now;
    DiagnosticLogService.instance.log('WakeWord', 'Detected "Hey Iky"');
    unawaited(pauseForActiveSpeech().then((_) {
      HapticFeedback.mediumImpact();
      onWakeWordTriggered?.call();
    }));
  }

  @visibleForTesting
  void simulateWakeWordDetected() => _handleDetected();

  /// Temporarily pauses wake-word microphone ownership so SpeechToText / Iky Live
  /// can acquire Android AudioFocus cleanly without mic contention.
  Future<void> pauseForActiveSpeech() async {
    if (!_enabled || _pausedForSpeech) return;
    _pausedForSpeech = true;
    try {
      await _engine?.stop();
    } catch (_) {}
    notifyListeners();
  }

  Future<void> resumeAfterSpeech() async {
    if (!_enabled || !_pausedForSpeech) return;
    _pausedForSpeech = false;
    if (_engine != null) {
      try {
        await _engine!.start();
        notifyListeners();
        return;
      } catch (_) {}
    }
    await startListeningIfConfigured();
  }

  Future<void> _stopEngineOnly() async {
    try {
      await _engine?.dispose();
    } catch (_) {}
    _engine = null;
  }

  Future<void> _stopEngineAndForeground() async {
    await _stopEngineOnly();
    _pausedForSpeech = false;
    if (!_skipPlatformInit && !kIsWeb) {
      try {
        await _systemChannel.invokeMethod<bool>('stopWakeWordForeground');
      } catch (_) {}
    }
  }

  Future<void> wipeForDataReset() async {
    _enabled = false;
    _keywordPath = '';
    _keywordName = '';
    _lastError = null;
    _stoppedByAndroid = false;
    _needsRestart = false;
    await _stopEngineAndForeground();
    notifyListeners();
  }

  @override
  void dispose() {
    unawaited(_stopEngineOnly());
    super.dispose();
  }
}
