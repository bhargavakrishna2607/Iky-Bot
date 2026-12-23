import 'dart:async';
import 'dart:convert';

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
  bool _includeDiagnostics = true;
  bool _includeReportedReply = false;
  bool _sending = false;
  int _queuedCount = 0;
  PickedScreenshot? _screenshot;
  Map<String, dynamic>? _diagnostics;

  @override
  void initState() {
    super.initState();
    _selectedType = widget.fromCrashPrompt
        ? FeedbackType.bug
        : widget.initialType;
    if (widget.fromCrashPrompt) {
      _msgCtrl.text = 'Iky closed unexpectedly.';
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadPreviewAndQueue();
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

  Future<void> _loadPreviewAndQueue() async {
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
    final queued = await svc.getPendingQueueCount();
    if (!mounted) return;
    setState(() {
      _diagnostics = diag;
      _queuedCount = queued;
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

  void _showExactPreview(BuildContext context, IkyPalette pal) {
    final svc = _service(context);
    final settings = context.read<SettingsProvider>();
    final env = svc.buildReportEnvelope(
      referenceId: 'PREVIEW',
      type: _selectedType,
      userMessage: _msgCtrl.text,
      includeDiagnostics: _includeDiagnostics,
      diagnostics: _diagnostics,
      includeReportedReply: _includeReportedReply,
      reportedReplyText: widget.reportedReplyText,
      hasScreenshot: _screenshot != null,
      userNameToScrub: settings.userName,
    );
    final pretty = const JsonEncoder.withIndent('  ').convert(env);

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: pal.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final currentEnv = svc.buildReportEnvelope(
            referenceId: 'PREVIEW',
            type: _selectedType,
            userMessage: _msgCtrl.text,
            includeDiagnostics: _includeDiagnostics,
            diagnostics: _diagnostics,
            includeReportedReply: _includeReportedReply,
            reportedReplyText: widget.reportedReplyText,
            hasScreenshot: _screenshot != null,
            userNameToScrub: settings.userName,
          );
          final previewText = widget.reportedReplyText != null
              ? const JsonEncoder.withIndent('  ').convert(currentEnv)
              : pretty;

          return SizedBox(
            height: MediaQuery.of(ctx).size.height * 0.72,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Exact report preview',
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
                ),
                if (widget.reportedReplyText != null &&
                    widget.reportedReplyText!.trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Material(
                      color: pal.cardSubtle,
                      borderRadius: BorderRadius.circular(14),
                      child: SwitchListTile(
                        title: const Text(
                          'Include this message',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: const Text(
                          'Off by default so chat text never leaves your phone unless you choose it.',
                          style: TextStyle(fontSize: 12),
                        ),
                        value: _includeReportedReply,
                        onChanged: (v) {
                          setState(() => _includeReportedReply = v);
                          setSheetState(() {});
                        },
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: pal.card,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: pal.border),
                      ),
                      child: SelectableText(
                        previewText,
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 11.5,
                          height: 1.38,
                          color: pal.textPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _submit({bool preferShareSheet = false}) async {
    if (_sending) return;
    setState(() => _sending = true);
    final svc = _service(context);
    final settings = context.read<SettingsProvider>();
    if (_includeDiagnostics && _diagnostics == null) {
      await _loadPreviewAndQueue();
    }
    final res = await svc.submitFeedback(
      type: _selectedType,
      message: _msgCtrl.text,
      includeDiagnostics: _includeDiagnostics,
      diagnostics: _diagnostics,
      includeReportedReply: _includeReportedReply,
      reportedReplyText: widget.reportedReplyText,
      screenshot: _screenshot,
      userNameToScrub: settings.userName,
      preferShareSheet: preferShareSheet,
    );
    if (widget.fromCrashPrompt && (res.sentDirectly || res.openedShareSheet)) {
      await CrashReportStore.instance.clearPending();
    }
    final queued = await svc.getPendingQueueCount();
    if (!mounted) return;
    setState(() {
      _sending = false;
      _queuedCount = queued;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(res.message),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  Future<void> _retryQueue() async {
    final svc = _service(context);
    final sent = await svc.retryPendingQueue();
    final queued = await svc.getPendingQueueCount();
    if (!mounted) return;
    setState(() => _queuedCount = queued);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          sent > 0
              ? 'Sent $sent queued report(s).'
              : 'Still offline or unable to send right now.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final svc = context.read<FeedbackService?>() ?? FeedbackService();
    final secrets = context.read<SecretStoreService?>();
    final hasDevDest = svc.hasDeveloperDestination;
    final showDevMissingWarn =
        (secrets?.hasCompiledKeyDefines ?? false) && !hasDevDest;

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
                if (_queuedCount > 0) ...[
                  settingsCard(
                    pal,
                    child: Row(
                      children: [
                        const Icon(
                          Icons.cloud_upload_outlined,
                          color: AppColors.statusPaused,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            '$_queuedCount report(s) waiting to send',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: pal.textPrimary,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: _retryQueue,
                          child: const Text('Retry'),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                ],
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
                        decoration: InputDecoration(
                          hintText:
                              'Describe what you noticed or what would make Iky better…',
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
                            '${_screenshot!.name} (${(_screenshot!.bytes / 1024).round()} KB compressed)',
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
                      Material(
                        color: Colors.transparent,
                        child: SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            'Include diagnostics',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: pal.textPrimary,
                            ),
                          ),
                          subtitle: Text(
                            'App version, device, frame speed, reply timings & permission status. Never keys, emails, names, or chats.',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: pal.textSecondary,
                            ),
                          ),
                          value: _includeDiagnostics,
                          onChanged: (v) =>
                              setState(() => _includeDiagnostics = v),
                        ),
                      ),
                      if (widget.reportedReplyText != null &&
                          widget.reportedReplyText!.trim().isNotEmpty) ...[
                        Divider(color: pal.border, height: 18),
                        Material(
                          color: Colors.transparent,
                          child: SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              'Include this message',
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                color: pal.textPrimary,
                              ),
                            ),
                            subtitle: Text(
                              _includeReportedReply
                                  ? 'Only the reported reply text will be included.'
                                  : 'Off by default — preview before deciding.',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: pal.textSecondary,
                              ),
                            ),
                            value: _includeReportedReply,
                            onChanged: (v) =>
                                setState(() => _includeReportedReply = v),
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: () => _showExactPreview(context, pal),
                          icon: const Icon(Icons.visibility_outlined, size: 18),
                          label: const Text('See exactly what will be sent'),
                        ),
                      ),
                    ],
                  ),
                ),
                if (showDevMissingWarn) ...[
                  const SizedBox(height: 14),
                  settingsCard(
                    pal,
                    child: Row(
                      children: [
                        const Icon(
                          Icons.warning_amber_rounded,
                          color: AppColors.statusPaused,
                          size: 20,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Dev build notice: no FEEDBACK_ENDPOINT or FEEDBACK_EMAIL is set in env.json.',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: pal.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 18),
                if (hasDevDest) ...[
                  SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: ElevatedButton.icon(
                      onPressed: _sending ? null : () => _submit(),
                      icon: _sending
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(
                              svc.hasDirectEndpoint
                                  ? Icons.send_rounded
                                  : Icons.email_outlined,
                              size: 18,
                            ),
                      label: const Text('Send to developer'),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Center(
                    child: Text(
                      svc.destinationSummaryLabel,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: pal.textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: TextButton.icon(
                      onPressed: _sending
                          ? null
                          : () => _submit(preferShareSheet: true),
                      icon: const Icon(Icons.share_outlined, size: 17),
                      label: const Text('Share another way'),
                    ),
                  ),
                ] else ...[
                  SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: OutlinedButton.icon(
                      onPressed: _sending
                          ? null
                          : () => _submit(preferShareSheet: true),
                      icon: _sending
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.share_outlined, size: 18),
                      label: const Text('Share another way'),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Center(
                  child: Text(
                    hasDevDest
                        ? 'Goes to the Iky developer. Nothing is sent without your tap.'
                        : 'Nothing is sent without your tap.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      color: pal.textTertiary,
                    ),
                  ),
                ),
              ]),
            ),
          ),
        ],
      ),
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
