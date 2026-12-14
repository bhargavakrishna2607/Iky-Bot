import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../services/safe_logger.dart';

class StartupStageEntry {
  final String stage;
  final int elapsedMs;
  final int deltaMs;
  final String detail;

  const StartupStageEntry({
    required this.stage,
    required this.elapsedMs,
    required this.deltaMs,
    this.detail = '',
  });

  String get formatted {
    final suffix = detail.isEmpty ? '' : ' ($detail)';
    return '+${elapsedMs}ms [Δ${deltaMs}ms] $stage$suffix';
  }
}

/// Lightweight monotonic startup profiler recording stages to both `IKY_STARTUP`
/// logcat and the hidden Settings diagnostic "Startup report" tab (no secrets).
class StartupTrace extends ChangeNotifier {
  StartupTrace._();
  static final StartupTrace instance = StartupTrace._();

  static const MethodChannel _systemChannel = MethodChannel('iky/system');

  final Stopwatch _watch = Stopwatch();
  final List<StartupStageEntry> _entries = [];
  int _lastMs = 0;

  List<StartupStageEntry> get entries => List.unmodifiable(_entries);

  List<String> get reportLines =>
      _entries.map((e) => e.formatted).toList(growable: false);

  int? elapsedFor(String stage) {
    for (final e in _entries.reversed) {
      if (e.stage == stage) return e.elapsedMs;
    }
    return null;
  }

  void startProcess() {
    _entries.clear();
    _lastMs = 0;
    _watch
      ..reset()
      ..start();
    mark('process_start');
  }

  void mark(String stage, {String detail = ''}) {
    if (!_watch.isRunning) {
      _watch.start();
    }
    final nowMs = _watch.elapsedMilliseconds;
    final delta = (nowMs - _lastMs).clamp(0, nowMs);
    _lastMs = nowMs;
    final safeDetail = SafeLogger.redact(detail);
    final entry = StartupStageEntry(
      stage: stage,
      elapsedMs: nowMs,
      deltaMs: delta,
      detail: safeDetail,
    );
    _entries.add(entry);
    final msg = entry.formatted;
    if (kDebugMode) {
      debugPrint('[IKY_STARTUP] $msg');
    }
    // Emit native Android Log.i("IKY_STARTUP", ...) so adb logcat captures release runs too.
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      _systemChannel
          .invokeMethod<void>('logStartupStage', {'message': msg})
          .catchError((_) {});
    }
    notifyListeners();
  }
}
