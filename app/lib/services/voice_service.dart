import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:audioplayers/audioplayers.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;
import '../utils/latency_tracker.dart';
import '../utils/time_formatter.dart';
import 'diagnostic_log_service.dart';
import 'secret_store_service.dart';

enum MicAccessStatus { granted, denied, permanentlyDenied, unavailable }

class VoiceProfile {
  final String id;
  final String name;
  final String description;

  const VoiceProfile({
    required this.id,
    required this.name,
    required this.description,
  });
}

/// ElevenLabs neural voice engine with premade voices (Alice, Lily, Sarah),
/// local MP3 sentence caching, profile-change cache invalidation, and volume check.
class VoiceService extends ChangeNotifier {
  static const String modelId = 'eleven_turbo_v2_5';
  static const String outputFormat = 'mp3_44100_128';
  static const int maxSpeechChars = 420;
  static const int shortSpeechMaxChars = 320;
  static const Duration maxListenSessionDuration = Duration(seconds: 120);
  static const List<double> silenceOptionsSeconds = [1.5, 3.0, 5.0];
  static const Map<String, String> micLocaleLabels = {
    'en_IN': 'English (India)',
    'en_US': 'English (US)',
  };
  static const MethodChannel _systemChannel = MethodChannel('iky/system');

  static const String aliceVoiceId = SecretStoreService.aliceElevenLabsVoiceId;
  static const String lilyVoiceId = 'pFZP5JQG7iQjIQuC4Bku';
  static const String sarahVoiceId = 'EXAVITQu4vr4xnSDxMaL';

  static const List<VoiceProfile> curatedVoices = [
    VoiceProfile(
      id: aliceVoiceId,
      name: 'Alice',
      description: 'British · Calm & Clear',
    ),
    VoiceProfile(
      id: lilyVoiceId,
      name: 'Lily',
      description: 'British · Warm & Polished',
    ),
    VoiceProfile(
      id: sarahVoiceId,
      name: 'Sarah',
      description: 'Soft & Reassuring',
    ),
  ];

  final SecretStoreService _secrets;
  final AudioPlayer? _audioPlayer;
  final stt.SpeechToText? _speech;
  final bool _skipPlatformInit;
  final http.Client? _httpClient;
  http.Client? _pooledHttpClient;
  DateTime? _lastTlsWarmAt;

  bool _isSpeaking = false;
  bool _isListening = false;
  bool _readUpdatesAloud = true;
  bool _shortSummaryMode = true;
  String _lastWords = '';
  String _selectedVoiceId = aliceVoiceId;
  double _micSilenceSeconds = 3.0;
  String _micLocaleId = 'en_IN';
  bool _autoSendVoiceTranscript = false;
  bool _liveAutoListenAfterReply = true;
  double _soundLevel = 0.0;
  MicAccessStatus _micAccessStatus = MicAccessStatus.granted;
  String? _micErrorMessage;

  // Continuous accumulating STT session state
  String _accumulatedTranscript = '';
  String _currentSegmentWords = '';
  bool _userRequestedStop = false;
  bool _restartingRecognizer = false;
  bool _activeAutoStopOnSilence = false;
  bool _finalDeliveredForSession = false;
  int _listenSessionId = 0;
  DateTime? _listenStartedAt;
  Timer? _silenceTimer;
  Timer? _maxDurationTimer;
  void Function(String text)? _activeOnFinalResult;
  void Function(String partial)? _activeOnPartialResult;

  @visibleForTesting
  Future<bool> Function()? micPermissionOverride;
  @visibleForTesting
  Future<bool> Function({
    required void Function(String status) onStatus,
    required void Function(String error) onError,
  })? sttInitOverride;
  @visibleForTesting
  Future<void> Function({
    required void Function(String words, bool isFinal) onResult,
    void Function(double level)? onSoundLevel,
    String? localeId,
  })? sttListenOverride;
  @visibleForTesting
  Future<void> Function()? sttStopOverride;
  int? _lastHttpStatus;
  int? _lastAudioTimeMs;
  String? _unavailableMessage;
  String? lastSynthesizedText;
  bool _volumeHintShownThisMute = false;
  Directory? _cachedSupportDir;
  VoidCallback? onVoiceSelectionChanged;

  // Sentence playback pipeline
  int _sessionCounter = 0;
  final List<String> _sentenceQueue = [];
  final Map<String, Future<File?>> _inFlightFetches = {};
  bool _processingQueue = false;
  Completer<void>? _currentPlayCompleter;
  void Function(String message)? onVoiceUnavailable;
  void Function(String message)? onVolumeHint;

  bool get isSpeaking => _isSpeaking;
  bool get isListening => _isListening;
  bool get readUpdatesAloud => _readUpdatesAloud;
  bool get shortSummaryMode => _shortSummaryMode;
  double get micSilenceSeconds => _micSilenceSeconds;
  String get micLocaleId => _micLocaleId;
  bool get autoSendVoiceTranscript => _autoSendVoiceTranscript;
  bool get liveAutoListenAfterReply => _liveAutoListenAfterReply;
  double get soundLevel => _soundLevel;
  MicAccessStatus get micAccessStatus => _micAccessStatus;
  String? get micErrorMessage => _micErrorMessage;
  String get lastWords => _lastWords;
  String get selectedVoiceId => _selectedVoiceId;
  VoiceProfile get selectedVoiceProfile => curatedVoices.firstWhere(
        (v) => v.id == _selectedVoiceId,
        orElse: () => curatedVoices.first,
      );
  int? get lastHttpStatus => _lastHttpStatus;
  int? get lastAudioTimeMs => _lastAudioTimeMs;
  String? get unavailableMessage => _unavailableMessage;
  bool get hasVoiceKey => _secrets.hasElevenLabs;

