import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart' show kProfileMode;
import 'package:flutter/scheduler.dart';

/// Zero-overhead profile-mode-only frame & tab-switch recorder exposed on
/// localhost:9876 via `adb forward tcp:9876 tcp:9876`. Completely no-op in release.
class PerfProbe {
  PerfProbe._();
  static final PerfProbe instance = PerfProbe._();

  final List<double> _buildMs = [];
  final List<double> _rasterMs = [];
  final List<double> _totalMs = [];
  final List<Map<String, dynamic>> _tabSwitches = [];
  bool _started = false;
  HttpServer? _server;

  void start() {
    if (!kProfileMode || _started) return;
    _started = true;
    SchedulerBinding.instance.addTimingsCallback((timings) {
      for (final t in timings) {
        _buildMs.add(t.buildDuration.inMicroseconds / 1000.0);
        _rasterMs.add(t.rasterDuration.inMicroseconds / 1000.0);
        _totalMs.add(t.totalSpan.inMicroseconds / 1000.0);
      }
    });
    _startLoopbackServer();
  }

  void recordTabSwitch(int toIndex, int firstFrameMs) {
    if (!kProfileMode) return;
    _tabSwitches.add({'to': toIndex, 'ms': firstFrameMs});
  }

  void reset() {
    _buildMs.clear();
    _rasterMs.clear();
    _totalMs.clear();
    _tabSwitches.clear();
  }

  Map<String, dynamic> summary() {
    Map<String, dynamic> stats(List<double> raw) {
      if (raw.isEmpty) {
        return {'count': 0, 'p50': 0.0, 'p95': 0.0, 'max': 0.0};
      }
      final s = List<double>.from(raw)..sort();
      final p50 = s[(s.length * 0.50).floor().clamp(0, s.length - 1)];
      final p95 = s[(s.length * 0.95).floor().clamp(0, s.length - 1)];
      return {
        'count': s.length,
        'p50': double.parse(p50.toStringAsFixed(2)),
        'p95': double.parse(p95.toStringAsFixed(2)),
        'max': double.parse(s.last.toStringAsFixed(2)),
      };
    }

    int over16 = 0;
    int over32 = 0;
    for (final v in _totalMs) {
      if (v > 16.67) over16++;
      if (v > 32.0) over32++;
    }
    int tabMax = 0;
    double tabAvg = 0;
    if (_tabSwitches.isNotEmpty) {
      int sum = 0;
      for (final m in _tabSwitches) {
        final v = (m['ms'] as int?) ?? 0;
        sum += v;
        tabMax = math.max(tabMax, v);
      }
      tabAvg = double.parse((sum / _tabSwitches.length).toStringAsFixed(1));
    }

    return {
      'frames': _totalMs.length,
      'over16ms': over16,
      'over32ms': over32,
      'build': stats(_buildMs),
      'raster': stats(_rasterMs),
      'total': stats(_totalMs),
      'tabSwitches': _tabSwitches,
      'tabAvgMs': tabAvg,
      'tabMaxMs': tabMax,
    };
  }

  Future<void> _startLoopbackServer() async {
    try {
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 9876);
      _server!.listen((req) async {
        if (req.uri.path == '/reset') {
          reset();
          req.response
            ..headers.contentType = ContentType.json
            ..write('{"ok":true}');
        } else {
          req.response
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(summary()));
        }
        await req.response.close();
      });
    } catch (_) {}
  }
}
