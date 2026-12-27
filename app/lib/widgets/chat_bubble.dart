import 'dart:collection';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/chat_message.dart';
import '../providers/settings_provider.dart';
import '../services/voice_service.dart';
import '../theme/app_colors.dart';
import '../utils/time_formatter.dart';
import 'confirmation_card.dart';
import 'pressable.dart';
import 'reminder_action_sheets.dart';

class ChatBubble extends StatelessWidget {
  static final Set<String> _animatedMessageIds = <String>{};
  static final LinkedHashMap<String, String> _linkifyCache =
      LinkedHashMap<String, String>();
  static const int _maxLinkifyCacheEntries = 96;

  final ChatMessage message;
  final Function(String actionId, bool confirm)? onConfirmAction;
  final void Function(String actionType, ChatMessage message)? onActionLink;
  final VoidCallback? onSpeak;
  final VoidCallback? onSpeakFull;
  final VoidCallback? onEdit;
  final VoidCallback? onRegenerate;
  final VoidCallback? onRetry;
  final VoidCallback? onDelete;
  final VoidCallback? onReport;
  final bool showRegenerate;
  final void Function(String href)? onLinkTapOverride;
  final void Function(String op, Map<String, dynamic> reminder)?
      onReminderAction;
  final void Function(String op, Map<String, dynamic> email)? onEmailAction;

  const ChatBubble({
    super.key,
    required this.message,
    this.onConfirmAction,
    this.onActionLink,
    this.onSpeak,
    this.onSpeakFull,
    this.onEdit,
    this.onRegenerate,
    this.onRetry,
    this.onDelete,
    this.onReport,
    this.showRegenerate = false,
    this.onLinkTapOverride,
    this.onReminderAction,
    this.onEmailAction,
  });

  /// Trims dangling incomplete trailing markdown tokens while a message is
  /// still streaming so partial asterisks/underscores don't flicker.
  static String cleanStreamingMarkdown(String text) {
    if (text.isEmpty) return text;
    var s = text.replaceAll(RegExp(r'(\s*\*+|\s*_+|\s*`+)$'), '');
    if (s.endsWith(':') && text.endsWith('*')) {
      s = s.trimRight();
    }
    return s.isEmpty ? text : s;
  }

  /// Converts bare URLs, email addresses, and phone numbers into clickable links
  /// outside fenced/inline code blocks and existing markdown links.
  static String linkifyPlainEntities(String input) {
    if (input.isEmpty) return input;
    final segments = RegExp(
      r'(```[\s\S]*?```|`[^`\n]+`|\[[^\]]+\]\([^)]+\))',
    );
    final out = StringBuffer();
    int cursor = 0;

    String transformPlain(String chunk) {
      var s = chunk.replaceAllMapped(
        RegExp(r'(?<![(\w])(https?://[^\s<>()]+)'),
        (m) {
          var url = m.group(1)!;
          var trail = '';
          while (url.isNotEmpty && '.,;:!?)'.contains(url[url.length - 1])) {
            trail = url[url.length - 1] + trail;
            url = url.substring(0, url.length - 1);
          }
          if (url.isEmpty) return m.group(1)!;
          return '[$url]($url)$trail';
        },
      );
      s = s.replaceAllMapped(
        RegExp(r'(?<![\w:])([A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,})'),
        (m) {
          final email = m.group(1)!;
          return '[$email](mailto:$email)';
        },
      );
      s = s.replaceAllMapped(
        RegExp(r'(?<![\w/])(\+?\d[\d\-\s]{7,}\d)(?![\w\d])'),
        (m) {
          final rawPhone = m.group(1)!.trim();
          final digits = rawPhone.replaceAll(RegExp(r'[^\d+]'), '');
          if (digits.length < 8 || rawPhone.contains(RegExp(r'\d{4}-\d{2}-\d{2}'))) {
            return rawPhone;
          }
          return '[$rawPhone](tel:$digits)';
        },
      );
      return s;
    }

    for (final match in segments.allMatches(input)) {
      if (match.start > cursor) {
        out.write(transformPlain(input.substring(cursor, match.start)));
      }
      final tok = match.group(0)!;
      if (tok.startsWith('`') && !tok.startsWith('```') && tok.length > 2) {
        final inner = tok.substring(1, tok.length - 1).trim();
        final isPlainEntity = RegExp(
          r'^(?:[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}|https?://[^\s<>()]+|\+?\d[\d\-\s]{7,}\d)$',
        ).hasMatch(inner);
        out.write(isPlainEntity ? transformPlain(inner) : tok);
      } else {
        out.write(tok);
      }
      cursor = match.end;
    }
    if (cursor < input.length) {
      out.write(transformPlain(input.substring(cursor)));
    }
    return out.toString();
  }