  /// Verifies an ElevenLabs API key using a tiny low-bitrate TTS call
  /// (`Hi`, Alice voice, `mp3_22050_32`, 10s timeout) and stores it in Keystore.
  Future<ApiKeyVerifyResult> verifyAndSaveApiKey(String rawKey) async {
    final cleanKey = SecretStoreService.cleanSecretInput(rawKey);
    if (cleanKey.isEmpty) {
      return const ApiKeyVerifyResult(
        ok: false,
        kind: 'empty',
        message: 'Paste your ElevenLabs key first.',
      );
    }

    final client = _httpClient ?? http.Client();
    try {
      final uri = Uri.parse(
        'https://api.elevenlabs.io/v1/text-to-speech/$aliceVoiceId?output_format=mp3_22050_32',
      );
      final resp = await client
          .post(
            uri,
            headers: {
              'xi-api-key': cleanKey,
              'Accept': 'audio/mpeg',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'text': 'Hi',
              'model_id': modelId,
            }),
          )
          .timeout(const Duration(seconds: 10));

      _lastHttpStatus = resp.statusCode;
      if (resp.statusCode == 200) {
        await _secrets.saveElevenLabsApiKey(cleanKey);
        _unavailableMessage = null;
        DiagnosticLogService.instance.log(
          'Voice',
          'ElevenLabs key verified cleanly',
        );
        notifyListeners();
        return const ApiKeyVerifyResult(
          ok: true,
          kind: 'ok',
          statusCode: 200,
          message: 'Voice connected',
        );
      }

      DiagnosticLogService.instance.log(
        'Voice',
        'ElevenLabs key verify failed status=${resp.statusCode}',
      );
      if (resp.statusCode == 401) {
        return const ApiKeyVerifyResult(
          ok: false,
          kind: 'invalid',
          statusCode: 401,
          message:
              'Invalid key. Double-check you copied your ElevenLabs API key.',
        );
      }
      if (resp.statusCode == 402) {
        return const ApiKeyVerifyResult(
          ok: false,
          kind: 'payment',
          statusCode: 402,
          message:
              'This ElevenLabs plan cannot run speech requests right now. Check your plan or credits.',
        );
      }
      if (resp.statusCode == 403) {
        return const ApiKeyVerifyResult(
          ok: false,
          kind: 'permission',
          statusCode: 403,
          message:
              'This key is missing Text to Speech permission. Enable Text to Speech when creating it.',
        );
      }
      if (resp.statusCode == 429) {
        return const ApiKeyVerifyResult(
          ok: false,
          kind: 'quota',
          statusCode: 429,
          message:
              'You reached your ElevenLabs character quota or rate limit for now.',
        );
      }
      return ApiKeyVerifyResult(
        ok: false,
        kind: 'other',
        statusCode: resp.statusCode,
        message: 'Could not verify voice key right now. Please try again.',
      );
    } on TimeoutException {
      return const ApiKeyVerifyResult(
        ok: false,
        kind: 'timeout',
        message:
            'ElevenLabs took too long to respond. Check your connection and try again.',
      );
    } on SocketException {
      return const ApiKeyVerifyResult(
        ok: false,
        kind: 'offline',
        message: 'You appear to be offline. Connect to the internet and try again.',
      );
    } on http.ClientException {
      return const ApiKeyVerifyResult(
        ok: false,
        kind: 'offline',
        message:
            'Could not reach ElevenLabs. Check your internet connection and try again.',
      );
    } catch (e) {
      DiagnosticLogService.instance.log(
        'Voice',
        'ElevenLabs key verify error: ${e.runtimeType}',
      );
      return const ApiKeyVerifyResult(
        ok: false,
        kind: 'other',
        message: 'Could not verify voice key right now. Please try again.',
      );
    } finally {
      if (_httpClient == null) client.close();
    }
  }

  VoiceService(
    this._secrets, {
    bool skipPlatformInit = false,
    http.Client? httpClient,
    Directory? cacheDirectoryOverride,
  })  : _skipPlatformInit = skipPlatformInit,
        _httpClient = httpClient,
        _cachedSupportDir = cacheDirectoryOverride,
        _audioPlayer = skipPlatformInit ? null : AudioPlayer(),
        _speech = skipPlatformInit ? null : stt.SpeechToText() {
    _selectedVoiceId = aliceVoiceId;
    if (!skipPlatformInit) {
      _initAudioPlayer();
      _loadPrefs();
    }
  }

  Future<void> _loadPrefs() async {
    try {
      try {
        _cachedSupportDir = await getApplicationSupportDirectory();
      } catch (_) {}
      final prefs = await SharedPreferences.getInstance();
      _readUpdatesAloud = prefs.getBool('iky_read_updates_aloud') ?? true;
      _shortSummaryMode = prefs.getBool('iky_spoken_short_summary') ?? true;
      final savedSilence = prefs.getDouble('iky_mic_silence_sec');
      if (savedSilence != null && silenceOptionsSeconds.contains(savedSilence)) {
        _micSilenceSeconds = savedSilence;
      }
      final savedLocale = prefs.getString('iky_mic_locale_id');
      if (savedLocale != null && micLocaleLabels.containsKey(savedLocale)) {
        _micLocaleId = savedLocale;
      }
      _autoSendVoiceTranscript =
          prefs.getBool('iky_auto_send_voice') ?? false;
      _liveAutoListenAfterReply =
          prefs.getBool('iky_live_auto_listen') ?? true;
      await prefs.remove('iky_custom_voice_locked');
      await prefs.remove('iky_custom_voice_notice_shown');
      final savedId = prefs.getString('iky_selected_voice_id');
      if (savedId != null && curatedVoices.any((v) => v.id == savedId)) {
        _selectedVoiceId = savedId;
      } else {
        // Migrate any old/unsupported voice selection cleanly to Alice
        _selectedVoiceId = aliceVoiceId;
        await prefs.setString('iky_selected_voice_id', aliceVoiceId);
      }
      notifyListeners();
    } catch (_) {}
  }

  /// Checks Android media volume/ringer and notifies callers when muted or very low.
  Future<bool> checkMediaVolumeMutedOrLow({bool notifyUser = true}) async {
    if (_skipPlatformInit || kIsWeb || !Platform.isAndroid) return false;
    try {
      final res =
          await _systemChannel.invokeMapMethod<String, dynamic>('getAudioState');
      if (res == null) return false;
      final mediaVol = (res['mediaVolume'] as num?)?.toInt() ?? 1;
      final mediaMax = (res['mediaMax'] as num?)?.toInt() ?? 15;
      final ringer = (res['ringerMode'] as num?)?.toInt() ?? 2;
      final pct = mediaMax > 0 ? (mediaVol * 100 / mediaMax) : 100;
      final isMuted = mediaVol == 0 || pct <= 10 || ringer == 0;
      if (!isMuted) {
        _volumeHintShownThisMute = false;
        return false;
      }
      DiagnosticLogService.instance.log(
        'Voice',
        'Phone volume muted or low (media=$mediaVol/$mediaMax, ringer=$ringer).',
      );
      if (notifyUser && !_volumeHintShownThisMute) {
        _volumeHintShownThisMute = true;
        onVolumeHint?.call('Your phone volume is muted');
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  void _initAudioPlayer() {
    _audioPlayer?.setAudioContext(AudioContext(
      android: const AudioContextAndroid(
        isSpeakerphoneOn: true,
        stayAwake: true,
        contentType: AndroidContentType.speech,
        usageType: AndroidUsageType.assistant,
        audioFocus: AndroidAudioFocus.gainTransientMayDuck,
      ),
    ));

    _audioPlayer?.onPlayerComplete.listen((_) {
      _currentPlayCompleter?.complete();
      _currentPlayCompleter = null;
    });
    _audioPlayer?.onPlayerStateChanged.listen((state) {
      if (state == PlayerState.stopped) {
        _currentPlayCompleter?.complete();
        _currentPlayCompleter = null;
      }
    });
  }

  static bool isLongForSpeech(String raw) {
    final fullClean = prepareForSpeech(raw, maxChars: 12000);
    if (fullClean.isEmpty) return false;
    return fullClean.length > shortSpeechMaxChars;
  }

  /// Condenses a long markdown response into a natural ~20-25s spoken summary.
  static String buildSpokenSummary(
    String raw, {
    int maxChars = shortSpeechMaxChars,
  }) {
    final fullClean = prepareForSpeech(raw, maxChars: 2400);
    if (fullClean.isEmpty || fullClean.length <= maxChars) return fullClean;
    final sentences = splitSentences(fullClean);
    final buf = StringBuffer();
    for (final s in sentences) {
      if (buf.isNotEmpty && buf.length + s.length + 1 > maxChars) break;
      if (buf.isNotEmpty) buf.write(' ');
      buf.write(s);
    }
    final built = buf.toString().trim();
    if (built.isNotEmpty && built.length <= maxChars) return built;
    final cut = fullClean.substring(0, maxChars - 3).trim();
    final lastSpace = cut.lastIndexOf(' ');
    if (lastSpace > maxChars ~/ 2) {
      return '${cut.substring(0, lastSpace).trim()}...';
    }
    return '$cut...';
  }

  http.Client _client() {
    if (_httpClient != null) return _httpClient!;
    return _pooledHttpClient ??= http.Client();
  }

  /// Warms TLS connection to ElevenLabs in the background when voice is enabled.
  Future<void> prewarmTls() async {
    if (_skipPlatformInit || !_readUpdatesAloud) return;
    final now = DateTime.now();
    if (_lastTlsWarmAt != null &&
        now.difference(_lastTlsWarmAt!) < const Duration(minutes: 4)) {
      return;
    }
    final key = await _secrets.readSecret(SecretKeyType.elevenLabsApiKey);
    if (!_secrets.hasProxy && key.isEmpty) return;
    _lastTlsWarmAt = now;
    try {
      final uri = _secrets.hasProxy
          ? Uri.parse(_secrets.proxyUrl)
          : Uri.parse('https://api.elevenlabs.io/v1/models');
      await _client().head(uri).timeout(const Duration(seconds: 4));
    } catch (_) {}
  }

  static String prepareForSpeech(String raw, {int maxChars = maxSpeechChars}) {
    var text = raw.trim();
    if (text.isEmpty) return '';

    // Strip fenced code blocks first so embedded syntax never gets spoken.
    text = text.replaceAll(RegExp(r'```[\s\S]*?```'), ' Code is on screen. ');
    text = text.replaceAllMapped(
      RegExp(r'\[([^\]]+)\]\([^)]+\)'),
      (m) => m.group(1) ?? '',
    );
    text = text.replaceAll(RegExp(r'https?://\S+'), '');

    text = text
        .replaceAll(RegExp(r'^#{1,6}\s*', multiLine: true), '')
        .replaceAll('**', '')
        .replaceAll('__', '')
        .replaceAll('`', '')
        .replaceAll(RegExp(r'^[\-\*•]\s+', multiLine: true), '')
        .replaceAll(RegExp(r'\s*>\s*'), ', then ')
        .replaceAll(RegExp(r'\s*&\s*'), ' and ')
        .replaceAll('|', ' ')
        .replaceAll('---', ' ');

    // Remove inline emphasis markers (*word* / _word_) without touching snake_case identifiers.
    text = text.replaceAllMapped(
      RegExp(r'(^|[\s(])[_*]([^_\n*]+)[_*](?=[\s.,!?:;)]|$)'),
      (m) => '${m.group(1)}${m.group(2)}',
    );

    text = text.replaceAll(
      RegExp(
        r'[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}\u{FE00}-\u{FE0F}\u{200D}]',
        unicode: true,
      ),
      '',
    );

    text = text.replaceAllMapped(
      RegExp(r'\b([01]?\d|2[0-3]):([0-5]\d)\b(?:\s*(?:am|pm|a\.m\.|p\.m\.))?',
          caseSensitive: false),
      (m) {
        final full = (m.group(0) ?? '').toLowerCase();
        final hh = int.parse(m.group(1)!);
        final mm = int.parse(m.group(2)!);
        final hasAm = full.contains('am') || full.contains('a.m');
        final hasPm = full.contains('pm') || full.contains('p.m');
        return TimeFormatter.spokenTimeWords(
          hh,
          mm,
          explicitAm: hasAm ? true : null,
          explicitPm: hasPm ? true : null,
        );
      },
    );

    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.length <= maxChars) return text;

    final sentences = splitSentences(text);
    final buf = StringBuffer();
    for (final s in sentences) {
      if (buf.isNotEmpty && buf.length + s.length + 1 > maxChars) break;
      if (buf.isNotEmpty) buf.write(' ');
      buf.write(s);
    }
    final built = buf.toString().trim();
    if (built.isNotEmpty && built.length <= maxChars) return built;
    return '${text.substring(0, maxChars - 3).trim()}...';
  }

  static List<String> splitSentences(String cleanedText) {
    final raw = cleanedText.trim();
    if (raw.isEmpty) return const [];
    // Protect common abbreviations and decimal numbers so speech doesn't break awkwardly.
    const sentinel = '\u0007';
    final protected = raw
        .replaceAllMapped(
          RegExp(r'\b(Dr|Mr|Mrs|Ms|Prof|Sr|Jr|vs|etc|e\.g|i\.e)\.',
              caseSensitive: false),
          (m) => m.group(0)!.replaceAll('.', sentinel),
        )
        // Protect the internal dot of a.m./p.m. always; protect trailing dot mid-sentence only.
        .replaceAllMapped(
          RegExp(r'\b(a|p)\.m\.(?=\s+[A-Z])', caseSensitive: false),
          (m) => '${m.group(1)}${sentinel}m.',
        )
        .replaceAllMapped(
          RegExp(r'\b(a|p)\.m\.(?!\s+[A-Z])', caseSensitive: false),
          (m) => '${m.group(1)}${sentinel}m$sentinel',
        )
        .replaceAllMapped(
          RegExp(r'(\d)\.(\d)'),
          (m) => '${m.group(1)}$sentinel${m.group(2)}',
        );
    final matches =
        RegExp(r'[^.!?]+(?:[.!?]+|$)').allMatches(protected);
    return matches
        .map((m) => (m.group(0) ?? '').replaceAll(sentinel, '.').trim())
        .where((s) => s.isNotEmpty)
        .toList();
  }

  static Future<File> cacheFileFor(String voiceId, String sentenceText) async {
    final dir = await getApplicationSupportDirectory();
    final cacheDir = Directory(p.join(dir.path, 'tts_cache'));
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
    }
    final hash =
        sha256.convert(utf8.encode('$voiceId::$sentenceText')).toString();
    return File(p.join(cacheDir.path, '$hash.mp3'));
  }

  Future<File> _resolveCacheFile(String voiceId, String sentenceText) async {
    final dir = _cachedSupportDir ?? await getApplicationSupportDirectory();
    _cachedSupportDir ??= dir;
    final cacheDir = Directory(p.join(dir.path, 'tts_cache'));
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
    }
    final hash =
        sha256.convert(utf8.encode('$voiceId::$sentenceText')).toString();
    return File(p.join(cacheDir.path, '$hash.mp3'));
  }

  /// Synchronous best-effort check for whether a reminder clip exists locally.
  bool isClipCachedSync(String text) {
    if (kIsWeb || _cachedSupportDir == null) return false;
    final cleaned = prepareForSpeech(text, maxChars: 240);
    if (cleaned.isEmpty) return false;
    final hash = sha256
        .convert(utf8.encode('$_selectedVoiceId::$cleaned'))
        .toString();
    final f = File(p.join(_cachedSupportDir!.path, 'tts_cache', '$hash.mp3'));
    try {
      return f.existsSync() && f.lengthSync() > 120;
    } catch (_) {
      return false;
    }
  }

  Future<bool> isClipCached(String text, {String? voiceId}) async {
    if (kIsWeb || (_skipPlatformInit && _cachedSupportDir == null)) {
      return false;
    }
    final cleaned = prepareForSpeech(text, maxChars: 240);
    if (cleaned.isEmpty) return false;
    try {
      final f = await _resolveCacheFile(voiceId ?? _selectedVoiceId, cleaned);
      return await f.exists() && await f.length() > 120;
    } catch (_) {
      return false;
    }
  }

  /// Clears ALL cached TTS audio files (e.g. when user changes name or pronunciation).
  Future<void> invalidateAllCache() async {
    _inFlightFetches.clear();
    if (kIsWeb || _skipPlatformInit) return;
    try {
      final dir = await getApplicationSupportDirectory();
      final cacheDir = Directory(p.join(dir.path, 'tts_cache'));
      if (await cacheDir.exists()) {
        await for (final ent in cacheDir.list()) {
          if (ent is File && ent.path.endsWith('.mp3')) {
            await ent.delete();
          }
        }
      }
      DiagnosticLogService.instance.log(
        'Voice',
        'Invalidated cached audio after profile update.',
      );
    } catch (_) {}
  }

  Future<void> deleteCachedAudioFor(String text) async {
    if (kIsWeb || _skipPlatformInit) return;
    final cleaned = prepareForSpeech(text, maxChars: 240);
    if (cleaned.isEmpty) return;
    for (final v in curatedVoices) {
      try {
        final f = await cacheFileFor(v.id, cleaned);
        if (await f.exists()) {
          await f.delete();
        }
      } catch (_) {}
    }
  }

  Future<String?> precacheAudio(String text) async {
    final cleaned = prepareForSpeech(text, maxChars: 240);
    if (cleaned.isEmpty) return null;
    final key = await _secrets.readSecret(SecretKeyType.elevenLabsApiKey);
    if (!_secrets.hasProxy && key.isEmpty) return null;
    final res = await _synthesize(cleaned, _selectedVoiceId);
    if (res.file != null) {
      notifyListeners();
    }
    return res.file?.path;
  }

  /// Synthesizes missing reminder speech at fire time with a strict per-attempt
  /// [timeout] (default 6s) and [maxAttempts] (default 2 = initial + 1 retry).
  Future<({String? audioPath, int statusCode, String reason})>
      precacheAudioWithRetry(
    String text, {
    String? voiceId,
    Duration timeout = const Duration(seconds: 6),
    int maxAttempts = 2,
  }) async {
    final cleaned = prepareForSpeech(text, maxChars: 240);
    if (cleaned.isEmpty) {
      return (audioPath: null, statusCode: 0, reason: 'Empty speech text');
    }
    final key = await _secrets.readSecret(SecretKeyType.elevenLabsApiKey);
    if (!_secrets.hasProxy && key.isEmpty) {
      return (audioPath: null, statusCode: 0, reason: 'No ElevenLabs voice key added');
    }
    final targetVoice =
        (voiceId != null && curatedVoices.any((v) => v.id == voiceId))
            ? voiceId
            : _selectedVoiceId;

    int lastStatus = 0;
    for (int attempt = 0; attempt < maxAttempts; attempt++) {
      final res = await _fetchSentenceAudioRaw(
        cleaned,
        targetVoice,
        timeout: timeout,
      );
      lastStatus = res.statusCode;
      if (res.file != null && res.statusCode == 200) {
        notifyListeners();
        return (audioPath: res.file!.path, statusCode: 200, reason: 'ok');
      }
      if (res.statusCode == 401 || res.statusCode == 402 || res.statusCode == 403) {
        break;
      }
    }
    final reason = lastStatus == 401
        ? 'Invalid ElevenLabs voice key'
        : lastStatus == 429
            ? 'ElevenLabs quota reached'
            : lastStatus == -1
                ? 'Offline or timed out'
                : 'ElevenLabs unavailable (HTTP $lastStatus)';
    return (audioPath: null, statusCode: lastStatus, reason: reason);
  }

  Future<({File? file, int statusCode})> _synthesize(
    String sentence,
    String preferredVoiceId, {
    Duration timeout = const Duration(seconds: 14),
  }) async {
    lastSynthesizedText = sentence;
    DiagnosticLogService.instance.log(
      'Voice',
      'Synthesizing speech text="$sentence"',
    );
    final res = await _fetchSentenceAudioRaw(
      sentence,
      preferredVoiceId,
      timeout: timeout,
    );
    if (res.file != null || res.statusCode == 200) {
      return res;
    }
    if (preferredVoiceId != aliceVoiceId) {
      final fallback = await _fetchSentenceAudioRaw(
        sentence,
        aliceVoiceId,
        timeout: timeout,
      );
      return fallback;
    }
    return res;
  }

  Future<({File? file, int statusCode})> _fetchSentenceAudioRaw(
    String sentence,
    String voiceId, {
    Duration timeout = const Duration(seconds: 14),
  }) async {
    final key = await _secrets.readSecret(SecretKeyType.elevenLabsApiKey);
    final useProxy = _secrets.hasProxy;
    if (!useProxy && key.isEmpty) {
      _lastHttpStatus = 0;
      return (file: null, statusCode: 0);
    }

    final canDiskCache =
        !kIsWeb && (!_skipPlatformInit || _cachedSupportDir != null);
    if (canDiskCache) {
      try {
        final cached = await _resolveCacheFile(voiceId, sentence);
        if (await cached.exists() && await cached.length() > 100) {
          _lastHttpStatus = 200;
          return (file: cached, statusCode: 200);
        }
      } catch (_) {}
    }

    final cacheKey = '$voiceId::$sentence';
    if (_inFlightFetches.containsKey(cacheKey)) {
      final f = await _inFlightFetches[cacheKey];
      return (file: f, statusCode: _lastHttpStatus ?? (f != null ? 200 : 0));
    }

    final completer = Completer<File?>();
    _inFlightFetches[cacheKey] = completer.future;

    int statusCode = 0;
    final client = _client();
    try {
      final uri = useProxy
          ? Uri.parse('${_secrets.proxyUrl}/tts')
          : Uri.parse(
              'https://api.elevenlabs.io/v1/text-to-speech/$voiceId?output_format=$outputFormat',
            );
      final headers = useProxy
          ? <String, String>{
              'Authorization': 'Bearer ${_secrets.proxyToken}',
              'Accept': 'audio/mpeg',
              'Content-Type': 'application/json',
            }
          : <String, String>{
              'xi-api-key': key,
              'Accept': 'audio/mpeg',
              'Content-Type': 'application/json',
            };
      final body = useProxy
          ? jsonEncode({
              'voiceId': voiceId,
              'text': sentence,
              'model_id': modelId,
              'output_format': outputFormat,
              'voice_settings': {
                'stability': 0.45,
                'similarity_boost': 0.80,
                'style': 0.12,
                'use_speaker_boost': true,
              },
            })
          : jsonEncode({
              'text': sentence,
              'model_id': modelId,
              'voice_settings': {
                'stability': 0.45,
                'similarity_boost': 0.80,
                'style': 0.12,
                'use_speaker_boost': true,
              },
            });
      final resp = await client
          .post(uri, headers: headers, body: body)
          .timeout(timeout);

      statusCode = resp.statusCode;
      _lastHttpStatus = statusCode;
      if (statusCode == 200 && resp.bodyBytes.isNotEmpty) {
        _unavailableMessage = null;
        File? outFile;
        if (canDiskCache) {
          outFile = await _resolveCacheFile(voiceId, sentence);
          await outFile.writeAsBytes(resp.bodyBytes, flush: true);
        }
        completer.complete(outFile);
        return (file: outFile, statusCode: 200);
      }
      DiagnosticLogService.instance.log(
        'Voice',
        'Voice service returned HTTP $statusCode.',
      );
      completer.complete(null);
      return (file: null, statusCode: statusCode);
    } catch (e) {
      _lastHttpStatus = -1;
      DiagnosticLogService.instance.log(
        'Voice',
        'Voice synthesis error: ${e.runtimeType}',
      );
      completer.complete(null);
      return (file: null, statusCode: -1);
    } finally {
      _inFlightFetches.remove(cacheKey);
    }
  }

  /// Pre-caches & speaks text sentence-by-sentence via ElevenLabs.
  /// When no voice key is configured, returns quietly for text-only operation.
  Future<void> speak(
    String text, {
    bool isPreview = false,
    bool forceFull = false,
    LatencyTrace? trace,
  }) async {
    if (!_readUpdatesAloud && !isPreview) return;
    final key = await _secrets.readSecret(SecretKeyType.elevenLabsApiKey);
    if (!_secrets.hasProxy && key.isEmpty) {
      if (isPreview) {
        _unavailableMessage = 'Add a voice key to hear Iky';
        onVoiceUnavailable?.call('Add a voice key to hear Iky');
        notifyListeners();
      }
      return;
    }
    final useShort = !isPreview && !forceFull && _shortSummaryMode;
    final cleaned = useShort
        ? buildSpokenSummary(text)
        : prepareForSpeech(text, maxChars: forceFull ? 2400 : maxSpeechChars);
    if (cleaned.isEmpty) return;

    unawaited(checkMediaVolumeMutedOrLow(notifyUser: true));

    final sentences = splitSentences(cleaned);
    if (sentences.isEmpty) return;

    await enqueueSentences(
      sentences,
      resetQueue: true,
      maxTotalChars: forceFull ? 2400 : (useShort ? shortSpeechMaxChars : maxSpeechChars),
      trace: trace,
    );
  }

  Future<void> enqueueSentences(
    List<String> newSentences, {
    bool resetQueue = false,
    int maxTotalChars = maxSpeechChars,
    LatencyTrace? trace,
  }) async {
    if (resetQueue) {
      _sessionCounter++;
      _sentenceQueue.clear();
      unawaited(checkMediaVolumeMutedOrLow(notifyUser: true));
    }
    final cleanedList = newSentences
        .map((s) => prepareForSpeech(s, maxChars: maxTotalChars))
        .where((s) => s.isNotEmpty)
        .toList();
    if (cleanedList.isEmpty) return;

    _sentenceQueue.addAll(cleanedList);
    if (!_processingQueue) {
      unawaited(_drainSentenceQueue(_sessionCounter, trace: trace));
    }
  }

  Future<void> _drainSentenceQueue(
    int sessionId, {
    LatencyTrace? trace,
  }) async {
    _processingQueue = true;
    final sw = Stopwatch()..start();
    bool firstAudioMeasured = false;
    bool notifiedFailure = false;

    _isSpeaking = true;
    notifyListeners();

    try {
      while (_sentenceQueue.isNotEmpty && sessionId == _sessionCounter) {
        final current = _sentenceQueue.removeAt(0);
        final res = await _synthesize(current, _selectedVoiceId);
        if (sessionId != _sessionCounter) break;

        final file = res.file;
        if (_sentenceQueue.isNotEmpty && res.statusCode == 200) {
          unawaited(_fetchSentenceAudioRaw(_sentenceQueue.first, _selectedVoiceId));
        }

        if (res.statusCode != 200) {
          if (!notifiedFailure) {
            notifiedFailure = true;
            _unavailableMessage = 'Voice unavailable right now';
            onVoiceUnavailable?.call('Voice unavailable right now');
          }
          continue;
        }

        if (!firstAudioMeasured) {
          firstAudioMeasured = true;
          _lastAudioTimeMs = sw.elapsedMilliseconds;
          trace?.mark('first_audio_byte');
        }

        if (!_skipPlatformInit && _audioPlayer != null && file != null) {
          _currentPlayCompleter = Completer<void>();
          await _audioPlayer!.play(DeviceFileSource(file.path));
          await _currentPlayCompleter?.future.timeout(
            const Duration(seconds: 30),
            onTimeout: () {},
          );
        }
      }
      if (firstAudioMeasured && sessionId == _sessionCounter) {
        trace?.mark('audio_end');
      }
    } catch (_) {
      if (!notifiedFailure) {
        _unavailableMessage = 'Voice unavailable right now';
        onVoiceUnavailable?.call('Voice unavailable right now');
      }
    } finally {
      _processingQueue = false;
      if (sessionId == _sessionCounter) {
        _isSpeaking = false;
        notifyListeners();
      }
    }
  }

  Future<void> stopSpeaking() async {
    _sessionCounter++;
    _sentenceQueue.clear();
    if (_currentPlayCompleter != null && !_currentPlayCompleter!.isCompleted) {
      _currentPlayCompleter!.complete();
    }
    _currentPlayCompleter = null;
    try {
      await _audioPlayer?.stop();
    } catch (_) {}
    _isSpeaking = false;
    notifyListeners();
  }

  Future<void> toggleReadUpdatesAloud(bool value) async {
    _readUpdatesAloud = value;
    notifyListeners();
    if (!value) await stopSpeaking();
    if (_skipPlatformInit) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('iky_read_updates_aloud', value);
    } catch (_) {}
  }

  Future<void> setShortSummaryMode(bool value) async {
    _shortSummaryMode = value;
    notifyListeners();
    if (_skipPlatformInit) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('iky_spoken_short_summary', value);
    } catch (_) {}
  }

  Future<void> setMicSilenceSeconds(double seconds) async {
    if (!silenceOptionsSeconds.contains(seconds)) return;
    _micSilenceSeconds = seconds;
    notifyListeners();
    if (_skipPlatformInit) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble('iky_mic_silence_sec', seconds);
    } catch (_) {}
  }

  Future<void> setMicLocaleId(String localeId) async {
    if (!micLocaleLabels.containsKey(localeId)) return;
    _micLocaleId = localeId;
    notifyListeners();
    if (_skipPlatformInit) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('iky_mic_locale_id', localeId);
    } catch (_) {}
  }

  Future<void> setAutoSendVoiceTranscript(bool value) async {
    _autoSendVoiceTranscript = value;
    notifyListeners();
    if (_skipPlatformInit) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('iky_auto_send_voice', value);
    } catch (_) {}
  }

  Future<void> setLiveAutoListenAfterReply(bool value) async {
    _liveAutoListenAfterReply = value;
    notifyListeners();
    if (_skipPlatformInit) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('iky_live_auto_listen', value);
    } catch (_) {}
  }

  Future<void> selectVoice(String voiceId) async {
    if (!curatedVoices.any((v) => v.id == voiceId)) return;
    _selectedVoiceId = voiceId;
    _unavailableMessage = null;
    notifyListeners();
    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('iky_selected_voice_id', voiceId);
      } catch (_) {}
    }
    onVoiceSelectionChanged?.call();
  }

  void refreshVoiceKeyState() {
    _unavailableMessage = null;
    notifyListeners();
  }

  static String mergeTranscriptSegments(
    String accumulated,
    String currentSegment,
  ) {
    final base = accumulated.trim();
    final seg = currentSegment.trim();
    if (base.isEmpty) return seg;
    if (seg.isEmpty) return base;
    if (base == seg || base.endsWith(seg)) return base;
    return '$base $seg';
  }

  Future<MicAccessStatus> checkAndRequestMicPermission() async {
    if (micPermissionOverride != null) {
      final granted = await micPermissionOverride!();
      _micAccessStatus =
          granted ? MicAccessStatus.granted : MicAccessStatus.denied;
      notifyListeners();
      return _micAccessStatus;
    }
    if (_skipPlatformInit || kIsWeb) {
      _micAccessStatus = MicAccessStatus.granted;
      return _micAccessStatus;
    }
    try {
      var status = await Permission.microphone.status;
      if (!status.isGranted && !status.isPermanentlyDenied) {
        status = await Permission.microphone.request();
      }
      if (status.isGranted) {
        _micAccessStatus = MicAccessStatus.granted;
      } else if (status.isPermanentlyDenied || status.isRestricted) {
        _micAccessStatus = MicAccessStatus.permanentlyDenied;
      } else {
        _micAccessStatus = MicAccessStatus.denied;
      }
      notifyListeners();
      return _micAccessStatus;
    } catch (_) {
      _micAccessStatus = MicAccessStatus.unavailable;
      notifyListeners();
      return _micAccessStatus;
    }
  }

  Future<MicAccessStatus> startListening({
    required Function(String text) onFinalResult,
    Function(String partial)? onPartialResult,
    bool autoStopOnSilence = false,
    String initialText = '',
  }) async {
    await stopSpeaking();
    _micErrorMessage = null;

    final perm = await checkAndRequestMicPermission();
    if (perm != MicAccessStatus.granted) {
      _micErrorMessage = perm == MicAccessStatus.permanentlyDenied
          ? 'Microphone permission is turned off in Android Settings.'
          : 'Microphone access is required to listen.';
      notifyListeners();
      return perm;
    }

    if (_speech == null && sttInitOverride == null) {
      _micAccessStatus = MicAccessStatus.unavailable;
      _micErrorMessage = 'Speech recognition is unavailable on this device.';
      notifyListeners();
      return MicAccessStatus.unavailable;
    }

    final sessionId = ++_listenSessionId;
    _silenceTimer?.cancel();
    _maxDurationTimer?.cancel();
    _userRequestedStop = false;
    _restartingRecognizer = false;
    _finalDeliveredForSession = false;
    _activeAutoStopOnSilence = autoStopOnSilence;
    _activeOnFinalResult = onFinalResult;
    _activeOnPartialResult = onPartialResult;
    _accumulatedTranscript = initialText.trim();
    _currentSegmentWords = '';
    _lastWords = _accumulatedTranscript;
    _soundLevel = 0.0;
    _listenStartedAt = DateTime.now();

    void handleStatus(String status) {
      if (sessionId != _listenSessionId || _userRequestedStop) return;
      if (status == 'done' || status == 'notListening') {
        _commitCurrentSegment();
        final elapsed = _listenStartedAt != null
            ? DateTime.now().difference(_listenStartedAt!)
            : Duration.zero;
        if (!_userRequestedStop &&
            elapsed < maxListenSessionDuration &&
            !_restartingRecognizer) {
          _restartingRecognizer = true;
          unawaited(
            Future<void>.delayed(const Duration(milliseconds: 90)).then((_) {
              _restartingRecognizer = false;
              if (sessionId == _listenSessionId && !_userRequestedStop) {
                return _startListenChunk(sessionId);
              }
            }),
          );
        }
      }
    }

    void handleError(String errorMsg) {
      if (sessionId != _listenSessionId || _userRequestedStop) return;
      final low = errorMsg.toLowerCase();
      final isTransient = low.contains('timeout') ||
          low.contains('no_match') ||
          low.contains('speech_timeout');
      _commitCurrentSegment();
      if (isTransient) {
        final elapsed = _listenStartedAt != null
            ? DateTime.now().difference(_listenStartedAt!)
            : Duration.zero;
        if (elapsed < maxListenSessionDuration && !_restartingRecognizer) {
          _restartingRecognizer = true;
          unawaited(
            Future<void>.delayed(const Duration(milliseconds: 120)).then((_) {
              _restartingRecognizer = false;
              if (sessionId == _listenSessionId && !_userRequestedStop) {
                return _startListenChunk(sessionId);
              }
            }),
          );
        }
        return;
      }
      _micErrorMessage = 'Microphone stopped unexpectedly.';
      unawaited(finishListening(emitFinal: _accumulatedTranscript.isNotEmpty));
    }

    bool available = false;
    if (sttInitOverride != null) {
      available = await sttInitOverride!(
        onStatus: handleStatus,
        onError: handleError,
      );
    } else {
      available = await _speech!.initialize(
        onStatus: handleStatus,
        onError: (err) => handleError(err.errorMsg),
      );
    }

    if (!available) {
      _micAccessStatus = MicAccessStatus.unavailable;
      _micErrorMessage = 'Speech recognition could not start right now.';
      _isListening = false;
      notifyListeners();
      return MicAccessStatus.unavailable;
    }

    _isListening = true;
    notifyListeners();

    _maxDurationTimer = Timer(maxListenSessionDuration, () {
      if (sessionId == _listenSessionId && !_userRequestedStop) {
        unawaited(finishListening(emitFinal: true));
      }
    });

    await _startListenChunk(sessionId);
    return MicAccessStatus.granted;
  }

  void _commitCurrentSegment() {
    if (_currentSegmentWords.trim().isEmpty) return;
    _accumulatedTranscript =
        mergeTranscriptSegments(_accumulatedTranscript, _currentSegmentWords);
    _currentSegmentWords = '';
    _lastWords = _accumulatedTranscript;
  }

  void _resetSilenceTimer(int sessionId) {
    _silenceTimer?.cancel();
    if (!_activeAutoStopOnSilence) return;
    final waitMs = (_micSilenceSeconds * 1000).round();
    _silenceTimer = Timer(Duration(milliseconds: waitMs), () {
      if (sessionId == _listenSessionId && !_userRequestedStop) {
        unawaited(finishListening(emitFinal: true));
      }
    });
  }

  Future<void> _startListenChunk(int sessionId) async {
    if (sessionId != _listenSessionId || _userRequestedStop) return;

    void onChunkResult(String words, bool isFinal) {
      if (sessionId != _listenSessionId || _userRequestedStop) return;
      _currentSegmentWords = words.trim();
      final combined =
          mergeTranscriptSegments(_accumulatedTranscript, _currentSegmentWords);
      _lastWords = combined;
      _activeOnPartialResult?.call(combined);
      if (words.trim().isNotEmpty) {
        _resetSilenceTimer(sessionId);
      }
      if (isFinal) {
        _commitCurrentSegment();
      }
      notifyListeners();
    }

    void onSoundLevel(double level) {
      if (sessionId != _listenSessionId || _userRequestedStop) return;
      _soundLevel = level;
      notifyListeners();
    }

    if (sttListenOverride != null) {
      await sttListenOverride!(
        onResult: onChunkResult,
        onSoundLevel: onSoundLevel,
        localeId: _micLocaleId,
      );
      return;
    }

    await _speech?.listen(
      onResult: (result) =>
          onChunkResult(result.recognizedWords, result.finalResult),
      onSoundLevelChange: onSoundLevel,
      listenOptions: stt.SpeechListenOptions(
        listenMode: stt.ListenMode.dictation,
        partialResults: true,
        cancelOnError: false,
        autoPunctuation: true,
        listenFor: maxListenSessionDuration,
        pauseFor: const Duration(seconds: 10),
        localeId: _micLocaleId,
      ),
    );
  }

  Future<void> finishListening({bool emitFinal = true}) async {
    _userRequestedStop = true;
    _silenceTimer?.cancel();
    _maxDurationTimer?.cancel();
    _commitCurrentSegment();
    final finalText = _accumulatedTranscript.trim();
    _isListening = false;
    _soundLevel = 0.0;
    try {
      if (sttStopOverride != null) {
        await sttStopOverride!();
      } else {
        await _speech?.stop();
      }
    } catch (_) {}
    notifyListeners();
    if (emitFinal &&
        finalText.isNotEmpty &&
        !_finalDeliveredForSession &&
        _activeOnFinalResult != null) {
      _finalDeliveredForSession = true;
      _activeOnFinalResult!(finalText);
    }
  }

  Future<void> stopListening() => finishListening(emitFinal: true);

  Future<void> cancelListening() async {
    _accumulatedTranscript = '';
    _currentSegmentWords = '';
    _lastWords = '';
    await finishListening(emitFinal: false);
  }

  /// Background-isolate safe playback for cached reminder MP3s.
  static Future<void> playCachedFileInBackground(String filePath) async {
    if (filePath.isEmpty || kIsWeb) return;
    final file = File(filePath);
    if (!await file.exists()) return;
    final player = AudioPlayer();
    try {
      await player.setAudioContext(AudioContext(
        android: const AudioContextAndroid(
          isSpeakerphoneOn: true,
          stayAwake: true,
          contentType: AndroidContentType.speech,
          usageType: AndroidUsageType.alarm,
          audioFocus: AndroidAudioFocus.gainTransient,
        ),
      ));
      final done = Completer<void>();
      final sub = player.onPlayerComplete.listen((_) {
        if (!done.isCompleted) done.complete();
      });
      await player.play(DeviceFileSource(filePath));
      await done.future.timeout(const Duration(seconds: 25), onTimeout: () {});
      await sub.cancel();
    } catch (_) {
    } finally {
      try {
        await player.dispose();
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    _silenceTimer?.cancel();
    _maxDurationTimer?.cancel();
    _audioPlayer?.dispose();
    super.dispose();
  }
}
