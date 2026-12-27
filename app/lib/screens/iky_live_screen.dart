import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import '../providers/chat_provider.dart';
import '../providers/settings_provider.dart';
import '../services/voice_service.dart';
import '../services/wake_word_service.dart';
import '../theme/app_colors.dart';
import '../utils/performance_tracker.dart';
import '../widgets/iky_motion.dart';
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

  /// Resolves the accent color for a given Live state.
  static Color accentColorForState(IkyLiveState state) {
    switch (state) {
      case IkyLiveState.listening:
      case IkyLiveState.interrupted:
        return AppColors.pastelTeal; // Mint
      case IkyLiveState.speaking:
        return AppColors.pastelPurple; // Lavender
      case IkyLiveState.processing:
        return const Color(0xFFF5B759); // Warm amber
      case IkyLiveState.error:
        return const Color(0xFFFF6B6B); // Soft red
      case IkyLiveState.idle:
        return const Color(0xFF7B8FA6); // Calm midnight slate
    }
  }

  const IkyLiveScreen({
    super.key,
    this.autoStartListening = true,
  });

  @override
  State<IkyLiveScreen> createState() => _IkyLiveScreenState();
}

class _IkyLiveScreenState extends State<IkyLiveScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _pulseCtrl;
  final ScrollController _captionScroll = ScrollController();

  IkyLiveState _state = IkyLiveState.idle;
  String _liveTranscript = '';
  bool _isTranscriptFinal = false;
  String _lastReply = '';
  int _spokenWordReveal = 0;
  Timer? _phraseRevealTimer;
  String? _errorMessage;
  bool _permanentlyDenied = false;
  bool _isMuted = false;
  bool _disposed = false;
  bool _appPaused = false;
  VoiceService? _voiceService;
  bool _wasSpeaking = false;
  int _turnCounter = 0;
  WakeWordService? _wakeWordService;
  ChatProvider? _chatProvider;
  final _OrbMorphState _orbMorph = _OrbMorphState();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    )..repeat();
    PerformanceTracker.instance.setScreen('Iky Live');
    PerformanceTracker.instance.setInteraction('live');

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _wakeWordService = context.read<WakeWordService?>();
      unawaited(
        _wakeWordService?.pauseForActiveSpeech() ?? Future<void>.value(),
      );
      _voiceService = context.read<VoiceService>();
      _voiceService?.addListener(_onVoiceChanged);
      final chat = context.read<ChatProvider>();
      _chatProvider = chat;
      chat.setLiveSessionActive(true);
      final lastBot = chat.messages.where((m) => !m.isUser).lastOrNull;
      if (lastBot != null && lastBot.id != 'welcome_1') {
        _lastReply = IkyLiveScreen.plainTextForDisplay(lastBot.text);
        _spokenWordReveal = _lastReply.split(RegExp(r'\s+')).length;
      }
      if (widget.autoStartListening) {
        unawaited(_startListeningTurn());
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_disposed) return;
    final goingInactive = state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused;
    if (goingInactive && !_appPaused) {
      _appPaused = true;
      _pulseCtrl.stop();
      _phraseRevealTimer?.cancel();
      unawaited(_voiceService?.cancelListening() ?? Future<void>.value());
      unawaited(_voiceService?.stopSpeaking() ?? Future<void>.value());
      if (mounted && _state != IkyLiveState.idle && _state != IkyLiveState.error) {
        setState(() => _state = IkyLiveState.idle);
      }
    } else if (state == AppLifecycleState.resumed && _appPaused) {
      _appPaused = false;
      _syncPulseAnimation();
    }
  }

  void _syncPulseAnimation() {
    if (_disposed || _appPaused || !mounted) return;
    final disableAnims = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (disableAnims) {
      _pulseCtrl.stop();
    } else if (!_pulseCtrl.isAnimating) {
      _pulseCtrl.repeat();
    }
  }

  void _setLiveState(IkyLiveState next) {
    if (_state != next) {
      HapticFeedback.selectionClick();
    }
    _state = next;
  }

  void _onVoiceChanged() {
    if (!mounted || _disposed || _voiceService == null) return;
    final speakingNow = _voiceService!.isSpeaking;
    if (speakingNow && _state != IkyLiveState.speaking && !_isMuted) {
      setState(() => _setLiveState(IkyLiveState.speaking));
    } else if (_wasSpeaking &&
        !speakingNow &&
        _state == IkyLiveState.speaking) {
      _finishPhraseReveal();
      if (_voiceService!.liveAutoListenAfterReply && !_isMuted && !_appPaused) {
        unawaited(_startListeningTurn());
      } else {
        setState(() => _setLiveState(IkyLiveState.idle));
      }
    } else if (mounted) {
      setState(() {});
    }
    _wasSpeaking = speakingNow;
  }

  void _startPhraseReveal(String text) {
    _phraseRevealTimer?.cancel();
    final words = text.trim().split(RegExp(r'\s+'));
    if (words.isEmpty || text.trim().isEmpty) {
      _spokenWordReveal = 0;
      return;
    }
    _spokenWordReveal = math.min(3, words.length);
    _scrollCaptionsToBottom();
    if (_spokenWordReveal >= words.length) return;
    _phraseRevealTimer = Timer.periodic(
      const Duration(milliseconds: 170),
      (timer) {
        if (!mounted || _disposed || _state != IkyLiveState.speaking) {
          timer.cancel();
          return;
        }
        setState(() {
          _spokenWordReveal = math.min(words.length, _spokenWordReveal + 3);
        });
        _scrollCaptionsToBottom();
        if (_spokenWordReveal >= words.length) {
          timer.cancel();
        }
      },
    );
  }

  void _finishPhraseReveal() {
    _phraseRevealTimer?.cancel();
    if (_lastReply.isEmpty) return;
    final words = _lastReply.trim().split(RegExp(r'\s+'));
    if (mounted && _spokenWordReveal < words.length) {
      setState(() => _spokenWordReveal = words.length);
      _scrollCaptionsToBottom();
    }
  }

  void _scrollCaptionsToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_captionScroll.hasClients) return;
      _captionScroll.animateTo(
        _captionScroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _chatProvider?.setLiveSessionActive(false);
    WidgetsBinding.instance.removeObserver(this);
    _phraseRevealTimer?.cancel();
    _captionScroll.dispose();
    _voiceService?.removeListener(_onVoiceChanged);
    unawaited(_voiceService?.cancelListening() ?? Future<void>.value());
    unawaited(_voiceService?.stopSpeaking() ?? Future<void>.value());
    unawaited(_wakeWordService?.resumeAfterSpeech() ?? Future<void>.value());
    _pulseCtrl.dispose();
    PerformanceTracker.instance.clearInteraction('live');
    super.dispose();
  }

  Future<void> _startListeningTurn() async {
    if (!mounted || _disposed || _appPaused) return;
    final myTurn = ++_turnCounter;
    final voice = context.read<VoiceService>();
    _phraseRevealTimer?.cancel();
    setState(() {
      _errorMessage = null;
      _permanentlyDenied = false;
      _liveTranscript = '';
      _isTranscriptFinal = false;
      _setLiveState(IkyLiveState.listening);
    });
    _syncPulseAnimation();

    final status = await voice.startListening(
      autoStopOnSilence: true,
      onPartialResult: (partial) {
        if (!mounted || _disposed || myTurn != _turnCounter) return;
        setState(() {
          _liveTranscript = partial;
          _isTranscriptFinal = false;
        });
        _scrollCaptionsToBottom();
      },
      onFinalResult: (finalText) {
        if (!mounted || _disposed || myTurn != _turnCounter) return;
        setState(() {
          _liveTranscript = finalText;
          _isTranscriptFinal = true;
        });
        unawaited(_submitLiveTurn(finalText, myTurn));
      },
    );

    if (!mounted || _disposed || myTurn != _turnCounter) return;
    if (status != MicAccessStatus.granted) {
      setState(() {
        _setLiveState(IkyLiveState.error);
        _permanentlyDenied = status == MicAccessStatus.permanentlyDenied;
        _errorMessage =
            voice.micErrorMessage ?? 'Microphone is unavailable right now.';
      });
    }
  }

  Future<void> _submitLiveTurn(String transcript, int myTurn) async {
    final clean = transcript.trim();
    if (clean.isEmpty) {
      if (mounted && !_disposed && myTurn == _turnCounter) {
        setState(() => _setLiveState(IkyLiveState.idle));
      }
      return;
    }
    final chat = context.read<ChatProvider>();
    final voice = context.read<VoiceService>();
    setState(() {
      _liveTranscript = clean;
      _isTranscriptFinal = true;
      _setLiveState(IkyLiveState.processing);
    });

    if (_isMuted && voice.isSpeaking) {
      await voice.stopSpeaking();
    }

    await chat.sendMessage(clean, isVoice: true);
    if (!mounted || _disposed || myTurn != _turnCounter) return;

    final lastBot = chat.messages.where((m) => !m.isUser).lastOrNull;
    final reply = IkyLiveScreen.plainTextForDisplay(lastBot?.text ?? '');
    setState(() {
      _lastReply = reply;
    });

    if (_isMuted) {
      await voice.stopSpeaking();
      _finishPhraseReveal();
      if (mounted && !_disposed && myTurn == _turnCounter) {
        setState(() => _setLiveState(IkyLiveState.idle));
      }
      return;
    }

    if (voice.isSpeaking) {
      setState(() => _setLiveState(IkyLiveState.speaking));
      _startPhraseReveal(reply);
    } else if (reply.isNotEmpty && voice.hasVoiceKey) {
      setState(() => _setLiveState(IkyLiveState.speaking));
      _startPhraseReveal(reply);
      await voice.speak(reply);
    } else if (voice.liveAutoListenAfterReply && !_appPaused) {
      _finishPhraseReveal();
      unawaited(_startListeningTurn());
    } else {
      _finishPhraseReveal();
      setState(() => _setLiveState(IkyLiveState.idle));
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
      _phraseRevealTimer?.cancel();
      chat.cancelActiveRequest();
      await voice.stopSpeaking();
      if (!mounted || _disposed || interruptEpoch != _turnCounter) return;
      setState(() => _setLiveState(IkyLiveState.interrupted));
      await Future<void>.delayed(const Duration(milliseconds: 110));
      if (!mounted || _disposed || interruptEpoch != _turnCounter) return;
      await _startListeningTurn();
      return;
    }

    if (_state == IkyLiveState.listening) {
      await voice.finishListening(emitFinal: _liveTranscript.trim().isNotEmpty);
      if (mounted && _liveTranscript.trim().isEmpty) {
        setState(() => _setLiveState(IkyLiveState.idle));
      }
      return;
    }

    await _startListeningTurn();
  }

  Future<void> _stopAll() async {
    HapticFeedback.mediumImpact();
    _turnCounter++;
    _phraseRevealTimer?.cancel();
    final voice = context.read<VoiceService>();
    final chat = context.read<ChatProvider>();
    chat.cancelActiveRequest();
    await voice.cancelListening();
    await voice.stopSpeaking();
    if (!mounted || _disposed) return;
    setState(() => _setLiveState(IkyLiveState.idle));
  }

  Future<void> _toggleMute() async {
    HapticFeedback.selectionClick();
    final voice = context.read<VoiceService>();
    setState(() => _isMuted = !_isMuted);
    if (_isMuted) {
      _phraseRevealTimer?.cancel();
      await voice.stopSpeaking();
      if (mounted && _state == IkyLiveState.speaking) {
        setState(() => _setLiveState(IkyLiveState.idle));
      }
    }
  }

  String _stateTitle() {
    switch (_state) {
      case IkyLiveState.listening:
      case IkyLiveState.interrupted:
        return 'Listening...';
      case IkyLiveState.processing:
        return 'Thinking...';
      case IkyLiveState.speaking:
        return 'Iky is speaking';
      case IkyLiveState.error:
        return 'Microphone unavailable';
      case IkyLiveState.idle:
        return 'Ready';
    }
  }

  String _stateHint() {
    switch (_state) {
      case IkyLiveState.speaking:
        return 'Tap the orb anytime to interrupt';
      case IkyLiveState.processing:
        return 'Working on it — tap to cancel';
      case IkyLiveState.listening:
      case IkyLiveState.interrupted:
        return 'Go ahead — tap the orb when done';
      case IkyLiveState.error:
        return 'Check microphone access and retry';
      case IkyLiveState.idle:
        return 'Tap the orb whenever you\'re ready';
    }
  }

  String _visibleReplyCaption() {
    if (_lastReply.isEmpty) return '';
    if (_state != IkyLiveState.speaking) return _lastReply;
    final words = _lastReply.trim().split(RegExp(r'\s+'));
    if (_spokenWordReveal <= 0) return '';
    if (_spokenWordReveal >= words.length) return _lastReply;
    return words.take(_spokenWordReveal).join(' ');
  }

  void _openLiveSettingsSheet(BuildContext context) {
    final pal = IkyPalette.of(context);
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: pal.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => Consumer<VoiceService>(
        builder: (modalCtx, voice, _) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(22, 18, 22, 24),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Voice & Mic Settings',
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            color: pal.textPrimary,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close',
                        onPressed: () => Navigator.pop(ctx),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      'Auto-listen after reply',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: pal.textPrimary,
                      ),
                    ),
                    subtitle: Text(
                      'Keep the hands-free loop going automatically',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: pal.textSecondary,
                      ),
                    ),
                    value: voice.liveAutoListenAfterReply,
                    onChanged: voice.setLiveAutoListenAfterReply,
                  ),
                  Divider(color: pal.border, height: 22),
                  Text(
                    'Speech language',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: pal.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: VoiceService.micLocaleLabels.entries.map((entry) {
                      final selected = voice.micLocaleId == entry.key;
                      return ChoiceChip(
                        label: Text(entry.value),
                        selected: selected,
                        onSelected: (_) => voice.setMicLocaleId(entry.key),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Silence wait before sending',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: pal.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: VoiceService.silenceOptionsSeconds.map((sec) {
                      final selected = (voice.micSilenceSeconds - sec).abs() < 0.1;
                      final label = sec == sec.roundToDouble()
                          ? '${sec.toInt()} s'
                          : '${sec.toStringAsFixed(1)} s';
                      return ChoiceChip(
                        label: Text(label),
                        selected: selected,
                        onSelected: (_) => voice.setMicSilenceSeconds(sec),
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _openVoicePickerSheet(BuildContext context) {
    final pal = IkyPalette.of(context);
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      backgroundColor: pal.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => Consumer<VoiceService>(
        builder: (_, voice, __) => Padding(
          padding: const EdgeInsets.fromLTRB(22, 18, 22, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Choose Voice',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: pal.textPrimary,
                ),
              ),
              const SizedBox(height: 10),
              for (final profile in VoiceService.curatedVoices)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    voice.selectedVoiceId == profile.id
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_unchecked_rounded,
                    color: voice.selectedVoiceId == profile.id
                        ? AppColors.pastelTeal
                        : pal.textSecondary,
                  ),
                  title: Text(
                    profile.name,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: pal.textPrimary,
                    ),
                  ),
                  subtitle: Text(
                    profile.description,
                    style: TextStyle(fontSize: 12.5, color: pal.textSecondary),
                  ),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    voice.selectVoice(profile.id);
                    Navigator.pop(ctx);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final voiceName = context.select<VoiceService, String>(
      (v) => v.selectedVoiceProfile.name,
    );
    final soundLevel = context.select<VoiceService, double>(
      (v) => v.soundLevel,
    );
    final chatStatusText = context.select<ChatProvider, String?>(
      (c) => c.statusText,
    );
    final smoothActive = context.select<SettingsProvider?, bool>(
      (s) => s?.isSmoothModeActive ?? false,
    );
    final disableAnims =
        smoothActive || (MediaQuery.maybeDisableAnimationsOf(context) ?? false);

    final accentColor = IkyLiveScreen.accentColorForState(_state);
    final media = MediaQuery.of(context);
    final isSessionActive =
        _state != IkyLiveState.idle && _state != IkyLiveState.error;
    final captionReply = _visibleReplyCaption();

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF07090F),
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0xFF080B14),
                Color(0xFF0E1320),
                Color(0xFF07090F),
              ],
            ),
          ),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
              child: Column(
                children: [
                  // Top Bar: Close chevron | Voice chip | Settings gear
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      SizedBox(
                        width: 48,
                        height: 48,
                        child: IconButton(
                          key: const Key('iky_live_close_btn'),
                          tooltip: 'Close Iky Live',
                          onPressed: () => Navigator.of(context).pop(),
                          icon: const Icon(
                            Icons.keyboard_arrow_down_rounded,
                            color: Colors.white,
                            size: 28,
                          ),
                        ),
                      ),
                      Pressable(
                        key: const Key('iky_live_voice_chip'),
                        onTap: () => _openVoicePickerSheet(context),
                        borderRadius: BorderRadius.circular(24),
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 48),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(24),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.14),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.record_voice_over_rounded,
                                size: 17,
                                color: accentColor,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                voiceName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                Icons.expand_more_rounded,
                                size: 18,
                                color: Colors.white.withValues(alpha: 0.72),
                              ),
                            ],
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 48,
                        height: 48,
                        child: IconButton(
                          key: const Key('iky_live_settings_btn'),
                          tooltip: 'Live voice settings',
                          onPressed: () => _openLiveSettingsSheet(context),
                          icon: Icon(
                            Icons.settings_outlined,
                            color: Colors.white.withValues(alpha: 0.88),
                            size: 23,
                          ),
                        ),
                      ),
                    ],
                  ),

                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final orbDiameter = (media.size.width * 0.56).clamp(
                          156.0,
                          math.max<double>(
                            156.0,
                            math.min<double>(268.0, constraints.maxHeight * 0.46),
                          ),
                        );
                        return SingleChildScrollView(
                          physics: const BouncingScrollPhysics(),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              minHeight: constraints.maxHeight,
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                // Big state headline above the orb
                                AnimatedSwitcher(
                                  duration: disableAnims
                                      ? Duration.zero
                                      : const Duration(milliseconds: 220),
                                  child: Text(
                                    _stateTitle(),
                                    key: ValueKey<String>(_stateTitle()),
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 22,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: -0.3,
                                      color: accentColor,
                                    ),
                                  ),
                                ),

                                const SizedBox(height: 16),

                                // Large centered layered fluid orb (no flying Hero mic)
                                TickerMode(
                                  enabled: !disableAnims && !_appPaused,
                                  child: RepaintBoundary(
                                    child: Semantics(
                                      button: true,
                                      label: 'Iky Live orb — ${_stateTitle()}',
                                      child: GestureDetector(
                                        key: const Key('iky_live_orb'),
                                        onTap: _handleOrbTap,
                                        child: SizedBox(
                                          width: orbDiameter + 44,
                                          height: orbDiameter + 44,
                                          child: CustomPaint(
                                            painter: _LiveOrbPainter(
                                              animation: _pulseCtrl,
                                              morph: _orbMorph,
                                              state: _state,
                                              soundLevel: soundLevel,
                                              accentColor: accentColor,
                                              simplified: smoothActive,
                                              orbDiameter: orbDiameter,
                                            ),
                                            child: Center(
                                              child: Container(
                                                width: orbDiameter * 0.34,
                                                height: orbDiameter * 0.34,
                                                decoration: BoxDecoration(
                                                  shape: BoxShape.circle,
                                                  color: const Color(0xFF0A0E18)
                                                      .withValues(alpha: 0.38),
                                                  border: Border.all(
                                                    color: Colors.white
                                                        .withValues(alpha: 0.24),
                                                    width: 1.25,
                                                  ),
                                                ),
                                                child: AnimatedSwitcher(
                                                  duration: disableAnims
                                                      ? Duration.zero
                                                      : const Duration(
                                                          milliseconds: 180),
                                                  child: Icon(
                                                    _state == IkyLiveState.speaking
                                                        ? Icons.graphic_eq_rounded
                                                        : (_state == IkyLiveState.listening
                                                            ? Icons.mic_rounded
                                                            : (_state ==
                                                                    IkyLiveState.processing
                                                                ? Icons.auto_awesome_rounded
                                                                : (_state ==
                                                                        IkyLiveState.error
                                                                    ? Icons
                                                                        .mic_off_rounded
                                                                    : Icons
                                                                        .mic_none_rounded))),
                                                    key: ValueKey<IkyLiveState>(_state),
                                                    size: orbDiameter * 0.16,
                                                    color: Colors.white,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),

                                const SizedBox(height: 10),

                                // Small interaction hint below the orb
                                Text(
                                  _stateHint(),
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w500,
                                    color: Colors.white.withValues(alpha: 0.62),
                                  ),
                                ),

                                const SizedBox(height: 18),

                                // Error card OR Large 22-24sp live captions (max 4 lines, fading edges)
                                if (_errorMessage != null)
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(16),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFFF6B6B)
                                          .withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(20),
                                      border: Border.all(
                                        color: const Color(0xFFFF6B6B)
                                            .withValues(alpha: 0.45),
                                      ),
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          _errorMessage!,
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 15,
                                            height: 1.35,
                                          ),
                                        ),
                                        const SizedBox(height: 12),
                                        Wrap(
                                          spacing: 10,
                                          runSpacing: 8,
                                          alignment: WrapAlignment.center,
                                          children: [
                                            FilledButton.tonalIcon(
                                              onPressed: _startListeningTurn,
                                              icon: const Icon(
                                                Icons.refresh_rounded,
                                                size: 18,
                                              ),
                                              label: const Text('Retry'),
                                            ),
                                            if (_permanentlyDenied)
                                              OutlinedButton(
                                                onPressed: () =>
                                                    openAppSettings(),
                                                style: OutlinedButton.styleFrom(
                                                  foregroundColor: Colors.white,
                                                  side: BorderSide(
                                                    color: Colors.white
                                                        .withValues(alpha: 0.35),
                                                  ),
                                                ),
                                                child: const Text(
                                                  'Open App Settings',
                                                ),
                                              ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  )
                                else
                                  ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxHeight: 136 *
                                          media.textScaler
                                              .scale(1.0)
                                              .clamp(1.0, 1.35),
                                    ),
                                    child: EdgeFadeOverlay(
                                      bgColor: const Color(0xFF0A0E18),
                                      height: 16,
                                      child: SingleChildScrollView(
                                        controller: _captionScroll,
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 8,
                                        ),
                                        child: Column(
                                          children: [
                                            if (_liveTranscript.isNotEmpty)
                                              Text(
                                                _liveTranscript,
                                                textAlign: TextAlign.center,
                                                style: TextStyle(
                                                  fontSize: 22.5,
                                                  height: 1.3,
                                                  fontWeight: FontWeight.w500,
                                                  color: _isTranscriptFinal
                                                      ? Colors.white
                                                      : Colors.white
                                                          .withValues(alpha: 0.58),
                                                ),
                                              ),
                                            if ((chatStatusText ?? '')
                                                    .isNotEmpty &&
                                                _state ==
                                                    IkyLiveState.processing) ...[
                                              if (_liveTranscript.isNotEmpty)
                                                const SizedBox(height: 8),
                                              Text(
                                                chatStatusText!,
                                                textAlign: TextAlign.center,
                                                style: TextStyle(
                                                  fontSize: 15,
                                                  color: accentColor.withValues(
                                                    alpha: 0.9,
                                                  ),
                                                  fontWeight: FontWeight.w500,
                                                ),
                                              ),
                                            ] else if (captionReply.isNotEmpty &&
                                                _state !=
                                                    IkyLiveState.listening) ...[
                                              if (_liveTranscript.isNotEmpty)
                                                const SizedBox(height: 10),
                                              Text(
                                                captionReply,
                                                textAlign: TextAlign.center,
                                                style: TextStyle(
                                                  fontSize: 22,
                                                  height: 1.32,
                                                  fontWeight: FontWeight.w600,
                                                  color: Colors.white
                                                      .withValues(alpha: 0.94),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),

                  const SizedBox(height: 12),

                  // Minimal Bottom Controls (48 dp+ circular buttons):
                  // Mute | Big central Stop/End (or Listen) | Keyboard (switch to text)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      _CircularLiveButton(
                        key: const Key('iky_live_mute_btn'),
                        size: 56,
                        icon: _isMuted
                            ? Icons.volume_off_rounded
                            : Icons.volume_up_rounded,
                        label: _isMuted ? 'Unmute' : 'Mute',
                        bgColor: _isMuted
                            ? const Color(0xFFFF6B6B).withValues(alpha: 0.24)
                            : Colors.white.withValues(alpha: 0.10),
                        fgColor: Colors.white,
                        borderColor: _isMuted
                            ? const Color(0xFFFF6B6B)
                            : Colors.white.withValues(alpha: 0.16),
                        onTap: _toggleMute,
                      ),
                      _CircularLiveButton(
                        key: const Key('iky_live_stop_btn'),
                        size: 72,
                        iconSize: 30,
                        icon: isSessionActive
                            ? Icons.stop_rounded
                            : Icons.mic_rounded,
                        label: isSessionActive ? 'End turn' : 'Talk',
                        bgColor: isSessionActive
                            ? const Color(0xFFFF6B6B)
                            : AppColors.pastelTeal,
                        fgColor: isSessionActive
                            ? Colors.white
                            : AppColors.blackPill,
                        borderColor: Colors.transparent,
                        onTap: isSessionActive ? _stopAll : _startListeningTurn,
                      ),
                      _CircularLiveButton(
                        key: const Key('iky_live_keyboard_btn'),
                        size: 56,
                        icon: Icons.keyboard_rounded,
                        label: 'Switch to text',
                        bgColor: Colors.white.withValues(alpha: 0.10),
                        fgColor: Colors.white,
                        borderColor: Colors.white.withValues(alpha: 0.16),
                        onTap: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CircularLiveButton extends StatelessWidget {
  final double size;
  final double iconSize;
  final IconData icon;
  final String label;
  final Color bgColor;
  final Color fgColor;
  final Color borderColor;
  final VoidCallback onTap;

  const _CircularLiveButton({
    super.key,
    required this.size,
    this.iconSize = 24,
    required this.icon,
    required this.label,
    required this.bgColor,
    required this.fgColor,
    required this.borderColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: Tooltip(
        message: label,
        child: Pressable(
          onTap: onTap,
          borderRadius: BorderRadius.circular(size),
          child: Container(
            width: math.max(48.0, size),
            height: math.max(48.0, size),
            decoration: BoxDecoration(
              color: bgColor,
              shape: BoxShape.circle,
              border: borderColor == Colors.transparent
                  ? null
                  : Border.all(color: borderColor, width: 1.4),
            ),
            child: Icon(icon, size: iconSize, color: fgColor),
          ),
        ),
      ),
    );
  }
}

/// Continuous per-frame smoothing state so the fluid orb morphs cleanly
/// between idle, listening, thinking, speaking, and error without jumps.
class _OrbMorphState {
  final Stopwatch _clock = Stopwatch()..start();
  int _lastUs = 0;
  double timeSec = 0.0;
  double smoothLevel = 0.0;
  double wIdle = 1.0;
  double wListen = 0.0;
  double wThink = 0.0;
  double wSpeak = 0.0;
  double wError = 0.0;
  Color primaryColor = const Color(0xFF7B8FA6);
  Color secondaryColor = AppColors.pastelPurple;

  void step({
    required IkyLiveState state,
    required double rawDb,
    required Color targetPrimary,
  }) {
    final nowUs = _clock.elapsedMicroseconds;
    final rawDt = _lastUs == 0 ? 0.016 : (nowUs - _lastUs) / 1e6;
    _lastUs = nowUs;
    final dt = rawDt <= 0.001 ? 0.016 : rawDt.clamp(0.004, 0.05);

    final targetLevel = ((rawDb + 2.0).clamp(0.0, 12.0)) / 12.0;
    final levelRate = targetLevel > smoothLevel ? 18.0 : 7.0;
    smoothLevel += (targetLevel - smoothLevel) * (1.0 - math.exp(-dt * levelRate));

    final blend = 1.0 - math.exp(-dt * 7.5);
    double targetIdle = 0.0, targetListen = 0.0, targetThink = 0.0;
    double targetSpeak = 0.0, targetError = 0.0;
    Color targetSecondary = AppColors.pastelTeal;
    switch (state) {
      case IkyLiveState.idle:
        targetIdle = 1.0;
        targetSecondary = AppColors.pastelPurple;
        break;
      case IkyLiveState.listening:
      case IkyLiveState.interrupted:
        targetListen = 1.0;
        targetSecondary = const Color(0xFF4FB8FF);
        break;
      case IkyLiveState.processing:
        targetThink = 1.0;
        targetSecondary = AppColors.pastelPurple;
        break;
      case IkyLiveState.speaking:
        targetSpeak = 1.0;
        targetSecondary = AppColors.pastelTeal;
        break;
      case IkyLiveState.error:
        targetError = 1.0;
        targetSecondary = const Color(0xFFFFA07A);
        break;
    }

    wIdle += (targetIdle - wIdle) * blend;
    wListen += (targetListen - wListen) * blend;
    wThink += (targetThink - wThink) * blend;
    wSpeak += (targetSpeak - wSpeak) * blend;
    wError += (targetError - wError) * blend;

    primaryColor = Color.lerp(primaryColor, targetPrimary, blend) ?? targetPrimary;
    secondaryColor = Color.lerp(secondaryColor, targetSecondary, blend) ?? targetSecondary;

    final speed = 0.72 * wIdle +
        (1.45 + smoothLevel * 1.15) * wListen +
        2.15 * wThink +
        1.85 * wSpeak +
        0.95 * wError;
    timeSec += dt * math.max(0.45, speed);
  }
}

class _LiveOrbPainter extends CustomPainter {
  final Animation<double> animation;
  final _OrbMorphState morph;
  final IkyLiveState state;
  final double soundLevel;
  final Color accentColor;
  final bool simplified;
  final double orbDiameter;

  static const int _segments = 72;
  static const double _twoPi = 2 * math.pi;

  _LiveOrbPainter({
    required this.animation,
    required this.morph,
    required this.state,
    required this.soundLevel,
    required this.accentColor,
    required this.simplified,
    required this.orbDiameter,
  }) : super(repaint: animation);

  Path _fluidBlobPath({
    required Offset center,
    required double radius,
    required double time,
    required double amp1,
    required double amp2,
    required double amp3,
    required double phaseShift,
  }) {
    final path = Path();
    for (var i = 0; i <= _segments; i++) {
      final a = (i / _segments) * _twoPi;
      final wave = amp1 * math.sin(a * 2.0 + time * 1.3 + phaseShift) +
          amp2 * math.cos(a * 3.0 - time * 1.7 + phaseShift * 1.4) +
          amp3 * math.sin(a * 5.0 + time * 2.3 - phaseShift * 0.8);
      final r = radius * (1.0 + wave);
      final x = center.dx + math.cos(a) * r;
      final y = center.dy + math.sin(a) * r;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    path.close();
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    morph.step(
      state: state,
      rawDb: soundLevel,
      targetPrimary: accentColor,
    );

    final center = Offset(size.width / 2, size.height / 2);
    final baseR = orbDiameter * 0.42;
    final t = morph.timeSec;
    final primary = morph.primaryColor;
    final secondary = morph.secondaryColor;

    if (simplified) {
      final rect = Rect.fromCircle(center: center, radius: baseR);
      canvas.drawCircle(
        center,
        baseR,
        Paint()
          ..shader = RadialGradient(
            center: const Alignment(-0.28, -0.32),
            colors: [
              Colors.white.withValues(alpha: 0.22),
              primary.withValues(alpha: 0.82),
              secondary.withValues(alpha: 0.28),
            ],
            stops: const [0.0, 0.56, 1.0],
          ).createShader(rect),
      );
      return;
    }

    // State-blended physical breathing & harmonic deformation
    final idleBreath = 0.032 * math.sin(t * 1.25);
    final listenScale = 0.055 * math.sin(t * 2.0) + morph.smoothLevel * 0.14;
    final speakCadence = 0.055 * math.sin(t * 3.1).abs() +
        0.042 * math.sin(t * 5.2 + 0.9).abs();
    final thinkPulse = 0.025 * math.cos(t * 2.4);
    final errorRipple = 0.022 * math.sin(t * 4.5);

    final scale = 1.0 +
        idleBreath * morph.wIdle +
        listenScale * morph.wListen +
        thinkPulse * morph.wThink +
        speakCadence * morph.wSpeak +
        errorRipple * morph.wError;
    final r = baseR * scale;

    final ampBase = 0.018 * morph.wIdle +
        (0.038 + morph.smoothLevel * 0.068) * morph.wListen +
        0.032 * morph.wThink +
        (0.042 + 0.028 * math.sin(t * 4.0).abs()) * morph.wSpeak +
        0.024 * morph.wError;

    // 1. Soft outer ambient halo
    final haloR = r * (1.56 + 0.10 * morph.wListen * morph.smoothLevel);
    canvas.drawCircle(
      center,
      haloR,
      Paint()
        ..shader = RadialGradient(
          colors: [
            primary.withValues(alpha: 0.26),
            secondary.withValues(alpha: 0.11),
            Colors.transparent,
          ],
          stops: const [0.0, 0.52, 1.0],
        ).createShader(Rect.fromCircle(center: center, radius: haloR)),
    );

    // 2. Speaking soft expanding concentric wave rings (morph smoothly in/out)
    if (morph.wSpeak > 0.02) {
      for (var i = 0; i < 2; i++) {
        final waveT = ((t * 0.52) + i * 0.5) % 1.0;
        final ringR = r * (1.02 + 0.34 * waveT);
        final alpha = ((1.0 - waveT) * 0.34 * morph.wSpeak).clamp(0.0, 0.34);
        canvas.drawCircle(
          center,
          ringR,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.0 - waveT * 0.8
            ..color = primary.withValues(alpha: alpha),
        );
      }
    }

    // 3. Outer organic fluid veil lobe
    final outerPath = _fluidBlobPath(
      center: center,
      radius: r * 1.13,
      time: -t * 0.85,
      amp1: ampBase * 1.05,
      amp2: ampBase * 0.65,
      amp3: ampBase * 0.32,
      phaseShift: 0.9,
    );
    canvas.drawPath(
      outerPath,
      Paint()
        ..shader = RadialGradient(
          center: Alignment(
            0.35 * math.cos(t * 0.6),
            0.35 * math.sin(t * 0.6),
          ),
          colors: [
            secondary.withValues(alpha: 0.30),
            primary.withValues(alpha: 0.14),
            Colors.transparent,
          ],
          stops: const [0.0, 0.62, 1.0],
        ).createShader(Rect.fromCircle(center: center, radius: r * 1.28)),
    );

    // 4. Mid translucent fluid lobe (dual-tone gradient)
    final midPath = _fluidBlobPath(
      center: center,
      radius: r * 1.03,
      time: t * 1.05,
      amp1: ampBase * 0.92,
      amp2: ampBase * 0.72,
      amp3: ampBase * 0.38,
      phaseShift: 2.3,
    );
    canvas.drawPath(
      midPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment(
            math.cos(t * 0.55) * 0.9,
            math.sin(t * 0.55) * 0.9,
          ),
          end: Alignment(
            -math.cos(t * 0.55) * 0.9,
            -math.sin(t * 0.55) * 0.9,
          ),
          colors: [
            secondary.withValues(alpha: 0.52),
            primary.withValues(alpha: 0.44),
          ],
        ).createShader(Rect.fromCircle(center: center, radius: r * 1.15)),
    );

    // 5. Primary rich fluid core lobe
    final corePath = _fluidBlobPath(
      center: center,
      radius: r * 0.94,
      time: t * 1.2,
      amp1: ampBase * 0.72,
      amp2: ampBase * 0.54,
      amp3: ampBase * 0.25,
      phaseShift: 0.0,
    );
    final coreRect = Rect.fromCircle(center: center, radius: r);
    canvas.drawPath(
      corePath,
      Paint()
        ..shader = RadialGradient(
          center: Alignment(
            -0.28 + 0.14 * math.sin(t * 0.7),
            -0.30 + 0.14 * math.cos(t * 0.6),
          ),
          colors: [
            Colors.white.withValues(alpha: 0.34),
            primary.withValues(alpha: 0.90),
            Color.lerp(primary, secondary, 0.55)!.withValues(alpha: 0.58),
          ],
          stops: const [0.0, 0.52, 1.0],
        ).createShader(coreRect),
    );

    // 6. Soft orbital swirl when thinking/processing (smoothly morphed by wThink)
    if (morph.wThink > 0.02) {
      final swirlRect = Rect.fromCircle(center: center, radius: r * 1.04);
      final swirl1 = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.2
        ..strokeCap = StrokeCap.round
        ..shader = SweepGradient(
          startAngle: 0,
          endAngle: _twoPi,
          transform: GradientRotation(t * 2.2),
          colors: [
            Colors.transparent,
            primary.withValues(alpha: 0.92 * morph.wThink),
            Colors.white.withValues(alpha: 0.88 * morph.wThink),
            Colors.transparent,
          ],
          stops: const [0.0, 0.20, 0.32, 0.52],
        ).createShader(swirlRect);
      canvas.drawCircle(center, r * 1.04, swirl1);

      final swirl2Rect = Rect.fromCircle(center: center, radius: r * 0.78);
      final swirl2 = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round
        ..shader = SweepGradient(
          startAngle: 0,
          endAngle: _twoPi,
          transform: GradientRotation(-t * 1.7 + 1.2),
          colors: [
            Colors.transparent,
            secondary.withValues(alpha: 0.78 * morph.wThink),
            Colors.transparent,
          ],
          stops: const [0.0, 0.26, 0.52],
        ).createShader(swirl2Rect);
      canvas.drawCircle(center, r * 0.78, swirl2);
    }

    // 7. Subtle top-left specular glass arc for tactile spherical depth
    final sheenRect = Rect.fromCircle(
      center: Offset(center.dx - r * 0.06, center.dy - r * 0.06),
      radius: r * 0.78,
    );
    canvas.drawArc(
      sheenRect,
      math.pi * 1.12,
      math.pi * 0.42,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round
        ..color = Colors.white.withValues(alpha: 0.22),
    );
  }

  @override
  bool shouldRepaint(covariant _LiveOrbPainter old) {
    return old.state != state ||
        old.soundLevel != soundLevel ||
        old.accentColor != accentColor ||
        old.simplified != simplified ||
        old.orbDiameter != orbDiameter;
  }
}