  void _openActionsSheet(BuildContext context, IkyPalette pal) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: pal.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.copy_rounded),
                title: const Text('Copy text'),
                onTap: () {
                  Navigator.pop(ctx);
                  Clipboard.setData(ClipboardData(text: message.text));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Copied to clipboard'),
                      duration: Duration(seconds: 1),
                    ),
                  );
                },
              ),
              if (message.isUser && onEdit != null)
                ListTile(
                  leading: const Icon(Icons.edit_outlined),
                  title: const Text('Edit & resend'),
                  onTap: () {
                    Navigator.pop(ctx);
                    onEdit!();
                  },
                ),
              if (!message.isUser && onRegenerate != null)
                ListTile(
                  leading: const Icon(Icons.refresh_rounded),
                  title: const Text('Regenerate reply'),
                  onTap: () {
                    Navigator.pop(ctx);
                    onRegenerate!();
                  },
                ),
              if (!message.isUser && onSpeak != null)
                ListTile(
                  leading: const Icon(Icons.volume_up_rounded),
                  title: const Text('Speak aloud'),
                  onTap: () {
                    Navigator.pop(ctx);
                    onSpeak!();
                  },
                ),
              if (onReport != null)
                ListTile(
                  leading: const Icon(Icons.flag_outlined),
                  title: const Text('Report this reply'),
                  onTap: () {
                    Navigator.pop(ctx);
                    onReport!();
                  },
                ),
              if (onDelete != null)
                ListTile(
                  leading: Icon(Icons.delete_outline_rounded, color: AppColors.danger),
                  title: Text(
                    'Delete message',
                    style: TextStyle(color: AppColors.danger),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    onDelete!();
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
    final pal = IkyPalette.of(context);
    final isUser = message.isUser;
    final smoothActive = context.select<SettingsProvider?, bool>(
      (s) => s?.isSmoothModeActive ?? false,
    );
    final disableAnims =
        smoothActive || (MediaQuery.maybeDisableAnimationsOf(context) ?? false);
    final shouldAnimate = !disableAnims && _animatedMessageIds.add(message.id);
    if (_animatedMessageIds.length > 400) {
      _animatedMessageIds.remove(_animatedMessageIds.first);
    }
    final use24 = context.select<SettingsProvider?, bool>(
      (s) => s?.use24HourFormat ?? TimeFormatter.defaultUse24Hour,
    );
    final timeStr =
        TimeFormatter.formatDateTimeTime(message.timestamp, use24Hour: use24);

    final content = Column(
      crossAxisAlignment:
          isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment:
              isUser ? MainAxisAlignment.end : MainAxisAlignment.start,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Flexible(
              child: GestureDetector(
                onLongPress: message.isStreaming || message.id == 'welcome_1'
                    ? null
                    : () => _openActionsSheet(context, pal),
                child: Container(
                  margin: const EdgeInsets.symmetric(vertical: 3),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
                  constraints: BoxConstraints(
                    maxWidth: MediaQuery.of(context).size.width * 0.80,
                  ),
                  decoration: BoxDecoration(
                    color: isUser ? pal.userBubble : pal.botBubble,
                    borderRadius: BorderRadius.only(
                      topLeft: const Radius.circular(20),
                      topRight: const Radius.circular(20),
                      bottomLeft: Radius.circular(isUser ? 20 : 6),
                      bottomRight: Radius.circular(isUser ? 6 : 20),
                    ),
                    border: isUser ? null : Border.all(color: pal.border),
                    boxShadow: smoothActive
                        ? null
                        : const [
                            BoxShadow(
                              color: AppColors.shadowSubtle,
                              blurRadius: 8,
                              offset: Offset(0, 2),
                            ),
                          ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (isUser)
                        Text(
                          message.text,
                          style: TextStyle(
                            fontSize: 15,
                            height: 1.35,
                            color: pal.userBubbleText,
                          ),
                        )
                      else
                        MarkdownBody(
                          data: _cachedLinkify(
                            message.isStreaming
                                ? cleanStreamingMarkdown(message.text)
                                : message.text,
                            cacheResult: !message.isStreaming,
                          ),
                          shrinkWrap: true,
                          selectable: false,
                          onTapLink: (_, href, __) async {
                            if (href == null || href.isEmpty) return;
                            if (onLinkTapOverride != null) {
                              onLinkTapOverride!(href);
                              return;
                            }
                            final uri = Uri.tryParse(href);
                            if (uri != null) {
                              await launchUrl(
                                uri,
                                mode: LaunchMode.externalApplication,
                              );
                            }
                          },
                          builders: {
                            'pre': _CodeBlockBuilder(pal: pal),
                          },
                          styleSheet: MarkdownStyleSheet(
                            p: TextStyle(
                              fontSize: 14.8,
                              height: 1.38,
                              color: pal.textPrimary,
                            ),
                            pPadding: const EdgeInsets.only(bottom: 7),
                            blockSpacing: 8,
                            listIndent: 18,
                            listBulletPadding: const EdgeInsets.only(right: 6),
                            a: TextStyle(
                              color: pal.linkColor,
                              decoration: TextDecoration.underline,
                              decorationColor: pal.linkColor,
                              fontWeight: FontWeight.w600,
                            ),
                            strong: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: pal.textPrimary,
                            ),
                            h1: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: pal.textPrimary,
                            ),
                            h2: TextStyle(
                              fontSize: 16.5,
                              fontWeight: FontWeight.w700,
                              color: pal.textPrimary,
                            ),
                            h3: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                              color: pal.textPrimary,
                            ),
                            listBullet: TextStyle(
                              fontSize: 14.8,
                              color: pal.textPrimary,
                            ),
                            code: TextStyle(
                              backgroundColor: pal.cardSubtle,
                              color: pal.textPrimary,
                              fontSize: 13.2,
                              fontFamily: 'monospace',
                            ),
                            tableBorder: TableBorder.all(
                              color: pal.border,
                              width: 1,
                            ),
                            tableHead: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13.5,
                              color: pal.textPrimary,
                            ),
                            tableBody: TextStyle(
                              fontSize: 13.5,
                              color: pal.textPrimary,
                            ),
                            tableCellsPadding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            horizontalRuleDecoration: BoxDecoration(
                              border: Border(
                                top: BorderSide(color: pal.border, width: 1),
                              ),
                            ),
                          ),
                        ),
                    if (!isUser &&
                        message.actionType == 'overdue_reminders' &&
                        onReminderAction != null) ...[
                      const SizedBox(height: 10),
                      ...((message.actionPayload?['reminders']
                                  as List<dynamic>? ??
                              const [])
                          .whereType<Map>()
                          .take(4)
                          .map((raw) {
                        final rem = Map<String, dynamic>.from(raw);
                        final rTitle = (rem['title'] ?? 'Reminder').toString();
                        final rDue = (rem['display_due'] ?? 'Overdue').toString();
                        return Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: pal.coralTint.withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: AppColors.danger.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                rTitle,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: pal.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                rDue,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.danger,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  CompactActionChip(
                                    icon: Icons.check_rounded,
                                    label: 'Done',
                                    color: AppColors.statusActive,
                                    onTap: () =>
                                        onReminderAction!('done', rem),
                                  ),
                                  CompactActionChip(
                                    icon: Icons.snooze_rounded,
                                    label: 'Snooze',
                                    onTap: () =>
                                        onReminderAction!('snooze', rem),
                                  ),
                                  CompactActionChip(
                                    icon: Icons.schedule_rounded,
                                    label: 'Reschedule',
                                    onTap: () =>
                                        onReminderAction!('reschedule', rem),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        );
                      })),
                    ],
                    if (!isUser &&
                        message.actionType == 'email_actions' &&
                        onEmailAction != null) ...[
                      const SizedBox(height: 10),
                      ...((message.actionPayload?['emails'] as List<dynamic>? ??
                              const [])
                          .whereType<Map>()
                          .take(4)
                          .map((raw) {
                        final em = Map<String, dynamic>.from(raw);
                        final sName =
                            (em['sender_name'] ?? 'Sender').toString();
                        final subj =
                            (em['subject'] ?? '(No subject)').toString();
                        final dateStr = (em['friendly_date'] ?? '').toString();
                        return Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: pal.yellowTint.withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: pal.border),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      sName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w700,
                                        color: pal.textPrimary,
                                      ),
                                    ),
                                  ),
                                  if (dateStr.isNotEmpty) ...[
                                    const SizedBox(width: 8),
                                    Text(
                                      dateStr,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: pal.textTertiary,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                subj,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: pal.textSecondary,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  CompactActionChip(
                                    icon: Icons.open_in_new_rounded,
                                    label: 'Open',
                                    onTap: () => onEmailAction!('open', em),
                                  ),
                                  CompactActionChip(
                                    icon: Icons.reply_rounded,
                                    label: 'Draft reply',
                                    onTap: () => onEmailAction!('draft', em),
                                  ),
                                  CompactActionChip(
                                    icon: Icons.notifications_none_rounded,
                                    label: 'Remind me',
                                    onTap: () => onEmailAction!('remind', em),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        );
                      })),
                    ],
                    if (!isUser &&
                        message.actionType != null &&
                        message.actionLabel != null &&
                        onActionLink != null) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          OutlinedButton.icon(
                            onPressed: () =>
                                onActionLink!(message.actionType!, message),
                            icon: Icon(
                              _iconForAction(message.actionType!),
                              size: 16,
                            ),
                            label: Text(message.actionLabel!),
                          ),
                          if (message.secondaryActionType != null &&
                              message.secondaryActionLabel != null)
                            TextButton.icon(
                              onPressed: () => onActionLink!(
                                  message.secondaryActionType!, message),
                              icon: Icon(
                                _iconForAction(message.secondaryActionType!),
                                size: 16,
                              ),
                              label: Text(message.secondaryActionLabel!),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          timeStr,
                          style: TextStyle(
                            fontSize: 11,
                            color: isUser
                                ? pal.userBubbleText.withValues(alpha: 0.65)
                                : pal.textTertiary,
                          ),
                        ),
                        if (message.isVoice)
                          Icon(
                            Icons.mic_rounded,
                            size: 13,
                            color: isUser
                                ? pal.userBubbleText.withValues(alpha: 0.65)
                                : pal.textTertiary,
                          ),
                        if (isUser && onEdit != null && message.id != 'welcome_1')
                          Pressable(
                            onTap: onEdit,
                            borderRadius: BorderRadius.circular(10),
                            child: Semantics(
                              container: true,
                              button: true,
                              label: 'Edit message',
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 2,
                                ),
                                child: Icon(
                                  Icons.edit_outlined,
                                  size: 13,
                                  color: pal.userBubbleText
                                      .withValues(alpha: 0.72),
                                ),
                              ),
                            ),
                          ),
                        if (!isUser)
                          Pressable(
                            onTap: () {
                              Clipboard.setData(
                                  ClipboardData(text: message.text));
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('Copied to clipboard'),
                                  duration: Duration(seconds: 1),
                                ),
                              );
                            },
                            borderRadius: BorderRadius.circular(10),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 7, vertical: 3),
                              decoration: BoxDecoration(
                                color: pal.cardSubtle,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Icon(
                                Icons.copy_rounded,
                                size: 12.5,
                                color: pal.textSecondary,
                              ),
                            ),
                          ),
                        if (!isUser && onSpeak != null)
                          Pressable(
                            onTap: onSpeak,
                            borderRadius: BorderRadius.circular(12),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: pal.tealTint,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.volume_up_rounded,
                                    size: 13,
                                    color: pal.textPrimary,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    'Speak',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: pal.textPrimary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        if (!isUser &&
                            !message.isStreaming &&
                            onSpeakFull != null &&
                            VoiceService.isLongForSpeech(message.text))
                          Pressable(
                            onTap: onSpeakFull,
                            borderRadius: BorderRadius.circular(12),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: pal.cardSubtle,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: pal.border),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.record_voice_over_rounded,
                                    size: 13,
                                    color: pal.textSecondary,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    'Read full answer',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: pal.textPrimary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        if (!isUser &&
                            !message.isStreaming &&
                            message.isIncomplete) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 3),
                            decoration: BoxDecoration(
                              color: pal.cardSubtle,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: AppColors.statusPaused
                                    .withValues(alpha: 0.65),
                              ),
                            ),
                            child: Text(
                              message.incompleteReason ?? 'Incomplete',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: pal.textSecondary,
                              ),
                            ),
                          ),
                          if (onRetry != null)
                            Pressable(
                              onTap: onRetry,
                              borderRadius: BorderRadius.circular(12),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: pal.tealTint,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.refresh_rounded,
                                      size: 13,
                                      color: pal.textPrimary,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      'Retry',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: pal.textPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                        if (!isUser &&
                            !message.isStreaming &&
                            !message.isIncomplete &&
                            showRegenerate &&
                            onRegenerate != null)
                          Pressable(
                            onTap: onRegenerate,
                            borderRadius: BorderRadius.circular(12),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: pal.cardSubtle,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: pal.border),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.refresh_rounded,
                                    size: 13,
                                    color: pal.textSecondary,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    'Regenerate',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: pal.textPrimary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
        ),
        if (message.confirmation != null)
          ConfirmationCard(
            confirmation: message.confirmation!,
            onConfirm: () =>
                onConfirmAction?.call(message.confirmation!.actionId, true),
            onCancel: () =>
                onConfirmAction?.call(message.confirmation!.actionId, false),
          ),
        const SizedBox(height: 6),
      ],
    );

    if (!shouldAnimate) {
      return RepaintBoundary(child: content);
    }
    return RepaintBoundary(
      child: content
          .animate()
          .fadeIn(duration: 260.ms, curve: Curves.easeOutCubic)
          .slideY(begin: 0.04, end: 0, duration: 260.ms, curve: Curves.easeOutCubic),
    );
  }

  static String _cachedLinkify(String input, {required bool cacheResult}) {
    if (!cacheResult || input.length > 4000) {
      return linkifyPlainEntities(input);
    }
    final hit = _linkifyCache.remove(input);
    if (hit != null) {
      _linkifyCache[input] = hit;
      return hit;
    }
    final computed = linkifyPlainEntities(input);
    _linkifyCache[input] = computed;
    if (_linkifyCache.length > _maxLinkifyCacheEntries) {
      _linkifyCache.remove(_linkifyCache.keys.first);
    }
    return computed;
  }

  static IconData _iconForAction(String actionType) {
    switch (actionType) {
      case 'open_ai_setup':
        return Icons.key_rounded;
      case 'open_calendar':
        return Icons.calendar_month_rounded;
      case 'open_tasks':
        return Icons.checklist_rounded;
      case 'undo_todo':
      case 'undo_calendar_event':
        return Icons.undo_rounded;
      case 'open_calendar_permission':
      case 'open_app_settings':
        return Icons.calendar_today_rounded;
      case 'open_device_actions':
        return Icons.phonelink_lock_rounded;
      default:
        return Icons.mail_outline_rounded;
    }
  }
}

