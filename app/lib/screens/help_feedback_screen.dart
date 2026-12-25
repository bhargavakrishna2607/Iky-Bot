import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/settings_provider.dart';
import '../services/app_updater_service.dart';
import '../services/feedback_service.dart';
import '../services/secret_store_service.dart';
import '../services/wake_word_service.dart';
import '../theme/app_colors.dart';
import '../widgets/iky_motion.dart';
import 'settings_sub_screens.dart';

class HelpFeedbackScreen extends StatefulWidget {
  final FeedbackType initialType;
  final String? reportedReplyText;
  final bool fromCrashPrompt;

  const HelpFeedbackScreen({
    super.key,
    this.initialType = FeedbackType.bug,
    this.reportedReplyText,
    this.fromCrashPrompt = false,
  });

  @override
  State<HelpFeedbackScreen> createState() => _HelpFeedbackScreenState();
}

class _HelpFeedbackScreenState extends State<HelpFeedbackScreen> {
  final TextEditingController _msgCtrl = TextEditingController();
  late FeedbackType _selectedType;
  bool _includeAppInfo = true;
  bool _includeReportedReply = false;
  bool _sending = false;
  bool _lastSubmitFailed = false;
  String? _sentRefId;
  String? _validationError;
  PickedScreenshot? _screenshot;
  Map<String, dynamic>? _diagnostics;
  List<FeedbackReportSummary> _myReports = const [];

