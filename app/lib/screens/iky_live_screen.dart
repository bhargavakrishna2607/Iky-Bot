import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import '../providers/chat_provider.dart';
import '../services/voice_service.dart';
import '../services/wake_word_service.dart';
import '../theme/app_colors.dart';
import '../widgets/pressable.dart';

enum IkyLiveState {
  idle,
  listening,
  processing,
  speaking,
  interrupted,
  error,
}

class IkyLiveScreen extends StatefulWidget {
  final bool autoStartListening;

  /// Converts Markdown chat replies into crisp plain text for the live
  /// hands-free transcript overlay without raw `_`, `*`, or backticks.
  @visibleForTesting
  static String plainTextForDisplay(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return s;
    s = s.replaceAll(RegExp(r'```[\s\S]*?```'), ' ');
    s = s.replaceAllMapped(
      RegExp(r'\[([^\]]+)\]\(([^)]+)\)'),
      (m) => m.group(1) ?? '',
    );
    s = s.replaceAll(RegExp(r'^#{1,6}\s+', multiLine: true), '');
    s = s.replaceAllMapped(
      RegExp(r'`([^`]*)`'),
      (m) => m.group(1) ?? '',
    );
    s = s.replaceAll('**', '').replaceAll('__', '');
    s = s.replaceAllMapped(
      RegExp(r'(^|[\s(])[_*]([^_\n*]+)[_*](?=[\s.,!?:;)]|$)'),
      (m) => '${m.group(1)}${m.group(2)}',
    );
    s = s.replaceAll(RegExp(r'^\s*[-*+]\s+', multiLine: true), '• ');
    s = s.replaceAll(RegExp(r'\s*\n+\s*'), '\n').trim();
    return s;
  }

  const IkyLiveScreen({
    super.key,
    this.autoStartListening = true,
  });

  @override
  State<IkyLiveScreen> createState() => _IkyLiveScreenState();
}

