import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../providers/settings_provider.dart';
import '../services/calendar_service.dart';
import '../services/gemini_agent_service.dart';
import '../services/local_notification_service.dart';
import '../services/secret_store_service.dart';
import '../services/voice_service.dart';
import '../theme/app_colors.dart';
import '../widgets/api_key_setup_cards.dart';
import '../widgets/email_setup_card.dart';
import '../widgets/iky_logo.dart';
import '../widgets/pressable.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen>
    with WidgetsBindingObserver {
  final PageController _pageController = PageController();
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _pronCtrl = TextEditingController();
  final TextEditingController _geminiKeyCtrl = TextEditingController();
  final TextEditingController _voiceKeyCtrl = TextEditingController();

  int _pageIndex = 0;
  bool _isReplay = false;
  bool _hideGeminiKey = true;
  bool _verifyingGemini = false;
  bool _geminiVerifiedOk = false;
  bool _geminiEditingKey = false;
  String? _geminiStatusMsg;
  String? _geminiFormatWarning;
  bool _hideVoiceKey = true;
  bool _verifyingVoice = false;
  bool _voiceVerifiedOk = false;
  bool _voiceEditingKey = false;
  String? _voiceStatusMsg;
  bool _calendarBusy = false;
  bool _googleCalendarBusy = false;
  String? _calendarFeedback;
  bool _calendarFeedbackIsError = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final initialSettings = context.read<SettingsProvider>();
    _isReplay = initialSettings.userName.isNotEmpty;
    // Fresh installs start with empty name/pronunciation; Replay Welcome Guide
    // prefills previously saved values without wiping existing data.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final settings = context.read<SettingsProvider>();
      SecretStoreService? secrets;
      try {
        secrets = context.read<SecretStoreService?>();
      } catch (_) {}
      bool changed = false;
      if (settings.userName.isNotEmpty && _nameCtrl.text.isEmpty) {
        _nameCtrl.text = settings.userName;
        changed = true;
      }
      if (settings.userPronunciation.isNotEmpty && _pronCtrl.text.isEmpty) {
        _pronCtrl.text = settings.userPronunciation;
        changed = true;
      }
      if (secrets != null && secrets.hasGemini && !_geminiVerifiedOk) {
        _geminiVerifiedOk = true;
        _geminiEditingKey = false;
        _geminiStatusMsg = secrets.hasProxy
            ? 'Connected'
            : 'Connected (${secrets.maskedGeminiKey})';
        changed = true;
      }
      if (secrets != null && secrets.hasElevenLabs && !_voiceVerifiedOk) {
        _voiceVerifiedOk = true;
        _voiceEditingKey = false;
        _voiceStatusMsg = secrets.hasProxy
            ? 'Connected'
            : 'Connected (${secrets.maskedElevenLabsKey})';
        changed = true;
      }
      if (changed) setState(() {});
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      context.read<SettingsProvider>().refreshCalendarAccess();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pageController.dispose();
    _nameCtrl.dispose();
    _pronCtrl.dispose();
    _geminiKeyCtrl.dispose();
    _voiceKeyCtrl.dispose();
    super.dispose();
  }

  void _nextPage({
    required int totalPages,
    required bool skipAiStep,
  }) {
    final isAiStep = !skipAiStep && _pageIndex == 2;
    if (_pageIndex == 1 && SettingsProvider.validateName(_nameCtrl.text) != null) {
      return;
    }
    if (isAiStep && !_geminiVerifiedOk) {
      return;
    }
    if (_pageIndex < totalPages - 1) {
      FocusScope.of(context).unfocus();
      _pageController.nextPage(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    } else {
      _finish();
    }
  }

  Future<void> _finish() async {
    final name = _nameCtrl.text.trim();
    final pron = _pronCtrl.text.trim();
    await context.read<SettingsProvider>().completeOnboarding(
          name: name,
          pronunciation: pron,
        );
  }

  Future<void> _handleCalendarAllow() async {
    if (_calendarBusy) return;
    final settings = context.read<SettingsProvider>();
    setState(() {
      _calendarBusy = true;
      _calendarFeedback = null;
    });
    final res = await settings.requestCalendarAccessWithStatus();
    if (!mounted) return;
    setState(() {
      _calendarBusy = false;
    });
    if (res == CalendarPermResult.granted) {
      setState(() {
        _calendarFeedbackIsError = false;
        _calendarFeedback =
            'Calendar connected (${settings.syncedCalendarsCount} synced)';
      });
    } else if (res == CalendarPermResult.permanentlyDenied) {
      setState(() {
        _calendarFeedbackIsError = true;
        _calendarFeedback =
            'Calendar permission is turned off in Android Settings.';
      });
      await showDialog<void>(
        context: context,
        builder: (dCtx) => AlertDialog(
          title: const Text('Calendar permission needed'),
          content: const Text(
            'Android has blocked the Calendar prompt for Iky. Open App Settings -> Permissions -> Calendar and choose Allow.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dCtx),
              child: const Text('Not now'),
            ),
            ElevatedButton(
              onPressed: () async {
                Navigator.pop(dCtx);
                await settings.openPhoneAppSettings();
              },
              child: const Text('Open Settings'),
            ),
          ],
        ),
      );
    } else {
      setState(() {
        _calendarFeedbackIsError = true;
        _calendarFeedback = 'Calendar access denied — tap Allow again anytime.';
      });
    }
  }

  Future<void> _handleGoogleCalendar() async {
    if (_googleCalendarBusy) return;
    final settings = context.read<SettingsProvider>();
    setState(() {
      _googleCalendarBusy = true;
      _calendarFeedback = null;
      _calendarFeedbackIsError = false;
    });
    final res = await settings.enableGoogleCalendarRest();
    if (!mounted) return;
    setState(() {
      _googleCalendarBusy = false;
      _calendarFeedbackIsError = !res.ok;
      _calendarFeedback = res.message;
    });
  }

  Future<void> _openGoogleAiStudio() async {
    final uri = Uri.parse('https://aistudio.google.com/apikey');
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  void _onGeminiInputChanged(String raw) {
    final cleaned = SecretStoreService.cleanSecretInput(raw);
    String? warn;
    if (cleaned.isNotEmpty &&
        !GeminiAgentService.isLikelyGeminiKeyFormat(cleaned)) {
      warn =
          "Keys usually start with AIza or AQ. — double-check it, or tap Verify anyway.";
    }
    setState(() {
      _geminiVerifiedOk = false;
      _geminiStatusMsg = null;
      _geminiFormatWarning = warn;
    });
  }

  Future<void> _pasteGeminiKey() async {
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    final cleaned = SecretStoreService.cleanSecretInput(clip?.text ?? '');
    if (!mounted || cleaned.isEmpty) return;
    _geminiKeyCtrl.text = cleaned;
    _onGeminiInputChanged(cleaned);
  }

  Future<void> _verifyGeminiKey() async {
    if (_verifyingGemini) return;
    FocusScope.of(context).unfocus();
    final cleaned = SecretStoreService.cleanSecretInput(_geminiKeyCtrl.text);
    if (cleaned != _geminiKeyCtrl.text) {
      _geminiKeyCtrl.text = cleaned;
    }
    setState(() {
      _verifyingGemini = true;
      _geminiStatusMsg = null;
    });
    final agent = context.read<GeminiAgentService?>();
    final ApiKeyVerifyResult res;
    if (agent != null) {
      res = await agent.verifyAndSaveApiKey(cleaned);
    } else {
      res = const ApiKeyVerifyResult(
        ok: false,
        message: 'Could not verify right now. Please restart and try again.',
      );
    }
    if (!mounted) return;
    setState(() {
      _verifyingGemini = false;
      _geminiVerifiedOk = res.ok;
      if (res.ok) _geminiEditingKey = false;
      _geminiStatusMsg = res.message;
    });
  }

  Future<void> _openElevenLabs() async {
    final uri = Uri.parse('https://elevenlabs.io');
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _pasteVoiceKey() async {
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    final cleaned = SecretStoreService.cleanSecretInput(clip?.text ?? '');
    if (!mounted || cleaned.isEmpty) return;
    _voiceKeyCtrl.text = cleaned;
    setState(() {
      _voiceVerifiedOk = false;
      _voiceStatusMsg = null;
    });
  }

  Future<void> _verifyVoiceKey() async {
    if (_verifyingVoice) return;
    FocusScope.of(context).unfocus();
    final cleaned = SecretStoreService.cleanSecretInput(_voiceKeyCtrl.text);
    if (cleaned != _voiceKeyCtrl.text) {
      _voiceKeyCtrl.text = cleaned;
    }
    setState(() {
      _verifyingVoice = true;
      _voiceStatusMsg = null;
    });
    final res = await context.read<VoiceService>().verifyAndSaveApiKey(cleaned);
    if (!mounted) return;
    setState(() {
      _verifyingVoice = false;
      _voiceVerifiedOk = res.ok;
      if (res.ok) _voiceEditingKey = false;
      _voiceStatusMsg = res.message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final settings = context.watch<SettingsProvider>();
    final localNotif = context.watch<LocalNotificationService?>();
    final voiceService = context.watch<VoiceService>();
    final secrets = context.watch<SecretStoreService?>();
    final skipAiStep = !_isReplay && (secrets?.isDevBuildWithGeminiKey ?? false);
    final skipVoiceKeyUi =
        !_isReplay && (secrets?.isDevBuildWithElevenLabsKey ?? false);
    final totalPages = skipAiStep ? 7 : 8;
    final cleanName = SettingsProvider.normalizeDisplayName(_nameCtrl.text);
    final cleanPron = _pronCtrl.text.trim();
    final spokenName = cleanPron.isNotEmpty ? cleanPron : cleanName;
    final nameError = SettingsProvider.validateName(_nameCtrl.text);
    final isNameStep = _pageIndex == 1;
    final isAiStep = !skipAiStep && _pageIndex == 2;
    final aiConnected = _geminiVerifiedOk || (secrets?.hasGemini ?? false);
    final voiceConnected = _voiceVerifiedOk || voiceService.hasVoiceKey;
    final continueDisabled =
        (isNameStep && nameError != null) || (isAiStep && !aiConnected);
    final showSkip =
        _pageIndex >= (skipAiStep ? 2 : 3) && _pageIndex < totalPages - 1;

    return PopScope(
      canPop: _pageIndex == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _pageIndex > 0) {
          _pageController.previousPage(
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
          );
        }
      },
      child: Scaffold(
        backgroundColor: pal.bg,
      body: SafeArea(
        child: Column(
          children: [
            // Progress bar & Skip button
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 14, 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: List.generate(totalPages, (idx) {
                      final active = idx == _pageIndex;
                      final done = idx < _pageIndex;
                      return AnimatedContainer(
                        duration: const Duration(milliseconds: 240),
                        margin: const EdgeInsets.only(right: 6),
                        width: active ? 24 : 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: active
                              ? pal.pillBg
                              : (done ? AppColors.pastelTeal : pal.border),
                          borderRadius: BorderRadius.circular(10),
                        ),
                      );
                    }),
                  ),
                  if (showSkip)
                    TextButton(
                      onPressed: _finish,
                      child: Text(
                        'Skip',
                        style: TextStyle(
                          color: pal.textSecondary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    )
                  else
                    const SizedBox(width: 48, height: 36),
                ],
              ),
            ),

            Expanded(
              child: PageView(
                controller: _pageController,
                physics: continueDisabled
                    ? const NeverScrollableScrollPhysics()
                    : null,
                onPageChanged: (i) => setState(() => _pageIndex = i),
                children: [
                  // 1. Welcome
                  _wrap(
                    child: Center(
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const IkyLogo(size: 58)
                                .animate()
                                .scale(
                                  begin: const Offset(0.86, 0.86),
                                  duration: 360.ms,
                                  curve: Curves.easeOutCubic,
                                )
                                .fadeIn(duration: 260.ms),
                            const SizedBox(height: 22),
                            Text(
                              'Meet Iky',
                              style: TextStyle(
                                fontSize: 32,
                                fontWeight: FontWeight.w700,
                                color: pal.textPrimary,
                                letterSpacing: -0.6,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              'Your calm, sharp personal assistant — for briefings, tasks, spoken reminders, email, and your daily calendar.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 15.5,
                                color: pal.textSecondary,
                                height: 1.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                  // 2. Your Name (required, starts empty, with optional pronunciation)
                  _wrap(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 28),
                          Text(
                            'What should I call you?',
                            style: TextStyle(
                              fontSize: 28,
                              fontWeight: FontWeight.w700,
                              color: pal.textPrimary,
                              letterSpacing: -0.5,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'Used across your greetings, briefings, and spoken reminders.',
                            style: TextStyle(
                              fontSize: 14.5,
                              color: pal.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 22),
                          TextField(
                            controller: _nameCtrl,
                            textCapitalization: TextCapitalization.words,
                            maxLength: 24,
                            onChanged: (_) => setState(() {}),
                            decoration: InputDecoration(
                              labelText: 'Your name',
                              hintText: 'Enter your name',
                              errorText: _nameCtrl.text.isNotEmpty
                                  ? nameError
                                  : null,
                              errorMaxLines: 2,
                              prefixIcon:
                                  const Icon(Icons.person_outline_rounded),
                              suffixIcon: _nameCtrl.text.isNotEmpty
                                  ? IconButton(
                                      tooltip: 'Clear name',
                                      icon: const Icon(Icons.close_rounded),
                                      onPressed: () {
                                        _nameCtrl.clear();
                                        setState(() {});
                                      },
                                    )
                                  : null,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Text(
                                  'Pronunciation (optional)',
                                  maxLines: 2,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: pal.textPrimary,
                                  ),
                                ),
                              ),
                              TextButton.icon(
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8),
                                ),
                                onPressed: spokenName.isEmpty
                                    ? null
                                    : () async {
                                        if (!voiceService.hasVoiceKey) {
                                          await showVoiceKeySetupSheet(
                                            context,
                                            spokenName: spokenName,
                                          );
                                          return;
                                        }
                                        voiceService.speak(
                                          "Hello $spokenName, I'm Iky.",
                                          isPreview: true,
                                        );
                                      },
                                icon: const Icon(Icons.volume_up_outlined,
                                    size: 18),
                                label: const Text('Hear it'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          TextField(
                            controller: _pronCtrl,
                            maxLength: 36,
                            onChanged: (_) => setState(() {}),
                            decoration: const InputDecoration(
                              hintText: 'e.g. Sah-koo-tah',
                              prefixIcon:
                                  Icon(Icons.record_voice_over_outlined),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  // 3. Connect your AI (skipped cleanly on first-run dev builds with baked key)
                  if (!skipAiStep)
                  _wrap(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 8),
                          Text(
                            'Connect your AI',
                            style: TextStyle(
                              fontSize: 27,
                              fontWeight: FontWeight.w700,
                              color: pal.textPrimary,
                              letterSpacing: -0.4,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Iky uses Google Gemini with your own free API key.',
                            style: TextStyle(
                              fontSize: 14.5,
                              color: pal.textSecondary,
                              height: 1.45,
                            ),
                          ),
                          const SizedBox(height: 16),
                          if (aiConnected && !_geminiEditingKey) ...[
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: pal.tealTint,
                                borderRadius: BorderRadius.circular(18),
                                border:
                                    Border.all(color: AppColors.pastelTeal),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      const Icon(Icons.check_circle_rounded,
                                          color: AppColors.statusActive,
                                          size: 20),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          'Connected',
                                          style: TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w700,
                                            color: pal.textPrimary,
                                          ),
                                        ),
                                      ),
                                      OutlinedButton(
                                        onPressed: () => setState(() {
                                          _geminiEditingKey = true;
                                        }),
                                        child: const Text('Change'),
                                      ),
                                    ],
                                  ),
                                  if (secrets != null &&
                                      !secrets.hasProxy &&
                                      secrets.maskedGeminiKey.isNotEmpty) ...[
                                    const SizedBox(height: 6),
                                    Text(
                                      'Key: ${secrets.maskedGeminiKey}',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        color: pal.textSecondary,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ] else ...[
                            Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: pal.yellowTint,
                                borderRadius: BorderRadius.circular(18),
                                border: Border.all(color: pal.border),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '1. Sign in to Google AI Studio\n2. Tap Create API key\n3. Copy the key and paste it below',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      color: pal.textPrimary,
                                      height: 1.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  SizedBox(
                                    width: double.infinity,
                                    child: OutlinedButton.icon(
                                      onPressed: _openGoogleAiStudio,
                                      icon: const Icon(
                                        Icons.open_in_new_rounded,
                                        size: 16,
                                      ),
                                      label:
                                          const Text('Open Google AI Studio'),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 14),
                            TextField(
                              controller: _geminiKeyCtrl,
                              obscureText: _hideGeminiKey,
                              onChanged: _onGeminiInputChanged,
                              autocorrect: false,
                              enableSuggestions: false,
                              decoration: InputDecoration(
                                labelText: 'Gemini API key',
                                hintText: 'AIza... or AQ....',
                                prefixIcon: const Icon(Icons.key_rounded),
                                suffixIcon: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    TextButton(
                                      onPressed: _pasteGeminiKey,
                                      child: const Text('Paste'),
                                    ),
                                    IconButton(
                                      tooltip: _hideGeminiKey ? 'Show' : 'Hide',
                                      icon: Icon(
                                        _hideGeminiKey
                                            ? Icons.visibility_outlined
                                            : Icons.visibility_off_outlined,
                                      ),
                                      onPressed: () => setState(() {
                                        _hideGeminiKey = !_hideGeminiKey;
                                      }),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            if (_geminiFormatWarning != null) ...[
                              const SizedBox(height: 8),
                              Text(
                                _geminiFormatWarning!,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: pal.textSecondary,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                            const SizedBox(height: 12),
                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton.icon(
                                onPressed:
                                    _verifyingGemini ? null : _verifyGeminiKey,
                                icon: _verifyingGemini
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 2),
                                      )
                                    : Icon(
                                        _geminiVerifiedOk
                                            ? Icons.check_circle_rounded
                                            : Icons.verified_outlined,
                                        size: 18,
                                      ),
                                label: Text(
                                  _verifyingGemini ? 'Verifying...' : 'Verify',
                                ),
                              ),
                            ),
                            if (_geminiStatusMsg != null) ...[
                              const SizedBox(height: 12),
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: _geminiVerifiedOk
                                      ? pal.tealTint
                                      : pal.coralTint,
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: Text(
                                  _geminiStatusMsg!,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: pal.textPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ],
                          const SizedBox(height: 14),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.lock_outline_rounded,
                                  size: 16, color: pal.textSecondary),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Your key stays on this phone. Requests go straight from your phone to Google.',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: pal.textSecondary,
                                    height: 1.4,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),

                  // 4. Calendar (Phone's synced Google Calendar)
                  _wrap(
                    child: Center(
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: pal.tealTint,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.calendar_month_rounded,
                            size: 36,
                            color: pal.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 22),
                        Text(
                          'See your day at a glance',
                          style: TextStyle(
                            fontSize: 27,
                            fontWeight: FontWeight.w700,
                            color: pal.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          "Iky reads events directly from the Google Calendar already synced to your phone — no extra logins needed.",
                          style: TextStyle(
                            fontSize: 14.5,
                            color: pal.textSecondary,
                            height: 1.5,
                          ),
                        ),
                        const SizedBox(height: 22),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: _calendarBusy ? null : _handleCalendarAllow,
                            style: settings.calendarConnected
                                ? OutlinedButton.styleFrom(
                                    backgroundColor: pal.tealTint,
                                    side: const BorderSide(
                                        color: AppColors.pastelTeal),
                                  )
                                : null,
                            icon: _calendarBusy
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2),
                                  )
                                : Icon(
                                    settings.calendarDeviceGranted
                                        ? Icons.check_circle_rounded
                                        : Icons.calendar_today_rounded,
                                    color: settings.calendarDeviceGranted
                                        ? AppColors.statusActive
                                        : pal.textPrimary,
                                  ),
                            label: Text(
                              _calendarBusy
                                  ? 'Requesting permission...'
                                  : settings.calendarDeviceGranted
                                      ? 'Calendar Connected (${settings.syncedCalendarsCount} synced) ✓'
                                      : settings.calendarPermanentlyDenied
                                          ? 'Open Calendar Settings'
                                          : 'Allow Calendar Access',
                            ),
                          ),
                        ),
                        if (settings.hasGoogleClientId) ...[
                          const SizedBox(height: 10),
                          SizedBox(
                            width: double.infinity,
                            child: TextButton.icon(
                              onPressed: _googleCalendarBusy
                                  ? null
                                  : _handleGoogleCalendar,
                              icon: _googleCalendarBusy
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2),
                                    )
                                  : Icon(
                                      settings.googleCalendarConnected
                                          ? Icons.check_circle_rounded
                                          : Icons.g_mobiledata_rounded,
                                      color: settings.googleCalendarConnected
                                          ? AppColors.statusActive
                                          : pal.textPrimary,
                                    ),
                              label: Text(
                                settings.googleCalendarConnected
                                    ? 'Google Calendar Connected ✓'
                                    : 'Use my Google Calendar',
                              ),
                            ),
                          ),
                        ],
                        if (_calendarFeedback != null) ...[
                          const SizedBox(height: 10),
                          Text(
                            _calendarFeedback!,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: _calendarFeedbackIsError
                                  ? AppColors.danger
                                  : (settings.calendarConnected
                                      ? AppColors.statusActive
                                      : pal.textSecondary),
                            ),
                          ),
                        ],
                      ],
                        ),
                      ),
                    ),
                  ),

                  // 5. Link your email (optional)
                  _wrap(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 8),
                          Text(
                            'Link your email (optional)',
                            style: TextStyle(
                              fontSize: 27,
                              fontWeight: FontWeight.w700,
                              color: pal.textPrimary,
                              letterSpacing: -0.4,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Let Iky summarize unread mail and draft replies for you. Skip anytime and link later.',
                            style: TextStyle(
                              fontSize: 14,
                              color: pal.textSecondary,
                              height: 1.45,
                            ),
                          ),
                          const SizedBox(height: 16),
                          const EmailSetupCard(),
                        ],
                      ),
                    ),
                  ),

                  // 6. Voice (optional)
                  _wrap(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 8),
                          Text(
                            skipVoiceKeyUi
                                ? "Choose Iky's voice"
                                : 'Give Iky a voice (optional)',
                            style: TextStyle(
                              fontSize: 27,
                              fontWeight: FontWeight.w700,
                              color: pal.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            skipVoiceKeyUi
                                ? 'Pick the voice Iky uses on this device. You can change it anytime in Settings.'
                                : 'Voices come from ElevenLabs and use your own free ElevenLabs API key. Skip to use Iky in text-only mode.',
                            style: TextStyle(
                              fontSize: 14,
                              color: pal.textSecondary,
                              height: 1.45,
                            ),
                          ),
                          if (!skipVoiceKeyUi) ...[
                          const SizedBox(height: 14),
                          if (voiceConnected && !_voiceEditingKey) ...[
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: pal.tealTint,
                                borderRadius: BorderRadius.circular(18),
                                border:
                                    Border.all(color: AppColors.pastelTeal),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      const Icon(Icons.check_circle_rounded,
                                          color: AppColors.statusActive,
                                          size: 20),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          'Connected',
                                          style: TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w700,
                                            color: pal.textPrimary,
                                          ),
                                        ),
                                      ),
                                      OutlinedButton(
                                        onPressed: () => setState(() {
                                          _voiceEditingKey = true;
                                        }),
                                        child: const Text('Change'),
                                      ),
                                    ],
                                  ),
                                  if (secrets != null &&
                                      !secrets.hasProxy &&
                                      secrets.maskedElevenLabsKey.isNotEmpty) ...[
                                    const SizedBox(height: 6),
                                    Text(
                                      'Key: ${secrets.maskedElevenLabsKey}',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        color: pal.textSecondary,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ] else ...[
                            Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: pal.yellowTint,
                                borderRadius: BorderRadius.circular(18),
                                border: Border.all(color: pal.border),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '1. Sign in at elevenlabs.io\n2. Open Profile -> API keys and create a key with Text to Speech permission\n3. Copy and paste it below',
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: pal.textPrimary,
                                      height: 1.45,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  SizedBox(
                                    width: double.infinity,
                                    child: OutlinedButton.icon(
                                      onPressed: _openElevenLabs,
                                      icon: const Icon(
                                          Icons.open_in_new_rounded,
                                          size: 16),
                                      label: const Text('Open ElevenLabs'),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _voiceKeyCtrl,
                              obscureText: _hideVoiceKey,
                              autocorrect: false,
                              enableSuggestions: false,
                              onChanged: (_) => setState(() {
                                _voiceVerifiedOk = false;
                                _voiceStatusMsg = null;
                              }),
                              decoration: InputDecoration(
                                labelText: 'ElevenLabs API key (optional)',
                                hintText: 'sk_...',
                                prefixIcon:
                                    const Icon(Icons.graphic_eq_rounded),
                                suffixIcon: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    TextButton(
                                      onPressed: _pasteVoiceKey,
                                      child: const Text('Paste'),
                                    ),
                                    IconButton(
                                      tooltip: _hideVoiceKey ? 'Show' : 'Hide',
                                      icon: Icon(
                                        _hideVoiceKey
                                            ? Icons.visibility_outlined
                                            : Icons.visibility_off_outlined,
                                      ),
                                      onPressed: () => setState(() {
                                        _hideVoiceKey = !_hideVoiceKey;
                                      }),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: ElevatedButton.icon(
                                    onPressed: _verifyingVoice
                                        ? null
                                        : _verifyVoiceKey,
                                    icon: _verifyingVoice
                                        ? const SizedBox(
                                            width: 16,
                                            height: 16,
                                            child: CircularProgressIndicator(
                                                strokeWidth: 2),
                                          )
                                        : Icon(
                                            _voiceVerifiedOk
                                                ? Icons.check_circle_rounded
                                                : Icons.verified_outlined,
                                            size: 18,
                                          ),
                                    label: Text(_verifyingVoice
                                        ? 'Verifying...'
                                        : 'Verify'),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                TextButton(
                                  onPressed: () => _nextPage(
                                    totalPages: totalPages,
                                    skipAiStep: skipAiStep,
                                  ),
                                  child: const Text('Skip for now'),
                                ),
                              ],
                            ),
                            if (_voiceStatusMsg != null) ...[
                              const SizedBox(height: 10),
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(11),
                                decoration: BoxDecoration(
                                  color: _voiceVerifiedOk
                                      ? pal.tealTint
                                      : pal.coralTint,
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: Text(
                                  _voiceStatusMsg!,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: pal.textPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ],
                          ],
                          const SizedBox(height: 14),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                'Choose a voice',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: pal.textPrimary,
                                ),
                              ),
                              if (!voiceService.hasVoiceKey)
                                const NeedsKeyChip(),
                            ],
                          ),
                          const SizedBox(height: 10),
                          ...VoiceService.curatedVoices.map((v) {
                            final selected = voiceService.selectedVoiceId == v.id;
                            return Container(
                              margin: const EdgeInsets.only(bottom: 8),
                              decoration: BoxDecoration(
                                color: selected ? pal.tealTint : pal.card,
                                borderRadius: BorderRadius.circular(18),
                                border: Border.all(
                                  color: selected
                                      ? AppColors.pastelTeal
                                      : pal.border,
                                  width: selected ? 1.5 : 1,
                                ),
                              ),
                              child: Pressable(
                                onTap: () async {
                                  await voiceService.selectVoice(v.id);
                                  if (!voiceService.hasVoiceKey &&
                                      context.mounted) {
                                    final ok = await showVoiceKeySetupSheet(
                                      context,
                                      spokenName: spokenName,
                                    );
                                    if (ok && mounted) {
                                      setState(() {
                                        _voiceVerifiedOk = true;
                                        _voiceStatusMsg = 'Voice connected';
                                      });
                                    }
                                  }
                                },
                                borderRadius: BorderRadius.circular(18),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 16, vertical: 12),
                                  child: Row(
                                    children: [
                                      Icon(
                                        selected
                                            ? Icons
                                                .radio_button_checked_rounded
                                            : Icons
                                                .radio_button_off_rounded,
                                        color: selected
                                            ? AppColors.statusActive
                                            : pal.textTertiary,
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              v.name,
                                              style: TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w700,
                                                color: pal.textPrimary,
                                              ),
                                            ),
                                            Text(
                                              v.description,
                                              style: TextStyle(
                                                fontSize: 12.5,
                                                color: pal.textSecondary,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          }),
                          const SizedBox(height: 6),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              onPressed: () async {
                                if (!voiceService.hasVoiceKey) {
                                  final ok = await showVoiceKeySetupSheet(
                                    context,
                                    spokenName: spokenName,
                                  );
                                  if (ok && mounted) {
                                    setState(() {
                                      _voiceVerifiedOk = true;
                                      _voiceStatusMsg = 'Voice connected';
                                    });
                                  }
                                  return;
                                }
                                if (voiceService.isSpeaking) {
                                  voiceService.stopSpeaking();
                                  return;
                                }
                                final speechLine = spokenName.isNotEmpty
                                    ? "Hello $spokenName, I'm Iky. Ready whenever you are."
                                    : "Hello, I'm Iky. Ready whenever you are.";
                                voiceService.speak(speechLine,
                                    isPreview: true);
                              },
                              icon: Icon(voiceService.isSpeaking
                                  ? Icons.stop_rounded
                                  : Icons.play_arrow_rounded),
                              label: Text(voiceService.isSpeaking
                                  ? 'Stop Preview'
                                  : (cleanName.isNotEmpty
                                      ? 'Preview "Hello $cleanName, I\'m Iky."'
                                      : 'Preview "Hello, I\'m Iky."')),
                            ),
                          ),
                          if (voiceService.unavailableMessage != null) ...[
                            const SizedBox(height: 8),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(11),
                              decoration: BoxDecoration(
                                color: pal.yellowTint,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: pal.border),
                              ),
                              child: Text(
                                voiceService.unavailableMessage!,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: pal.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),

                  // 7. Permissions + Optional App Lock
                  _wrap(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 8),
                          Text(
                            'Permissions',
                            style: TextStyle(
                              fontSize: 27,
                              fontWeight: FontWeight.w700,
                              color: pal.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Allow these so Iky can speak reminders when the screen is off and hear your voice.',
                            style: TextStyle(
                              fontSize: 14,
                              color: pal.textSecondary,
                              height: 1.4,
                            ),
                          ),
                          const SizedBox(height: 14),
                          _permRow(
                            pal,
                            'Notifications',
                            'Show reminders & morning alerts',
                            localNotif?.notificationsGranted ?? false,
                            () => localNotif?.requestSinglePermission(
                                Permission.notification),
                          ),
                          _permRow(
                            pal,
                            'Exact Reminders',
                            'Fire spoken alerts right on the minute',
                            localNotif?.exactAlarmsGranted ?? false,
                            () => localNotif?.requestSinglePermission(
                                Permission.scheduleExactAlarm),
                          ),
                          _permRow(
                            pal,
                            'Microphone',
                            'Talk to Iky hands-free',
                            localNotif?.microphoneGranted ?? false,
                            () => localNotif?.requestSinglePermission(
                                Permission.microphone),
                          ),
                          _permRow(
                            pal,
                            'Calendar',
                            'Read your synced events',
                            settings.calendarConnected,
                            _handleCalendarAllow,
                          ),
                          _permRow(
                            pal,
                            'Unrestricted Battery',
                            'Keep spoken alarms reliable while closed',
                            localNotif?.batteryOptIgnored ?? false,
                            () => localNotif?.requestSinglePermission(
                                Permission.ignoreBatteryOptimizations),
                          ),
                          const SizedBox(height: 10),
                          Material(
                            color: pal.card,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(18),
                              side: BorderSide(color: pal.border),
                            ),
                            child: SwitchListTile(
                              title: Text(
                                'Lock Iky with fingerprint / PIN',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: pal.textPrimary,
                                ),
                              ),
                              value: settings.appLockEnabled,
                              onChanged: (v) => settings.toggleAppLock(v),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  // 8. Done
                  _wrap(
                    child: Center(
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(20),
                              decoration: BoxDecoration(
                                color: pal.tealTint,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.check_rounded,
                                size: 46,
                                color: AppColors.statusActive,
                              ),
                            ),
                            const SizedBox(height: 24),
                            Text(
                              cleanName.isNotEmpty
                                  ? "You're all set, $cleanName"
                                  : "You're all set",
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 28,
                                fontWeight: FontWeight.w700,
                                color: pal.textPrimary,
                                letterSpacing: -0.5,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'Everything is saved safely on this phone. You can adjust any connection or permission anytime in Settings.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 14.5,
                                color: pal.textSecondary,
                                height: 1.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 22),
              child: Pressable(
                onTap: continueDisabled
                    ? null
                    : () {
                        HapticFeedback.lightImpact();
                        _nextPage(
                          totalPages: totalPages,
                          skipAiStep: skipAiStep,
                        );
                      },
                borderRadius: BorderRadius.circular(30),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  decoration: BoxDecoration(
                    color: continueDisabled
                        ? pal.cardSubtle
                        : pal.pillBg,
                    borderRadius: BorderRadius.circular(30),
                  ),
                  child: Center(
                    child: Text(
                      _pageIndex < totalPages - 1 ? 'Continue' : 'Start Using Iky',
                      style: TextStyle(
                        color: continueDisabled
                            ? pal.textTertiary
                            : pal.pillFg,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
    );
  }

  Widget _wrap({required Widget child}) =>
      Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: child);

  Widget _permRow(
    IkyPalette pal,
    String title,
    String sub,
    bool granted,
    VoidCallback onTap,
  ) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: granted ? pal.tealTint : pal.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: pal.border),
      ),
      child: Row(
        children: [
          Icon(
            granted ? Icons.check_circle_rounded : Icons.circle_outlined,
            color: granted ? AppColors.statusActive : pal.textTertiary,
            size: 20,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: TextStyle(
                        fontWeight: FontWeight.w600, color: pal.textPrimary)),
                Text(sub,
                    style:
                        TextStyle(fontSize: 12, color: pal.textSecondary)),
              ],
            ),
          ),
          if (!granted)
            TextButton(
              onPressed: onTap,
              child: const Text('Allow'),
            ),
        ],
      ),
    );
  }
}