class _CodeBlockBuilder extends MarkdownElementBuilder {
  final IkyPalette pal;

  _CodeBlockBuilder({required this.pal});

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    String language = 'code';
    if (element.children != null && element.children!.isNotEmpty) {
      final first = element.children!.first;
      if (first is md.Element) {
        final cls = first.attributes['class'] ?? '';
        if (cls.startsWith('language-') && cls.length > 9) {
          language = cls.substring(9).trim();
        }
      }
    }
    final rawCode = element.textContent.trimRight();
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: pal.cardSubtle,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: pal.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: pal.border)),
            ),
            child: Row(
              children: [
                Text(
                  language,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: pal.textSecondary,
                  ),
                ),
                const Spacer(),
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: rawCode));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Code copied'),
                        duration: Duration(seconds: 1),
                      ),
                    );
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.copy_rounded,
                          size: 13,
                          color: pal.textSecondary,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'Copy code',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: pal.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(12),
            child: SelectableText.rich(
              TextSpan(children: _highlightCodeSpans(rawCode, pal)),
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 12.8,
                height: 1.4,
                color: pal.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  static List<TextSpan> _highlightCodeSpans(String code, IkyPalette pal) {
    final tokenRegex = RegExp(
      r'(#.*$|//.*$|"(?:\\.|[^"])*"|\x27(?:\\.|[^\x27])*\x27|\b(?:final|const|var|void|return|if|else|for|while|await|async|class|def|import|from|function|let|true|false|null)\b|\b\d+(?:\.\d+)?\b)',
      multiLine: true,
    );
    final spans = <TextSpan>[];
    int idx = 0;
    for (final m in tokenRegex.allMatches(code)) {
      if (m.start > idx) {
        spans.add(TextSpan(text: code.substring(idx, m.start)));
      }
      final tok = m.group(0)!;
      Color color;
      if (tok.startsWith('//') || tok.startsWith('#')) {
        color = pal.textTertiary;
      } else if (tok.startsWith('"') || tok.startsWith("'")) {
        color = AppColors.statusActive;
      } else if (RegExp(r'^\d').hasMatch(tok)) {
        color = AppColors.statusPaused;
      } else {
        color = AppColors.pastelPurple;
      }
      spans.add(
        TextSpan(
          text: tok,
          style: TextStyle(color: color, fontWeight: FontWeight.w500),
        ),
      );
      idx = m.end;
    }
    if (idx < code.length) {
      spans.add(TextSpan(text: code.substring(idx)));
    }
    return spans;
  }
}