class _IkyLiveScreenState extends State<IkyLiveScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;
  IkyLiveState _state = IkyLiveState.idle;
  String _liveTranscript = '';
  String _lastReply = '';
  String? _errorMessage;
  bool _permanentlyDenied = false;
  bool _isMuted = false;
  bool _disposed = false;
  VoiceService? _voiceService;
  bool _wasSpeaking = false;
  int _turnCounter = 0;
  WakeWordService? _wakeWordService;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..repeat();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _wakeWordService = context.read<WakeWordService?>();
      unawaited(_wakeWordService?.pauseForActiveSpeech() ?? Future<void>.value());
      _voiceService = context.read<VoiceService>();
      _voiceService?.addListener(_onVoiceChanged);
      final chat = context.read<ChatProvider>();
      final lastBot = chat.messages.where((m) => !m.isUser).lastOrNull;
      if (lastBot != null && lastBot.id != 'welcome_1') {
        _lastReply = IkyLiveScreen.plainTextForDisplay(lastBot.text);
      }
      if (widget.autoStartListening) {
        unawaited(_startListeningTurn());
      }
    });
  }

  void _onVoiceChanged() {
    if (!mounted || _disposed || _voiceService == null) return;
    final speakingNow = _voiceService!.isSpeaking;
    if (speakingNow && _state != IkyLiveState.speaking && !_isMuted) {
      setState(() => _state = IkyLiveState.speaking);
    } else if (_wasSpeaking &&
        !speakingNow &&
        _state == IkyLiveState.speaking) {
      if (_voiceService!.liveAutoListenAfterReply && !_isMuted) {
        unawaited(_startListeningTurn());
      } else {
        setState(() => _state = IkyLiveState.idle);
      }
    } else if (mounted) {
      setState(() {});
    }
    _wasSpeaking = speakingNow;
  }

  @override
  void dispose() {
    _disposed = true;
    _voiceService?.removeListener(_onVoiceChanged);
    unawaited(_voiceService?.cancelListening() ?? Future<void>.value());
    unawaited(_voiceService?.stopSpeaking() ?? Future<void>.value());
    unawaited(_wakeWordService?.resumeAfterSpeech() ?? Future<void>.value());
    _pulseCtrl.dispose();
    super.dispose();
  }

  Future<void> _startListeningTurn() async {
    if (!mounted || _disposed) return;
    final myTurn = ++_turnCounter;
    final voice = context.read<VoiceService>();
    setState(() {
      _errorMessage = null;
      _permanentlyDenied = false;
      _liveTranscript = '';
      _state = IkyLiveState.listening;
    });

    final status = await voice.startListening(
      autoStopOnSilence: true,
      onPartialResult: (partial) {
        if (!mounted || _disposed || myTurn != _turnCounter) return;
        setState(() => _liveTranscript = partial);
      },
      onFinalResult: (finalText) {
        if (!mounted || _disposed || myTurn != _turnCounter) return;
        unawaited(_submitLiveTurn(finalText, myTurn));
      },
    );

    if (!mounted || _disposed || myTurn != _turnCounter) return;
    if (status != MicAccessStatus.granted) {
      setState(() {
        _state = IkyLiveState.error;
        _permanentlyDenied = status == MicAccessStatus.permanentlyDenied;
        _errorMessage = voice.micErrorMessage ??
            'Microphone is unavailable right now.';
      });
    }
  }

  Future<void> _submitLiveTurn(String transcript, int myTurn) async {
    final clean = transcript.trim();
    if (clean.isEmpty) {
      if (mounted && !_disposed && myTurn == _turnCounter) {
        setState(() => _state = IkyLiveState.idle);
      }
      return;
    }
    final chat = context.read<ChatProvider>();
    final voice = context.read<VoiceService>();
    setState(() {
      _liveTranscript = clean;
      _state = IkyLiveState.processing;
    });

    if (_isMuted && voice.isSpeaking) {
      await voice.stopSpeaking();
    }

    await chat.sendMessage(clean, isVoice: true);
    if (!mounted || _disposed || myTurn != _turnCounter) return;

    final lastBot = chat.messages.where((m) => !m.isUser).lastOrNull;
    final reply = lastBot?.text ?? '';
    setState(() {
      _lastReply = IkyLiveScreen.plainTextForDisplay(reply);
    });

    if (_isMuted) {
      await voice.stopSpeaking();
      if (mounted && !_disposed && myTurn == _turnCounter) {
        setState(() => _state = IkyLiveState.idle);
      }
      return;
    }

    if (voice.isSpeaking) {
      setState(() => _state = IkyLiveState.speaking);
    } else if (reply.isNotEmpty && voice.hasVoiceKey) {
      setState(() => _state = IkyLiveState.speaking);
      await voice.speak(reply);
    } else if (voice.liveAutoListenAfterReply) {
      unawaited(_startListeningTurn());
    } else {
      setState(() => _state = IkyLiveState.idle);
    }
  }

  Future<void> _handleOrbTap() async {
    HapticFeedback.lightImpact();
    final voice = context.read<VoiceService>();
    final chat = context.read<ChatProvider>();

    if (_state == IkyLiveState.speaking ||
        _state == IkyLiveState.processing ||
        voice.isSpeaking) {
      final interruptEpoch = ++_turnCounter;
      chat.cancelActiveRequest();
      await voice.stopSpeaking();
      if (!mounted || _disposed || interruptEpoch != _turnCounter) return;
      setState(() => _state = IkyLiveState.interrupted);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      if (!mounted || _disposed || interruptEpoch != _turnCounter) return;
      await _startListeningTurn();
      return;
    }

    if (_state == IkyLiveState.listening) {
      await voice.finishListening(emitFinal: _liveTranscript.trim().isNotEmpty);
      if (mounted && _liveTranscript.trim().isEmpty) {
        setState(() => _state = IkyLiveState.idle);
      }
      return;
    }

    await _startListeningTurn();
  }

  Future<void> _stopAll() async {
    _turnCounter++;
    final voice = context.read<VoiceService>();
    final chat = context.read<ChatProvider>();
    chat.cancelActiveRequest();
    await voice.cancelListening();
    await voice.stopSpeaking();
    if (!mounted || _disposed) return;
    setState(() => _state = IkyLiveState.idle);
  }

  Future<void> _repeatLastReply() async {
    if (_lastReply.trim().isEmpty || _isMuted) return;
    final voice = context.read<VoiceService>();
    await voice.cancelListening();
    if (!mounted || _disposed) return;
    setState(() => _state = IkyLiveState.speaking);
    await voice.speak(_lastReply, isPreview: true);
  }

  Future<void> _toggleMute() async {
    final voice = context.read<VoiceService>();
    setState(() => _isMuted = !_isMuted);
    if (_isMuted) {
      await voice.stopSpeaking();
      if (mounted && _state == IkyLiveState.speaking) {
        setState(() => _state = IkyLiveState.idle);
      }
    }
  }

  String _statusHeadline() {
    switch (_state) {
      case IkyLiveState.listening:
        return 'Listening...';
      case IkyLiveState.processing:
        return 'Thinking...';
      case IkyLiveState.speaking:
        return 'Iky is speaking — tap orb to interrupt';
      case IkyLiveState.interrupted:
        return 'Listening...';
      case IkyLiveState.error:
        return 'Microphone unavailable';
      case IkyLiveState.idle:
        return 'Tap orb to talk';
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final voice = context.watch<VoiceService>();
    final chat = context.watch<ChatProvider>();
    final disableAnims = MediaQuery.maybeDisableAnimationsOf(context) ?? false;

    final Color ringColor;
    switch (_state) {
      case IkyLiveState.listening:
      case IkyLiveState.interrupted:
        ringColor = AppColors.statusActive;
        break;
      case IkyLiveState.speaking:
        ringColor = AppColors.pastelPurple;
        break;
      case IkyLiveState.processing:
        ringColor = AppColors.pastelTeal;
        break;
      case IkyLiveState.error:
        ringColor = AppColors.danger;
        break;
      case IkyLiveState.idle:
        ringColor = pal.textTertiary;
        break;
    }

    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        backgroundColor: pal.bg,
        leading: IconButton(
          icon: const Icon(Icons.close_rounded),
          tooltip: 'Close Iky Live',
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          'Iky Live',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: pal.textPrimary,
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.chat_bubble_outline_rounded, size: 18),
            label: const Text('Switch to text'),
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          child: Column(
            children: [
              Text(
                _statusHeadline(),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: ringColor,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                alignment: WrapAlignment.center,
                children: [
                  FilterChip(
                    label: const Text('Auto-listen'),
                    selected: voice.liveAutoListenAfterReply,
                    onSelected: (v) => voice.setLiveAutoListenAfterReply(v),
                  ),
                  Chip(
                    label: Text(
                      VoiceService.micLocaleLabels[voice.micLocaleId] ??
                          'English (India)',
                    ),
                  ),
                ],
              ),
              const Spacer(),
              TickerMode(
                enabled: !disableAnims && _state != IkyLiveState.idle,
                child: RepaintBoundary(
                  child: Semantics(
                    button: true,
                    label: 'Iky Live orb',
                    child: GestureDetector(
                      key: const Key('iky_live_orb'),
                      onTap: _handleOrbTap,
                      child: AnimatedBuilder(
                        animation: _pulseCtrl,
                        builder: (context, _) {
                          return CustomPaint(
                            painter: _LiveWaveformPainter(
                              phase: _pulseCtrl.value,
                              state: _state,
                              soundLevel: voice.soundLevel,
                              accentColor: ringColor,
                            ),
                            child: SizedBox(
                              width: 210,
                              height: 210,
                              child: Center(
                                child: Hero(
                                  tag: 'iky_live_orb_hero',
                                  child: Material(
                                    type: MaterialType.transparency,
                                    child: Container(
                                      width: 112,
                                      height: 112,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: pal.card,
                                        border: Border.all(
                                          color:
                                              ringColor.withValues(alpha: 0.75),
                                          width: 2,
                                        ),
                                      ),
                                      child: Icon(
                                        _state == IkyLiveState.speaking
                                            ? Icons.graphic_eq_rounded
                                            : (_state == IkyLiveState.listening
                                                ? Icons.mic_rounded
                                                : (_state ==
                                                        IkyLiveState.processing
                                                    ? Icons.more_horiz_rounded
                                                    : Icons.mic_none_rounded)),
                                        size: 42,
                                        color: ringColor,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              if (_errorMessage != null)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.danger.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: AppColors.danger.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Column(
                    children: [
                      Text(
                        _errorMessage!,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: pal.textPrimary, fontSize: 13.5),
                      ),
                      if (_permanentlyDenied) ...[
                        const SizedBox(height: 8),
                        OutlinedButton(
                          onPressed: () => openAppSettings(),
                          child: const Text('Open App Settings'),
                        ),
                      ],
                    ],
                  ),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 150),
                  child: SingleChildScrollView(
                    child: Column(
                      children: [
                        if (_liveTranscript.isNotEmpty)
                          Text(
                            _liveTranscript,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w500,
                              color: pal.textPrimary,
                            ),
                          ),
                        if ((chat.statusText ?? '').isNotEmpty &&
                            _state == IkyLiveState.processing) ...[
                          const SizedBox(height: 8),
                          Text(
                            chat.statusText!,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13,
                              color: pal.textSecondary,
                            ),
                          ),
                        ] else if (_lastReply.isNotEmpty &&
                            _state != IkyLiveState.listening) ...[
                          const SizedBox(height: 8),
                          Text(
                            VoiceService.buildSpokenSummary(
                              _lastReply,
                              maxChars: 240,
                            ),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13.5,
                              color: pal.textSecondary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              const Spacer(),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  Pressable(
                    onTap: _state == IkyLiveState.idle ||
                            _state == IkyLiveState.error
                        ? _startListeningTurn
                        : _stopAll,
                    borderRadius: BorderRadius.circular(24),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: (_state == IkyLiveState.idle ||
                                _state == IkyLiveState.error)
                            ? pal.pillBg
                            : AppColors.danger,
                        borderRadius: BorderRadius.circular(24),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            (_state == IkyLiveState.idle ||
                                    _state == IkyLiveState.error)
                                ? Icons.mic_rounded
                                : Icons.stop_rounded,
                            size: 18,
                            color: (_state == IkyLiveState.idle ||
                                    _state == IkyLiveState.error)
                                ? pal.pillFg
                                : Colors.white,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            (_state == IkyLiveState.idle ||
                                    _state == IkyLiveState.error)
                                ? 'Listen'
                                : 'Stop',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: (_state == IkyLiveState.idle ||
                                      _state == IkyLiveState.error)
                                  ? pal.pillFg
                                  : Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: _lastReply.isEmpty ? null : _repeatLastReply,
                    icon: const Icon(Icons.replay_rounded, size: 18),
                    label: const Text('Repeat'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _toggleMute,
                    icon: Icon(
                      _isMuted
                          ? Icons.volume_off_rounded
                          : Icons.volume_up_rounded,
                      size: 18,
                    ),
                    label: Text(_isMuted ? 'Unmute' : 'Mute'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }
}

class _LiveWaveformPainter extends CustomPainter {
  final double phase;
  final IkyLiveState state;
  final double soundLevel;
  final Color accentColor;

  _LiveWaveformPainter({
    required this.phase,
    required this.state,
    required this.soundLevel,
    required this.accentColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final normalizedDb = ((soundLevel + 2).clamp(0.0, 12.0)) / 12.0;
    final amplitude = state == IkyLiveState.listening
        ? (0.25 + normalizedDb * 0.75)
        : (state == IkyLiveState.speaking
            ? (0.45 + 0.35 * math.sin(phase * 2 * math.pi).abs())
            : (state == IkyLiveState.processing ? 0.3 : 0.08));

    final ringPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;

    for (var i = 0; i < 3; i++) {
      final t = (phase + i * 0.33) % 1.0;
      final r = 56.0 + (46.0 * amplitude * t) + (i * 8.0);
      final alpha = ((1.0 - t) * 0.45 * (0.4 + amplitude)).clamp(0.05, 0.5);
      ringPaint.color = accentColor.withValues(alpha: alpha);
      canvas.drawCircle(center, r, ringPaint);
    }

    if (state == IkyLiveState.listening || state == IkyLiveState.speaking) {
      final barPaint = Paint()
        ..color = accentColor.withValues(alpha: 0.75)
        ..strokeWidth = 3.0
        ..strokeCap = StrokeCap.round;
      const count = 24;
      for (var i = 0; i < count; i++) {
        final angle = (i / count) * 2 * math.pi;
        final wave =
            math.sin(angle * 3 + phase * 2 * math.pi) * (0.4 + amplitude * 0.6);
        const inner = 62.0;
        final outer = inner + 6.0 + (wave.abs() * 18.0 * amplitude);
        final p1 = Offset(
          center.dx + math.cos(angle) * inner,
          center.dy + math.sin(angle) * inner,
        );
        final p2 = Offset(
          center.dx + math.cos(angle) * outer,
          center.dy + math.sin(angle) * outer,
        );
        canvas.drawLine(p1, p2, barPaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _LiveWaveformPainter old) {
    return old.phase != phase ||
        old.state != state ||
        old.soundLevel != soundLevel ||
        old.accentColor != accentColor;
  }
}
