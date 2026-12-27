import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/chat_message.dart';
import '../providers/chat_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/task_provider.dart';
import '../services/calendar_service.dart';
import '../services/feedback_service.dart';
import '../services/voice_service.dart';
import '../services/wake_word_service.dart';
import '../theme/app_colors.dart';
import '../utils/performance_tracker.dart';
import '../widgets/api_key_setup_cards.dart';
import '../widgets/chat_bubble.dart';
import '../widgets/email_setup_card.dart';
import '../widgets/iky_logo.dart';
import '../widgets/iky_motion.dart';
import '../widgets/pressable.dart';
import '../widgets/reminder_action_sheets.dart';
import '../widgets/typing_dots.dart';
import '../widgets/voice_orb_widget.dart';
import 'chat_history_screen.dart';
import 'help_feedback_screen.dart';
import 'iky_live_screen.dart';
import 'settings_sub_screens.dart';

class ChatScreen extends StatefulWidget {
  final Function(int tabIndex, {bool openCreateTask})? onNavigateTab;

  const ChatScreen({super.key, this.onNavigateTab});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final TextEditingController _textController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  int _lastMsgCount = 0;
  String _lastTailText = '';
  bool _hasDraftText = false;
  bool _showJumpToLatest = false;
  int _autoSendCountdown = 0;
  Timer? _autoSendTimer;
  String _pendingVoiceSend = '';

  @override
  void initState() {
    super.initState();
    _textController.addListener(_onTextChanged);
    _scrollController.addListener(_onScrollChanged);
  }

  void _onTextChanged() {
    final hasText = _textController.text.trim().isNotEmpty;
    if (hasText != _hasDraftText && mounted) {
      setState(() => _hasDraftText = hasText);
    }
  }

  void _onScrollChanged() {
    if (!_scrollController.hasClients) return;
    final max = _scrollController.position.maxScrollExtent;
    final offset = _scrollController.offset;
    final shouldShow = (max - offset) > 160;
    if (shouldShow != _showJumpToLatest && mounted) {
      setState(() => _showJumpToLatest = shouldShow);
    }
  }

