import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:provider/provider.dart';
import '../models/chat_message.dart';
import '../providers/settings_provider.dart';
import '../services/voice_service.dart';
import '../theme/app_colors.dart';
import '../utils/time_formatter.dart';
import 'confirmation_card.dart';
import 'pressable.dart';

class ChatBubble extends StatelessWidget {
  static final Set<String> _animatedMessageIds = <String>{};

  final ChatMessage message;
  final Function(String actionId, bool confirm)? onConfirmAction;
  final void Function(String actionType, ChatMessage message)? onActionLink;
  final VoidCallback? onSpeak;
  final VoidCallback? onSpeakFull;

  const ChatBubble({
    super.key,
    required this.message,
    this.onConfirmAction,
    this.onActionLink,
    this.onSpeak,
    this.onSpeakFull,
  });

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final isUser = message.isUser;
    final disableAnims = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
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
                  boxShadow: const [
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
                          height: 1.4,
                          color: pal.userBubbleText,
                        ),
                      )
                    else
                      MarkdownBody(
                        data: message.text,
                        shrinkWrap: true,
                        selectable: false,
                        styleSheet: MarkdownStyleSheet(
                          p: TextStyle(
                            fontSize: 14.8,
                            height: 1.45,
                            color: pal.textPrimary,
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
                            fontSize: 13.5,
                          ),
                          horizontalRuleDecoration: BoxDecoration(
                            border: Border(
                              top: BorderSide(color: pal.border, width: 1),
                            ),
                          ),
                        ),
                      ),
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
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: pal.tealTint,
                                borderRadius: BorderRadius.circular(10),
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
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: pal.cardSubtle,
                                borderRadius: BorderRadius.circular(10),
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
                      ],
                    ),
                  ],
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
          .fadeIn(duration: 180.ms, curve: Curves.easeOut)
          .slideY(begin: 0.05, end: 0, duration: 190.ms, curve: Curves.easeOut),
    );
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
      default:
        return Icons.mail_outline_rounded;
    }
  }
}
