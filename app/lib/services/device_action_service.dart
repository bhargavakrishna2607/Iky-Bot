import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'diagnostic_log_service.dart';

class DeviceActionResult {
  final bool ok;
  final String message;
  final bool needsPermission;

  const DeviceActionResult({
    required this.ok,
    required this.message,
    this.needsPermission = false,
  });
}

class DeviceActionDefinition {
  final String id;
  final String title;
  final String description;

  const DeviceActionDefinition({
    required this.id,
    required this.title,
    required this.description,
  });
}

/// Modular registry and Android DeviceAdmin controller for local device actions
/// such as `lock_screen`.
class DeviceActionService extends ChangeNotifier {
  static const MethodChannel _systemChannel = MethodChannel('iky/system');
  static const String _prefAskBeforeLock = 'iky_ask_before_locking';

  static const List<DeviceActionDefinition> registeredActions = [
    DeviceActionDefinition(
      id: 'lock_screen',
      title: 'Lock phone screen',
      description: 'Locks your display right away when you ask Iky.',
    ),
  ];

  final bool _skipPlatformInit;
  bool _deviceAdminActive = false;
  bool _askBeforeLocking = false;
  String? _lastError;

  @visibleForTesting
  Future<bool> Function()? adminStatusOverride;
  @visibleForTesting
  Future<bool> Function()? requestAdminOverride;
  @visibleForTesting
  Future<bool> Function()? deactivateAdminOverride;
  @visibleForTesting
  Future<Map<String, dynamic>> Function()? lockScreenOverride;

  DeviceActionService({bool skipPlatformInit = false})
      : _skipPlatformInit = skipPlatformInit;

  bool get deviceAdminActive => _deviceAdminActive;
  bool get canAttemptLock => adminStatusOverride != null
      ? _deviceAdminActive
      : (_deviceAdminActive || lockScreenOverride != null);
  bool get askBeforeLocking => _askBeforeLocking;
  String? get lastError => _lastError;

  Future<void> initialize() async {
    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        _askBeforeLocking = prefs.getBool(_prefAskBeforeLock) ?? false;
      } catch (_) {}
    }
    await refreshStatus();
  }

  Future<bool> refreshStatus() async {
    if (adminStatusOverride != null) {
      _deviceAdminActive = await adminStatusOverride!();
      notifyListeners();
      return _deviceAdminActive;
    }
    if (_skipPlatformInit || kIsWeb) return _deviceAdminActive;
    try {
      final active =
          await _systemChannel.invokeMethod<bool>('isDeviceAdminActive');
      _deviceAdminActive = active == true;
    } catch (_) {}
    notifyListeners();
    return _deviceAdminActive;
  }

  Future<bool> requestPermission() async {
    _lastError = null;
    if (requestAdminOverride != null) {
      final ok = await requestAdminOverride!();
      _deviceAdminActive = ok;
      notifyListeners();
      return ok;
    }
    if (_skipPlatformInit || kIsWeb) return false;
    try {
      final granted =
          await _systemChannel.invokeMethod<bool>('requestDeviceAdmin');
      _deviceAdminActive = granted == true;
      DiagnosticLogService.instance.log(
        'DeviceAction',
        'Device admin activation result: $_deviceAdminActive',
      );
      notifyListeners();
      return _deviceAdminActive;
    } catch (e) {
      _lastError = 'Could not open Android Device Admin prompt.';
      DiagnosticLogService.instance.log(
        'DeviceAction',
        'Device admin prompt failed: ${e.runtimeType}',
      );
      notifyListeners();
      return false;
    }
  }

  Future<bool> deactivatePermission() async {
    if (deactivateAdminOverride != null) {
      final ok = await deactivateAdminOverride!();
      if (ok) _deviceAdminActive = false;
      notifyListeners();
      return ok;
    }
    if (_skipPlatformInit || kIsWeb) return false;
    try {
      final ok =
          await _systemChannel.invokeMethod<bool>('deactivateDeviceAdmin');
      await refreshStatus();
      DiagnosticLogService.instance.log(
        'DeviceAction',
        'Deactivated device admin: $ok',
      );
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> setAskBeforeLocking(bool value) async {
    _askBeforeLocking = value;
    notifyListeners();
    if (_skipPlatformInit) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefAskBeforeLock, value);
    } catch (_) {}
  }

  Future<DeviceActionResult> lockScreen() async {
    final active = await refreshStatus();
    if (!active && lockScreenOverride == null) {
      _lastError = 'Screen lock permission is off.';
      notifyListeners();
      return const DeviceActionResult(
        ok: false,
        needsPermission: true,
        message:
            'Screen lock needs permission first. Open Settings -> Device Actions to turn it on.',
      );
    }

    try {
      final Map<String, dynamic> res;
      if (lockScreenOverride != null) {
        res = await lockScreenOverride!();
      } else if (_skipPlatformInit || kIsWeb) {
        res = const {'ok': false, 'reason': 'unavailable_on_platform'};
      } else {
        final raw =
            await _systemChannel.invokeMapMethod<String, dynamic>('lockScreenNow');
        res = raw ?? const {'ok': false, 'reason': 'lock_failed'};
      }

      if (res['ok'] == true) {
        _lastError = null;
        DiagnosticLogService.instance.log('DeviceAction', 'Locked device screen');
        return const DeviceActionResult(
          ok: true,
          message: 'Locked your screen.',
        );
      }

      final reason = (res['reason'] ?? '').toString();
      final isInactive =
          reason == 'device_admin_inactive' || reason == 'permission_denied';
      final msg = isInactive
          ? 'Android refused to lock the screen because Device Admin permission is off.'
          : 'Could not lock the screen right now (${reason.isEmpty ? 'unknown error' : reason}).';
      _lastError = msg;
      DiagnosticLogService.instance.log('DeviceAction', 'Lock failed: $reason');
      notifyListeners();
      return DeviceActionResult(
        ok: false,
        needsPermission: isInactive,
        message: msg,
      );
    } catch (e) {
      final msg = 'Could not lock the screen (${e.runtimeType}).';
      _lastError = msg;
      notifyListeners();
      return DeviceActionResult(ok: false, message: msg);
    }
  }
}
