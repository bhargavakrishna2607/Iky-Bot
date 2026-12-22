import 'package:flutter/foundation.dart';
import '../services/diagnostic_log_service.dart';

/// Cooperative cancellation signal for aborting an in-flight chat turn,
/// its streaming HTTP socket, and any queued speech synthesis.
class CancellationToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void onCancel(void Function() listener) {
    if (_cancelled) {
      try {
        listener();
      } catch (_) {}
      return;
    }
    _listeners.add(listener);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final copy = List<void Function()>.from(_listeners);
    _listeners.clear();
    for (final fn in copy) {
      try {
        fn();
      } catch (_) {}
    }
  }
}

/// Captures wall-clock timings for each stage of a single chat/voice turn.
class LatencyTrace {
  final String turnId;
  final DateTime startedAt;
  final Stopwatch _sw;
  String? model;
  String? intent;
  String? finishReason;
  int? promptTokens;
  int? candidatesTokens;
  int? thoughtsTokens;
  int? sseChunks;
  bool cancelled = false;
  bool cacheHit = false;
  final List<String> tools = [];

  int? sendTapMs;
  int? requestStartMs;
  int? firstGeminiByteMs;
  int? toolStartMs;
  int? toolEndMs;
  int? firstTokenMs;
  int? firstAudioByteMs;
  int? audioEndMs;
  int? totalMs;
  int? httpStatus;

  LatencyTrace({
    required this.turnId,
    DateTime? startedAt,
  })  : startedAt = startedAt ?? DateTime.now(),
        _sw = Stopwatch()..start() {
    sendTapMs = 0;
  }

  void mark(String stage) {
    final elapsed = _sw.elapsedMilliseconds;
    switch (stage) {
      case 'send_tap':
        sendTapMs ??= elapsed;
        break;
      case 'request_start':
        requestStartMs ??= elapsed;
        break;
      case 'first_gemini_byte':
        firstGeminiByteMs ??= elapsed;
        break;
      case 'tool_start':
        toolStartMs ??= elapsed;
        break;
      case 'tool_end':
        toolEndMs = elapsed;
        break;
      case 'first_token':
        firstTokenMs ??= elapsed;
        break;
      case 'first_audio_byte':
        firstAudioByteMs ??= elapsed;
        break;
      case 'audio_end':
        audioEndMs = elapsed;
        break;
    }
  }

  String toLogSummary() {
    final parts = <String>[
      if (model != null && model!.isNotEmpty) 'model=$model',
      if (intent != null && intent!.isNotEmpty) 'intent=$intent',
      if (finishReason != null && finishReason!.isNotEmpty)
        'finish=$finishReason',
      if (promptTokens != null || candidatesTokens != null || thoughtsTokens != null)
        'tokens=${promptTokens ?? 0}/${candidatesTokens ?? 0}/${thoughtsTokens ?? 0}',
      if (sseChunks != null) 'chunks=$sseChunks',
      if (tools.isNotEmpty) 'tools=${tools.join(",")}',
      if (cacheHit) 'cache=hit',
      if (cancelled) 'cancelled=true',
      if (requestStartMs != null) 'req=${requestStartMs}ms',
      if (firstGeminiByteMs != null) 'byte=${firstGeminiByteMs}ms',
      if (toolStartMs != null && toolEndMs != null)
        'tool=${toolEndMs! - toolStartMs!}ms',
      if (firstTokenMs != null) 'first_token=${firstTokenMs}ms',
      if (firstAudioByteMs != null) 'first_audio=${firstAudioByteMs}ms',
      if (audioEndMs != null) 'audio_end=${audioEndMs}ms',
    ];
    return parts.isEmpty ? 'turn=$turnId' : parts.join(' | ');
  }
}

/// Bounded in-memory ring buffer + diagnostic logger for IKY_LATENCY traces.
class LatencyTracker extends ChangeNotifier {
  static final LatencyTracker instance = LatencyTracker._();
  static const int maxTraces = 30;

  LatencyTracker._();

  final List<LatencyTrace> _traces = [];
  LatencyTrace? _active;

