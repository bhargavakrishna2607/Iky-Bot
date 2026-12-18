import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' show FrameTiming, PlatformDispatcher;

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

class FrameSample {
  final DateTime timestamp;
  final String screen;
  final String interaction;
  final double buildMs;
  final double rasterMs;
  final double totalMs;

  const FrameSample({
    required this.timestamp,
    required this.screen,
    required this.interaction,
    required this.buildMs,
    required this.rasterMs,
    required this.totalMs,
  });
}

class BucketPerformanceStats {
  final String key;
  final int frameCount;
  final double buildP50Ms;
  final double buildP90Ms;
  final double buildP99Ms;
  final double rasterP50Ms;
  final double rasterP90Ms;
  final double rasterP99Ms;
  final double totalP50Ms;
  final double totalP90Ms;
  final double totalP99Ms;
  final double over16Pct;
  final double over33Pct;

  const BucketPerformanceStats({
    required this.key,
    required this.frameCount,
    required this.buildP50Ms,
    required this.buildP90Ms,
    required this.buildP99Ms,
    required this.rasterP50Ms,
    required this.rasterP90Ms,
    required this.rasterP99Ms,
    required this.totalP50Ms,
    required this.totalP90Ms,
    required this.totalP99Ms,
    required this.over16Pct,
    required this.over33Pct,
  });

  String formatLine() {
    return '$key (n=$frameCount): '
        'total p50=${totalP50Ms.toStringAsFixed(1)}ms '
        'p90=${totalP90Ms.toStringAsFixed(1)}ms '
        'p99=${totalP99Ms.toStringAsFixed(1)}ms | '
        'build p90=${buildP90Ms.toStringAsFixed(1)}ms '
        'raster p90=${rasterP90Ms.toStringAsFixed(1)}ms | '
        '>16.7ms=${over16Pct.toStringAsFixed(1)}% '
        '>33ms=${over33Pct.toStringAsFixed(1)}%';
  }
}

/// Collects real frame build & raster timings in debug, profile, and RELEASE
/// builds via `SchedulerBinding.addTimingsCallback`, tracks per-screen and
/// per-interaction stats, and drives Auto Smooth Mode when 3s jank > 20%.
class PerformanceTracker extends ChangeNotifier {
  static final PerformanceTracker instance = PerformanceTracker._();
  static const int maxSamplesPerBucket = 300;
  static const int maxRecentWindowSamples = 360;
  static const double slowFrame16Ms = 16.7;
  static const double severeFrame33Ms = 33.0;
  static const Duration autoSmoothWindow = Duration(seconds: 3);
  static const double autoSmoothJankThreshold = 0.20;
  static const int autoSmoothMinFrames = 15;

  PerformanceTracker._();

  bool _started = false;
  bool _callbackRegistered = false;
  String _currentScreen = 'Home';
  String _currentInteraction = 'idle';
  DateTime? _interactionExpiry;
  double _refreshRateHz = 60.0;
  String _deviceModel = 'Unknown';
  bool _autoSmoothEngaged = false;

  final Map<String, ListQueue<FrameSample>> _buckets = {};
  final ListQueue<FrameSample> _recentWindow = ListQueue<FrameSample>();

  String get currentScreen => _currentScreen;
  String get currentInteraction => _effectiveInteraction();
  double get refreshRateHz => _refreshRateHz;
  double get frameBudgetMs =>
      _refreshRateHz > 0 ? (1000.0 / _refreshRateHz) : slowFrame16Ms;
  String get deviceModel => _deviceModel;
  bool get autoSmoothEngaged => _autoSmoothEngaged;
  int get totalRecordedFrames =>
      _buckets.values.fold<int>(0, (sum, q) => sum + q.length);

  void ensureStarted({bool skipPlatformProbe = false}) {
    if (_started) return;
    _started = true;
    if (!skipPlatformProbe) {
      _probeDisplayRate();
      _probeDeviceModel();
    }
    if (!_callbackRegistered) {
      try {
        SchedulerBinding.instance.addTimingsCallback(_handleTimings);
        _callbackRegistered = true;
      } catch (_) {}
    }
  }