  @override
  void dispose() {
    _autoSendTimer?.cancel();
    _textController.removeListener(_onTextChanged);
    _scrollController.removeListener(_onScrollChanged);
    _textController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _cancelAutoSendCountdown() {
    _autoSendTimer?.cancel();
    _autoSendTimer = null;
    _pendingVoiceSend = '';
    if (_autoSendCountdown != 0 && mounted) {
      setState(() => _autoSendCountdown = 0);
    }
  }

  void _startAutoSendCountdown(String text) {
    final clean = text.trim();
    if (clean.isEmpty) return;
    _autoSendTimer?.cancel();
    setState(() {
      _pendingVoiceSend = clean;
      _autoSendCountdown = 2;
    });
    _autoSendTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_autoSendCountdown <= 1) {
        t.cancel();
        _autoSendTimer = null;
        final toSend = _pendingVoiceSend;
        _pendingVoiceSend = '';
        setState(() => _autoSendCountdown = 0);
        if (toSend.isNotEmpty) {
          _textController.clear();
          _sendPrompt(toSend);
        }
      } else {
        setState(() => _autoSendCountdown--);
      }
    });
  }

  Future<void> _showMicPermissionDialog(
    BuildContext context,
    MicAccessStatus status,
    String? msg,
  ) async {
    if (!context.mounted) return;
    if (status == MicAccessStatus.permanentlyDenied) {
      await showDialog<void>(
        context: context,
        builder: (dCtx) => AlertDialog(
          title: const Text('Microphone permission needed'),
          content: const Text(
            'Android disabled microphone prompts for Iky. Open App Settings -> Permissions -> Microphone to turn it on.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dCtx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () async {
                Navigator.pop(dCtx);
                await openAppSettings();
              },
              child: const Text('Open Settings'),
            ),
          ],
        ),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg ?? 'Microphone is unavailable right now.'),
      ),
    );
  }

  Future<void> _openAiSetupSheet(BuildContext context) async {
    final pal = IkyPalette.of(context);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: pal.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          18,
          20,
          MediaQuery.of(ctx).viewInsets.bottom + 24,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Connect your AI',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: pal.textPrimary,
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              AiKeySetupCard(
                onVerified: () => Navigator.pop(ctx),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openEmailSetupSheet(BuildContext context) async {
    final pal = IkyPalette.of(context);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: pal.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          18,
          20,
          MediaQuery.of(ctx).viewInsets.bottom + 24,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Connect Email',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: pal.textPrimary,
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              EmailSetupCard(
                onVerified: () => Navigator.pop(ctx),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _handleCalendarPermissionAction(BuildContext context) async {
    final settings = context.read<SettingsProvider>();
    final res = await settings.requestCalendarAccessWithStatus();
    if (!context.mounted) return;
    if (res == CalendarPermResult.granted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Calendar access granted — try again now!')),
      );
    } else if (res == CalendarPermResult.permanentlyDenied) {
      await showDialog<void>(
        context: context,
        builder: (dCtx) => AlertDialog(
          title: const Text('Calendar permission needed'),
          content: const Text(
            'Android disabled the prompt for Iky. Open App Settings -> Permissions -> Calendar and allow access.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dCtx),
              child: const Text('Cancel'),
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
    }
  }

  void _sendPrompt([String? overrideText]) {
    _cancelAutoSendCountdown();
    final text = overrideText ?? _textController.text;
    if (text.trim().isEmpty) return;
    context.read<ChatProvider>().sendMessage(text);
    if (overrideText == null) {
      _textController.clear();
    }
  }

  static bool _shouldShowDateDivider(List<ChatMessage> msgs, int index) {
    final msg = msgs[index];
    if (msg.id == 'welcome_1') return false;
    final d = msg.timestamp.toLocal();
    for (int i = index - 1; i >= 0; i--) {
      if (msgs[i].id == 'welcome_1') continue;
      final prev = msgs[i].timestamp.toLocal();
      return d.year != prev.year || d.month != prev.month || d.day != prev.day;
    }
    return true;
  }

  static String _formatDateDivider(DateTime dt) {
    final local = dt.toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final target = DateTime(local.year, local.month, local.day);
    final diff = today.difference(target).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    return DateFormat('MMM d, y').format(local);
  }

  Future<void> _showEditMessageSheet(
    BuildContext context,
    ChatMessage message,
  ) async {
    final pal = IkyPalette.of(context);
    final ctrl = TextEditingController(text: message.text);
    final edited = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: pal.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          18,
          20,
          MediaQuery.of(ctx).viewInsets.bottom + 20,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Edit message',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: pal.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Saving will regenerate the reply from this message.',
              style: TextStyle(fontSize: 12.5, color: pal.textSecondary),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              maxLines: 5,
              minLines: 2,
              decoration: InputDecoration(
                filled: true,
                fillColor: pal.cardSubtle,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide(color: pal.border),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: () {
                    final v = ctrl.text.trim();
                    if (v.isNotEmpty) Navigator.pop(ctx, v);
                  },
                  child: const Text('Save & resend'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
    if (edited != null && context.mounted) {
      await context
          .read<ChatProvider>()
          .editAndResendMessage(message.id, edited);
    }
  }

  Future<void> _confirmDeleteMessage(
    BuildContext context,
    ChatMessage message,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dCtx) => AlertDialog(
        title: const Text('Delete this message?'),
        content: const Text(
          'This removes the message from this conversation.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dCtx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dCtx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      await context.read<ChatProvider>().deleteMessage(message.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final chatProvider = context.watch<ChatProvider>();
    final voiceIsSpeaking = context.select<VoiceService, bool>(
      (v) => v.isSpeaking,
    );
    final voiceIsListening = context.select<VoiceService, bool>(
      (v) => v.isListening,
    );

    final tailText = chatProvider.messages.isEmpty
        ? ''
        : chatProvider.messages.last.text;
    if (chatProvider.messages.length != _lastMsgCount ||
        tailText != _lastTailText) {
      _lastMsgCount = chatProvider.messages.length;
      _lastTailText = tailText;
      _scrollToBottom();
    }

    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        title: Row(
          children: [
            const IkyLogo(size: 28),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Iky',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: pal.textPrimary,
                  ),
                ),
                Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: const BoxDecoration(
                        color: AppColors.statusActive,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                    const Text(
                      'Online',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: AppColors.statusActive,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: Icon(Icons.graphic_eq_rounded, color: AppColors.pastelPurple),
            tooltip: 'Iky Live',
            onPressed: () {
              Navigator.of(context).push(
                IkyRoute.push(context, const IkyLiveScreen()),
              );
            },
          ),
          IconButton(
            icon: Icon(Icons.history_rounded, color: pal.textPrimary),
            tooltip: 'Chat history',
            onPressed: () {
              Navigator.of(context).push(
                IkyRoute.push(context, const ChatHistoryScreen()),
              );
            },
          ),
          IconButton(
            icon: Icon(Icons.add_comment_outlined, color: pal.textPrimary),
            tooltip: 'New chat',
            onPressed: () => chatProvider.startNewChat(),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                chatProvider.isInitializing
                    ? const Center(child: CircularProgressIndicator())
                    : EdgeFadeOverlay(
                        bgColor: pal.bg,
                      child: NotificationListener<ScrollNotification>(
                          onNotification: (n) {
                            if (n is ScrollUpdateNotification) {
                              PerformanceTracker.instance.setInteraction(
                                'scroll',
                                ttl: const Duration(milliseconds: 250),
                              );
                            }
                            return false;
                          },
                          child: ListView.builder(
                          controller: _scrollController,
                          physics: const BouncingScrollPhysics(
                            parent: AlwaysScrollableScrollPhysics(),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 12,
                          ),
                          itemCount: chatProvider.messages.length +
                              (chatProvider.isLoading ? 1 : 0),
                          itemBuilder: (context, index) {
                            if (index >= chatProvider.messages.length) {
                              return TypingDots(
                                label: chatProvider.statusText ??
                                    'Iky is replying...',
                              );
                            }
                            final message = chatProvider.messages[index];
                            final lastAssistantIdx = chatProvider.messages
                                .lastIndexWhere(
                                    (m) => !m.isUser && m.id != 'welcome_1');
                            final showDateChip = _shouldShowDateDivider(
                              chatProvider.messages,
                              index,
                            );
                            return RepaintBoundary(
                              key: ValueKey<String>(message.id),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (showDateChip)
                                    Center(
                                      child: Container(
                                        margin: const EdgeInsets.symmetric(
                                          vertical: 10,
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: pal.cardSubtle,
                                          borderRadius:
                                              BorderRadius.circular(14),
                                          border:
                                              Border.all(color: pal.border),
                                        ),
                                        child: Text(
                                          _formatDateDivider(message.timestamp),
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                            color: pal.textSecondary,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ChatBubble(
                                    message: message,
                                    showRegenerate: !message.isUser &&
                                        index == lastAssistantIdx,
                                    onEdit: message.isUser &&
                                            message.id != 'welcome_1'
                                        ? () => _showEditMessageSheet(
                                            context, message)
                                        : null,
                                    onRegenerate: !message.isUser &&
                                            message.id != 'welcome_1'
                                        ? () => chatProvider
                                            .regenerateLastReply(
                                                assistantMessageId: message.id)
                                        : null,
                                    onRetry: !message.isUser &&
                                            message.isIncomplete &&
                                            message.id != 'welcome_1'
                                        ? () => chatProvider
                                            .retryMessage(message.id)
                                        : null,
                                    onDelete: message.id != 'welcome_1'
                                        ? () => _confirmDeleteMessage(
                                            context, message)
                                        : null,
                                    onReminderAction: (op, rem) =>
                                        handleOverdueReminderAction(
                                      context,
                                      action: op,
                                      reminder: rem,
                                    ),
                                    onEmailAction: (op, em) =>
                                        handleEmailSummaryAction(
                                      context,
                                      action: op,
                                      email: em,
                                    ),
                                    onConfirmAction: (actionId, confirm) {
                                  chatProvider.resolveConfirmation(
                                    message.id,
                                    actionId,
                                    confirm,
                                  );
                                },
                                onActionLink: (actionType, msg) async {
                                  if (actionType == 'open_email_setup') {
                                    _openEmailSetupSheet(context);
                                  } else if (actionType == 'open_ai_setup') {
                                    _openAiSetupSheet(context);
                                  } else if (actionType == 'open_calendar') {
                                    final rawMs = msg.actionPayload?['start_ms'];
                                    final ms =
                                        rawMs is num ? rawMs.toInt() : null;
                                    await chatProvider.openCalendarApp(
                                      startMs: ms,
                                    );
                                  } else if (actionType ==
                                      'undo_calendar_event') {
                                    final res = await chatProvider
                                        .undoCalendarEvent(msg.id);
                                    if (context.mounted && res['ok'] != true) {
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            (res['reason'] ??
                                                    'Could not undo event.')
                                                .toString(),
                                          ),
                                        ),
                                      );
                                    }
                                  } else if (actionType == 'open_tasks') {
                                    context
                                        .read<TaskProvider>()
                                        .setSegment('todo');
                                    widget.onNavigateTab?.call(2);
                                  } else if (actionType == 'undo_todo') {
                                    final res = await chatProvider
                                        .undoCreatedTodo(msg.id);
                                    if (context.mounted && res['ok'] != true) {
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            (res['reason'] ??
                                                    'Could not undo to-do.')
                                                .toString(),
                                          ),
                                        ),
                                      );
                                    }
                                  } else if (actionType ==
                                          'open_calendar_permission' ||
                                      actionType == 'open_app_settings') {
                                    await _handleCalendarPermissionAction(
                                      context,
                                    );
                                  } else if (actionType ==
                                      'open_gemini_usage') {
                                    await launchUrl(
                                      Uri.parse(
                                          'https://aistudio.google.com/apikey'),
                                      mode: LaunchMode.externalApplication,
                                    );
                                  } else if (actionType ==
                                      'open_device_actions') {
                                    Navigator.of(context).push(
                                      IkyRoute.push(
                                        context,
                                        const DeviceActionsSettingsScreen(),
                                      ),
                                    );
                                  }
                                },
                                onSpeak: () {
                                  final vs = context.read<VoiceService>();
                                  if (vs.isSpeaking) {
                                    vs.stopSpeaking();
                                  } else {
                                    vs.speak(message.text);
                                  }
                                },
                                onSpeakFull: () {
                                  final vs = context.read<VoiceService>();
                                  if (vs.isSpeaking) {
                                    vs.stopSpeaking();
                                  } else {
                                    vs.speak(
                                      message.text,
                                      forceFull: true,
                                    );
                                  }
                                },
                                onReport: () => openHelpFeedbackScreen(
                                  context,
                                  initialType: FeedbackType.wrongOrCutoffReply,
                                  reportedReplyText: message.text,
                                ),
                              ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                      ),
                Positioned(
                  right: 16,
                  bottom: 12,
                  child: AnimatedScale(
                    scale: _showJumpToLatest ? 1.0 : 0.0,
                    duration:
                        (MediaQuery.maybeDisableAnimationsOf(context) ?? false)
                            ? Duration.zero
                            : const Duration(milliseconds: 180),
                    curve: Curves.easeOutBack,
                    child: IgnorePointer(
                      ignoring: !_showJumpToLatest,
                      child: Pressable(
                        onTap: _scrollToBottom,
                        borderRadius: BorderRadius.circular(22),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: pal.pillBg,
                            borderRadius: BorderRadius.circular(22),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.arrow_downward_rounded,
                                size: 16,
                                color: pal.pillFg,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                'Latest',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: pal.pillFg,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Suggestion pills under greeting
          if (chatProvider.messages.length <= 2 &&
              !chatProvider.isLoading &&
              !chatProvider.isStreaming)
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  if (chatProvider.lastResumableConversationId != null &&
                      chatProvider.messages.length <= 1)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ActionChip(
                        avatar: Icon(
                          Icons.history_rounded,
                          size: 16,
                          color: pal.textPrimary,
                        ),
                        label: Text(
                          'Continue last chat',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: pal.textPrimary,
                          ),
                        ),
                        backgroundColor: pal.tealTint,
                        side: BorderSide(color: pal.border),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                        onPressed: () => chatProvider.continueLastChat(),
                      ),
                    ),
                  _suggestionChip(pal, 'What are my tasks?'),
                  _suggestionChip(pal, "Today's schedule"),
                  _suggestionChip(
                      pal, 'Remind me every weekday at 7 to revise DBMS'),
                  _suggestionChip(pal, 'Check unread emails'),
                ],
              ),
            ),

          if (_autoSendCountdown > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: pal.tealTint,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: AppColors.pastelTeal.withValues(alpha: 0.6),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.schedule_send_rounded,
                      size: 15,
                      color: pal.textPrimary,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Sending in ${_autoSendCountdown}s...',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: pal.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    TextButton(
                      onPressed: _cancelAutoSendCountdown,
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        minimumSize: const Size(0, 28),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text('Cancel'),
                    ),
                  ],
                ),
              ),
            ),

          // Slim speaking/listening pill placed cleanly above the composer (never covers content)
          if (voiceIsSpeaking || voiceIsListening)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: pal.card,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: (voiceIsListening
                            ? AppColors.danger
                            : AppColors.pastelTeal)
                        .withValues(alpha: 0.6),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    VoiceOrbWidget(
                      isListening: voiceIsListening,
                      isSpeaking: voiceIsSpeaking,
                      size: 20,
                      showLabel: false,
                      showIdleOrb: true,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      voiceIsListening
                          ? 'Listening...'
                          : 'Iky is speaking...',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: pal.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    GestureDetector(
                      onTap: () {
                        final vs = context.read<VoiceService>();
                        if (vs.isSpeaking) {
                          vs.stopSpeaking();
                        }
                        if (vs.isListening) {
                          vs.stopListening();
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: pal.pillBg,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Text(
                          'Stop',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: pal.pillFg,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

          // Composer bar
          AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: pal.bg,
              border: Border(top: BorderSide(color: pal.border)),
            ),
            child: SafeArea(
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _textController,
                      textInputAction: TextInputAction.send,
                      onChanged: (value) {
                        if (value.isNotEmpty) {
                          final vs = context.read<VoiceService>();
                          // Stops only chat/briefing TTS; native ringing reminders use AlarmAudioService.
                          if (vs.isSpeaking) {
                            unawaited(vs.stopSpeaking());
                          }
                        }
                      },
                      onSubmitted: (_) => _sendPrompt(),
                      decoration: InputDecoration(
                        hintText: 'Message Iky...',
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 18, vertical: 12),
                        filled: true,
                        fillColor: pal.card,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(28),
                          borderSide: BorderSide(color: pal.border),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  if (chatProvider.canStop)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Pressable(
                        key: const Key('composer_stop_btn'),
                        onTap: () => chatProvider.cancelActiveRequest(),
                        borderRadius: BorderRadius.circular(24),
                        child: Tooltip(
                          message: 'Stop generating',
                          child: Container(
                            padding: const EdgeInsets.all(12),
                            decoration: const BoxDecoration(
                              color: AppColors.danger,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.stop_rounded,
                              color: Colors.white,
                              size: 20,
                            ),
                          ),
                        ),
                      ),
                    ),
                  Pressable(
                    key: const Key('composer_mic_send_btn'),
                    onTap: _hasDraftText
                        ? () => _sendPrompt()
                        : () async {
                            _cancelAutoSendCountdown();
                            final voiceService = context.read<VoiceService>();
                            final wakeWord = context.read<WakeWordService?>();
                            if (voiceService.isListening) {
                              await voiceService.stopListening();
                              unawaited(wakeWord?.resumeAfterSpeech() ?? Future<void>.value());
                            } else {
                              await wakeWord?.pauseForActiveSpeech();
                              final perm = await voiceService.startListening(
                                initialText: _textController.text,
                                autoStopOnSilence: false,
                                onPartialResult: (partialText) {
                                  _textController.text = partialText;
                                  _textController.selection =
                                      TextSelection.collapsed(
                                    offset: partialText.length,
                                  );
                                },
                                onFinalResult: (spokenText) {
                                  _textController.text = spokenText;
                                  _textController.selection =
                                      TextSelection.collapsed(
                                    offset: spokenText.length,
                                  );
                                  unawaited(wakeWord?.resumeAfterSpeech() ?? Future<void>.value());
                                  if (voiceService.autoSendVoiceTranscript &&
                                      spokenText.trim().isNotEmpty) {
                                    _startAutoSendCountdown(spokenText);
                                  }
                                },
                              );
                              if (perm != MicAccessStatus.granted &&
                                  context.mounted) {
                                unawaited(wakeWord?.resumeAfterSpeech() ?? Future<void>.value());
                                await _showMicPermissionDialog(
                                  context,
                                  perm,
                                  voiceService.micErrorMessage,
                                );
                              }
                            }
                          },
                    borderRadius: BorderRadius.circular(24),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: (!_hasDraftText && voiceIsListening)
                            ? AppColors.danger
                            : pal.pillBg,
                        shape: BoxShape.circle,
                      ),
                      child: AnimatedSwitcher(
                        duration:
                            (MediaQuery.maybeDisableAnimationsOf(context) ??
                                    false)
                                ? Duration.zero
                                : const Duration(milliseconds: 180),
                        transitionBuilder: (child, anim) => ScaleTransition(
                          scale: anim,
                          child: FadeTransition(opacity: anim, child: child),
                        ),
                        child: Icon(
                          _hasDraftText
                              ? Icons.arrow_upward_rounded
                              : (voiceIsListening
                                  ? Icons.mic_rounded
                                  : Icons.mic_none_rounded),
                          key: ValueKey<String>(
                            _hasDraftText
                                ? 'send'
                                : (voiceIsListening
                                    ? 'listening'
                                    : 'mic'),
                          ),
                          color: (!_hasDraftText && voiceIsListening)
                              ? Colors.white
                              : pal.pillFg,
                          size: 20,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _suggestionChip(IkyPalette pal, String text) {
    return Padding(
      padding: const EdgeInsets.only(right: 8, bottom: 6),
      child: Pressable(
        onTap: () => _sendPrompt(text),
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: pal.card,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: pal.border),
          ),
          child: Text(
            text,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              color: pal.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}