  List<LatencyTrace> get traces => List.unmodifiable(_traces.reversed);
  LatencyTrace? get activeTrace => _active;

  LatencyTrace startTrace(String turnId) {
    final trace = LatencyTrace(turnId: turnId);
    _active = trace;
    _traces.add(trace);
    if (_traces.length > maxTraces) {
      _traces.removeAt(0);
    }
    notifyListeners();
    return trace;
  }

  void markActive(String stage) {
    final t = _active;
    if (t == null) return;
    t.mark(stage);
    notifyListeners();
  }

  int? _http200Count;
  int _count200 = 0;
  int _count429 = 0;
  int _count5xx = 0;
  int _countTimeout = 0;
  int _countOtherError = 0;
  String? _lastModelUsed;
  Map<String, dynamic>? _lastSpeedCheck;

  int get http200Count => _http200Count ?? _count200;
  int get http429Count => _count429;
  int get http5xxCount => _count5xx;
  int get timeoutCount => _countTimeout;
  String? get lastModelUsed => _lastModelUsed;
  Map<String, dynamic>? get lastSpeedCheck => _lastSpeedCheck;

  void recordGeminiStatus({required int? statusCode, bool isTimeout = false, String? model}) {
    if (model != null && model.trim().isNotEmpty) {
      _lastModelUsed = model.trim();
    }
    if (isTimeout) {
      _countTimeout++;
    } else if (statusCode == 200) {
      _count200++;
      _http200Count = _count200;
    } else if (statusCode == 429) {
      _count429++;
    } else if (statusCode != null && statusCode >= 500 && statusCode <= 599) {
      _count5xx++;
    } else if (statusCode != null && statusCode >= 400) {
      _countOtherError++;
    }
    notifyListeners();
  }

  void recordSpeedCheck(Map<String, dynamic> summary) {
    _lastSpeedCheck = Map<String, dynamic>.from(summary);
    notifyListeners();
  }

  Map<String, dynamic> buildDiagnosticsSummary({int maxReplies = 20}) {
    final completed = _traces.reversed.take(maxReplies).toList();
    final firstTokens = completed
        .map((t) => t.firstTokenMs)
        .whereType<int>()
        .toList()
      ..sort();
    final totals = completed
        .map((t) => t.totalMs ?? t.firstTokenMs)
        .whereType<int>()
        .toList()
      ..sort();

    int? pct(List<int> sorted, double p) {
      if (sorted.isEmpty) return null;
      final idx = ((sorted.length - 1) * p).round().clamp(0, sorted.length - 1);
      return sorted[idx];
    }

    return {
      'sample_count': completed.length,
      'first_text_p50_ms': pct(firstTokens, 0.50),
      'first_text_p90_ms': pct(firstTokens, 0.90),
      'total_p50_ms': pct(totals, 0.50),
      'total_p90_ms': pct(totals, 0.90),
      'last_model': _lastModelUsed,
      'http_counts': {
        '200': _count200,
        '429': _count429,
        '5xx': _count5xx,
        'timeouts': _countTimeout,
        'other_4xx': _countOtherError,
      },
      if (_lastSpeedCheck != null) 'speed_check': _lastSpeedCheck,
    };
  }

  @visibleForTesting
  void resetForTest() {
    _traces.clear();
    _active = null;
    _http200Count = null;
    _count200 = 0;
    _count429 = 0;
    _count5xx = 0;
    _countTimeout = 0;
    _countOtherError = 0;
    _lastModelUsed = null;
    _lastSpeedCheck = null;
    notifyListeners();
  }

  void finishTrace(LatencyTrace trace, {bool logSummary = true}) {
    trace.totalMs ??= trace._sw.elapsedMilliseconds;
    if (trace.model != null && trace.model!.trim().isNotEmpty) {
      _lastModelUsed = trace.model!.trim();
    }
    if (_active?.turnId == trace.turnId) {
      _active = null;
    }
    if (logSummary) {
      DiagnosticLogService.instance.log('IKY_LATENCY', trace.toLogSummary());
    }
    notifyListeners();
  }

  @visibleForTesting
  void clearForTest() {
    _traces.clear();
    _active = null;
    notifyListeners();
  }
}