  Future<void> _probeDisplayRate() async {
    try {
      final view = PlatformDispatcher.instance.views.firstOrNull;
      final hz = view?.display.refreshRate ?? 60.0;
      if (hz > 0 && hz.isFinite) {
        _refreshRateHz = hz;
      }
    } catch (_) {}
  }

  Future<void> _probeDeviceModel() async {
    if (kIsWeb) {
      _deviceModel = 'Web';
      return;
    }
    try {
      final info = await DeviceInfoPlugin().androidInfo;
      final brand = info.brand.trim();
      final model = info.model.trim();
      final release = info.version.release.trim();
      final combined =
          '${brand.isNotEmpty ? '$brand ' : ''}$model (Android $release)'.trim();
      if (combined.isNotEmpty) {
        _deviceModel = combined;
      }
    } catch (_) {}
  }

  @visibleForTesting
  void setDeviceMetaForTest({double? refreshRateHz, String? deviceModel}) {
    if (refreshRateHz != null && refreshRateHz > 0) {
      _refreshRateHz = refreshRateHz;
    }
    if (deviceModel != null && deviceModel.isNotEmpty) {
      _deviceModel = deviceModel;
    }
  }

  void setScreen(String screen) {
    final clean = screen.trim();
    if (clean.isEmpty || clean == _currentScreen) return;
    _currentScreen = clean;
    if (_interactionExpiry == null) {
      _currentInteraction = 'idle';
    }
  }

  void setInteraction(String interaction, {Duration? ttl}) {
    final clean = interaction.trim();
    if (clean.isEmpty) return;
    _currentInteraction = clean;
    _interactionExpiry = ttl != null ? DateTime.now().add(ttl) : null;
  }

  void clearInteraction([String ifMatches = '']) {
    if (ifMatches.isEmpty || _currentInteraction == ifMatches) {
      _currentInteraction = 'idle';
      _interactionExpiry = null;
    }
  }

  String _effectiveInteraction() {
    if (_interactionExpiry != null && DateTime.now().isAfter(_interactionExpiry!)) {
      _currentInteraction = 'idle';
      _interactionExpiry = null;
    }
    return _currentInteraction;
  }