  @override
  void initState() {
    super.initState();
    _selectedType =
        widget.fromCrashPrompt ? FeedbackType.bug : widget.initialType;
    if (widget.fromCrashPrompt) {
      _msgCtrl.text = 'Iky closed unexpectedly.';
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadInitialData();
    });
  }

  @override
  void dispose() {
    _msgCtrl.dispose();
    super.dispose();
  }

  FeedbackService _service(BuildContext context) {
    return context.read<FeedbackService?>() ?? FeedbackService();
  }

  Future<void> _loadInitialData() async {
    if (!mounted) return;
    final svc = _service(context);
    final updater = context.read<AppUpdaterService?>();
    final secrets = context.read<SecretStoreService?>();
    final settings = context.read<SettingsProvider>();
    final wake = context.read<WakeWordService?>();
    final diag = await svc.buildDiagnosticsPayload(
      updater: updater,
      secrets: secrets,
      emailConnected: settings.emailConnected,
      wakeWordOn: wake?.enabled ?? false,
      userNameToScrub: settings.userName,
      userPronunciationToScrub: settings.userPronunciation,
    );
    await svc.retryPendingQueue();
    final reports = await svc.getMyReports();
    if (!mounted) return;
    setState(() {
      _diagnostics = diag;
      _myReports = reports;
    });
  }

  Future<void> _pickScreenshot() async {
    final svc = _service(context);
    final picked = await svc.pickScreenshotCompressed();
    if (!mounted) return;
    if (picked == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No screenshot selected.')),
      );
      return;
    }
    setState(() => _screenshot = picked);
  }

  void _showAppInfoSheet(BuildContext context, IkyPalette pal) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: pal.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 18, 22, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'What app info includes',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: pal.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              _infoLine(
                pal,
                Icons.check_circle_outline_rounded,
                AppColors.statusActive,
                'Included: app version, phone model, Android version, reply speed, and permission status.',
              ),
              const SizedBox(height: 10),
              _infoLine(
                pal,
                Icons.shield_outlined,
                pal.textSecondary,
                'Never included: your chats, tasks, reminders, emails, contacts, API keys, name, or phone number.',
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _infoLine(
    IkyPalette pal,
    IconData icon,
    Color iconColor,
    String text,
  ) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 19, color: iconColor),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 13.5,
              height: 1.4,
              color: pal.textPrimary,
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _submit({bool preferShareSheet = false}) async {
    if (_sending) return;
    final trimmed = _msgCtrl.text.trim();
    if (!preferShareSheet && trimmed.length < FeedbackService.minMessageChars) {
      setState(() {
        _validationError =
            'Please write at least ${FeedbackService.minMessageChars} characters.';
      });
      return;
    }

    setState(() {
      _sending = true;
      _validationError = null;
    });

    final svc = _service(context);
    final settings = context.read<SettingsProvider>();
    if (_includeAppInfo && _diagnostics == null) {
      await _loadInitialData();
    }

    final res = await svc.submitFeedback(
      type: _selectedType,
      message: trimmed,
      includeDiagnostics: _includeAppInfo,
      diagnostics: _diagnostics,
      includeReportedReply: _includeReportedReply,
      reportedReplyText: widget.reportedReplyText,
      screenshot: _screenshot,
      userNameToScrub: settings.userName,
      preferShareSheet: preferShareSheet,
    );

    if (widget.fromCrashPrompt && (res.sentDirectly || res.queuedOffline)) {
      await CrashReportStore.instance.clearPending();
    }

    final reports = await svc.getMyReports();
    if (!mounted) return;
    setState(() {
      _sending = false;
      _myReports = reports;
      if (res.sentDirectly) {
        _sentRefId = res.referenceId;
        _lastSubmitFailed = false;
      } else if (!preferShareSheet) {
        _lastSubmitFailed = true;
      }
    });

    if (!res.sentDirectly) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(res.message),
          duration: const Duration(seconds: 4),
        ),
      );
    }
  }

  Future<void> _retryQueue() async {
    final svc = _service(context);
    final sent = await svc.retryPendingQueue();
    final reports = await svc.getMyReports();
    if (!mounted) return;
    setState(() {
      _myReports = reports;
      if (sent > 0) _lastSubmitFailed = false;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          sent > 0
              ? 'Sent $sent queued report(s).'
              : 'Still offline — we will keep trying.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final trimmedLen = _msgCtrl.text.trim().length;

    return Scaffold(
      backgroundColor: pal.bg,
      body: CustomScrollView(
        key: const PageStorageKey<String>('settings_help_feedback_scroll'),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: [
          ikyLargeSliverAppBar(pal: pal, title: 'Help & feedback'),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                if (_sentRefId != null)
                  _buildSuccessCard(pal, _sentRefId!)
                else ...[
                  settingsCard(
                    pal,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'What happened?',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: pal.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final t in FeedbackType.values)
                              ChoiceChip(
                                label: Text(t.label),
                                selected: _selectedType == t,
                                selectedColor: pal.pillBg,
                                labelStyle: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: _selectedType == t
                                      ? pal.pillFg
                                      : pal.textPrimary,
                                ),
                                onSelected: (_) =>
                                    setState(() => _selectedType = t),
                              ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: _msgCtrl,
                          minLines: 4,
                          maxLines: 7,
                          maxLength: 2000,
                          onChanged: (_) {
                            if (_validationError != null &&
                                _msgCtrl.text.trim().length >=
                                    FeedbackService.minMessageChars) {
                              setState(() => _validationError = null);
                            } else {
                              setState(() {});
                            }
                          },
                          decoration: InputDecoration(
                            hintText:
                                'Tell us what went wrong or what would make Iky better…',
                            errorText: _validationError,
                            helperText: trimmedLen <
                                    FeedbackService.minMessageChars
                                ? 'Minimum ${FeedbackService.minMessageChars} characters'
                                : null,
                            filled: true,
                            fillColor: pal.cardSubtle,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                              borderSide: BorderSide(color: pal.border),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                              borderSide: BorderSide(color: pal.border),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: _pickScreenshot,
                                icon: const Icon(
                                  Icons.add_photo_alternate_outlined,
                                  size: 18,
                                ),
                                label: Text(
                                  _screenshot == null
                                      ? 'Add screenshot (optional)'
                                      : 'Change screenshot',
                                ),
                              ),
                            ),
                            if (_screenshot != null) ...[
                              const SizedBox(width: 8),
                              IconButton(
                                tooltip: 'Remove screenshot',
                                onPressed: () =>
                                    setState(() => _screenshot = null),
                                icon: const Icon(Icons.close_rounded),
                              ),
                            ],
                          ],
                        ),
                        if (_screenshot != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                              '${_screenshot!.name} (${(_screenshot!.bytes / 1024).round()} KB)',
                              style: TextStyle(
                                fontSize: 12,
                                color: pal.textSecondary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  settingsCard(
                    pal,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Include app info',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: pal.textPrimary,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: 'About app info',
                              visualDensity: VisualDensity.compact,
                              onPressed: () => _showAppInfoSheet(context, pal),
                              icon: Icon(
                                Icons.info_outline_rounded,
                                size: 20,
                                color: pal.textSecondary,
                              ),
                            ),
                            Switch(
                              value: _includeAppInfo,
                              onChanged: (v) =>
                                  setState(() => _includeAppInfo = v),
                            ),
                          ],
                        ),
                        Text(
                          'Adds app version, phone model and speed info to help us fix problems. Never your chats, keys or personal details.',
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.38,
                            color: pal.textSecondary,
                          ),
                        ),
                        if (widget.reportedReplyText != null &&
                            widget.reportedReplyText!.trim().isNotEmpty) ...[
                          Divider(color: pal.border, height: 22),
                          Material(
                            color: Colors.transparent,
                            child: SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                'Include this reply',
                                style: TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w600,
                                  color: pal.textPrimary,
                                ),
                              ),
                              subtitle: Text(
                                'Off by default — turn on only if you want us to see that message.',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: pal.textSecondary,
                                ),
                              ),
                              value: _includeReportedReply,
                              onChanged: (v) =>
                                  setState(() => _includeReportedReply = v),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: ElevatedButton.icon(
                      onPressed: _sending ? null : () => _submit(),
                      icon: _sending
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.send_rounded, size: 18),
                      label: Text(_sending ? 'Sending...' : 'Send'),
                    ),
                  ),
                  if (_lastSubmitFailed) ...[
                    const SizedBox(height: 8),
                    Center(
                      child: TextButton.icon(
                        onPressed: _sending
                            ? null
                            : () => _submit(preferShareSheet: true),
                        icon: const Icon(Icons.share_outlined, size: 16),
                        label: const Text('Share another way'),
                      ),
                    ),
                  ],
                ],
                if (_myReports.isNotEmpty) ...[
                  const SizedBox(height: 24),
                  Text(
                    'My reports',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: pal.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  settingsCard(
                    pal,
                    child: Column(
                      children: [
                        for (int i = 0; i < _myReports.length; i++) ...[
                          if (i > 0) Divider(color: pal.border, height: 18),
                          _buildReportRow(pal, _myReports[i]),
                        ],
                      ],
                    ),
                  ),
                ],
              ]),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSuccessCard(IkyPalette pal, String refId) {
    return settingsCard(
      pal,
      child: Column(
        children: [
          const SizedBox(height: 8),
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: AppColors.statusActive.withValues(alpha: 0.14),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.check_rounded,
              size: 32,
              color: AppColors.statusActive,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            'Thanks! Report $refId sent',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: pal.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'We saved it in our inbox so we can look into it.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13.5, color: pal.textSecondary),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => setState(() {
                    _sentRefId = null;
                    _msgCtrl.clear();
                    _screenshot = null;
                    _includeReportedReply = false;
                    _lastSubmitFailed = false;
                  }),
                  child: const Text('Send another'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  child: const Text('Done'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildReportRow(IkyPalette pal, FeedbackReportSummary report) {
    final (label, color) = switch (report.status) {
      FeedbackReportLocalStatus.sent => ('Sent', AppColors.statusActive),
      FeedbackReportLocalStatus.queued => ('Queued', AppColors.statusPaused),
      FeedbackReportLocalStatus.failed => ('Failed', AppColors.danger),
    };
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    report.id,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: pal.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: color,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 3),
              Text(
                '${report.typeLabel} · ${report.messageSnippet}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, color: pal.textSecondary),
              ),
            ],
          ),
        ),
        if (report.status == FeedbackReportLocalStatus.queued ||
            report.status == FeedbackReportLocalStatus.failed)
          TextButton(
            onPressed: _retryQueue,
            child: const Text('Retry'),
          ),
      ],
    );
  }
}

void openHelpFeedbackScreen(
  BuildContext context, {
  FeedbackType initialType = FeedbackType.bug,
  String? reportedReplyText,
  bool fromCrashPrompt = false,
}) {
  Navigator.of(context).push(
    IkyRoute.push(
      context,
      HelpFeedbackScreen(
        initialType: initialType,
        reportedReplyText: reportedReplyText,
        fromCrashPrompt: fromCrashPrompt,
      ),
    ),
  );
}