  void _handleTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      final buildMs = t.buildDuration.inMicroseconds / 1000.0;
      final rasterMs = t.rasterDuration.inMicroseconds / 1000.0;
      final spanMs = t.totalSpan.inMicroseconds / 1000.0;
      final totalMs = math.max(spanMs, buildMs + rasterMs);
      recordFrameMs(
        buildMs: buildMs,
        rasterMs: rasterMs,
        totalMs: totalMs,
      );
    }
  }

  /// Records a single frame timing sample (also used by unit/benchmark tests).
  void recordFrameMs({
    required double buildMs,
    required double rasterMs,
    double? totalMs,
    String? screen,
    String? interaction,
    DateTime? timestamp,
  }) {
    final ts = timestamp ?? DateTime.now();
    final scr = screen ?? _currentScreen;
    final inter = interaction ?? _effectiveInteraction();
    final tot = totalMs ?? (buildMs + rasterMs);
    final sample = FrameSample(
      timestamp: ts,
      screen: scr,
      interaction: inter,
      buildMs: buildMs,
      rasterMs: rasterMs,
      totalMs: tot,
    );
    final key = '$scr / $inter';
    final queue = _buckets.putIfAbsent(key, () => ListQueue<FrameSample>());
    queue.addLast(sample);
    if (queue.length > maxSamplesPerBucket) {
      queue.removeFirst();
    }

    _recentWindow.addLast(sample);
    final cutoff = ts.subtract(autoSmoothWindow);
    while (_recentWindow.isNotEmpty &&
        (_recentWindow.length > maxRecentWindowSamples ||
            _recentWindow.first.timestamp.isBefore(cutoff))) {
      _recentWindow.removeFirst();
    }
    _evaluateAutoSmooth();
  }

  void _evaluateAutoSmooth() {
    if (_recentWindow.length < autoSmoothMinFrames) return;
    int slowCount = 0;
    for (final s in _recentWindow) {
      if (s.totalMs > slowFrame16Ms) {
        slowCount++;
      }
    }
    final jankRatio = slowCount / _recentWindow.length;
    if (!_autoSmoothEngaged && jankRatio > autoSmoothJankThreshold) {
      _autoSmoothEngaged = true;
      notifyListeners();
    }
  }

  @visibleForTesting
  void setAutoSmoothEngagedForTest(bool engaged) {
    if (_autoSmoothEngaged != engaged) {
      _autoSmoothEngaged = engaged;
      notifyListeners();
    }
  }

  void resetStats() {
    _buckets.clear();
    _recentWindow.clear();
    _autoSmoothEngaged = false;
    notifyListeners();
  }

  static double _percentile(List<double> sorted, double pct) {
    if (sorted.isEmpty) return 0.0;
    final idx = ((sorted.length - 1) * pct).round().clamp(0, sorted.length - 1);
    return sorted[idx];
  }

  static BucketPerformanceStats _computeStats(
    String key,
    Iterable<FrameSample> samples,
  ) {
    final list = samples.toList(growable: false);
    if (list.isEmpty) {
      return BucketPerformanceStats(
        key: key,
        frameCount: 0,
        buildP50Ms: 0,
        buildP90Ms: 0,
        buildP99Ms: 0,
        rasterP50Ms: 0,
        rasterP90Ms: 0,
        rasterP99Ms: 0,
        totalP50Ms: 0,
        totalP90Ms: 0,
        totalP99Ms: 0,
        over16Pct: 0,
        over33Pct: 0,
      );
    }
    final builds = list.map((e) => e.buildMs).toList()..sort();
    final rasters = list.map((e) => e.rasterMs).toList()..sort();
    final totals = list.map((e) => e.totalMs).toList()..sort();
    int over16 = 0;
    int over33 = 0;
    for (final s in list) {
      if (s.totalMs > slowFrame16Ms) over16++;
      if (s.totalMs > severeFrame33Ms) over33++;
    }
    return BucketPerformanceStats(
      key: key,
      frameCount: list.length,
      buildP50Ms: _percentile(builds, 0.50),
      buildP90Ms: _percentile(builds, 0.90),
      buildP99Ms: _percentile(builds, 0.99),
      rasterP50Ms: _percentile(rasters, 0.50),
      rasterP90Ms: _percentile(rasters, 0.90),
      rasterP99Ms: _percentile(rasters, 0.99),
      totalP50Ms: _percentile(totals, 0.50),
      totalP90Ms: _percentile(totals, 0.90),
      totalP99Ms: _percentile(totals, 0.99),
      over16Pct: (over16 * 100.0) / list.length,
      over33Pct: (over33 * 100.0) / list.length,
    );
  }

  List<BucketPerformanceStats> snapshotBuckets() {
    final keys = _buckets.keys.toList()..sort();
    return keys
        .map((k) => _computeStats(k, _buckets[k]!))
        .where((s) => s.frameCount > 0)
        .toList();
  }

  BucketPerformanceStats overallStats() {
    final all = <FrameSample>[
      for (final q in _buckets.values) ...q,
    ];
    return _computeStats('Overall', all);
  }

  String formatReport({String smoothModeLabel = 'Auto'}) {
    final overall = overallStats();
    final buckets = snapshotBuckets();
    final buf = StringBuffer()
      ..writeln('Iky Performance Report')
      ..writeln('Device: $_deviceModel')
      ..writeln(
        'Display: ${_refreshRateHz.toStringAsFixed(0)} Hz '
        '(budget ${frameBudgetMs.toStringAsFixed(1)} ms)',
      )
      ..writeln(
        'Smooth mode: $smoothModeLabel'
        '${_autoSmoothEngaged ? ' (auto-engaged)' : ''}',
      )
      ..writeln(overall.formatLine());
    if (buckets.isNotEmpty) {
      buf.writeln('\nPer screen / interaction:');
      for (final b in buckets) {
        buf.writeln('• ${b.formatLine()}');
      }
    }
    return buf.toString().trim();
  }
}
