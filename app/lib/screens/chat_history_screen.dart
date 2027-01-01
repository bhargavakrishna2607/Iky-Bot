import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../providers/chat_provider.dart';
import '../services/local_db_service.dart';
import '../theme/app_colors.dart';
import '../widgets/pressable.dart';

class ChatHistoryScreen extends StatefulWidget {
  const ChatHistoryScreen({super.key});

  @override
  State<ChatHistoryScreen> createState() => _ChatHistoryScreenState();
}

class _ChatHistoryScreenState extends State<ChatHistoryScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  Map<String, String> _messageSnippets = const {};
  Timer? _searchDebounce;
  int _searchGen = 0;

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value, ChatProvider chatProvider) {
    setState(() => _query = value);
    _searchDebounce?.cancel();
    final gen = ++_searchGen;
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      setState(() => _messageSnippets = const {});
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 140), () async {
      final hits = await chatProvider.searchConversationMessages(trimmed);
      if (!mounted || gen != _searchGen) return;
      setState(() => _messageSnippets = hits);
    });
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final chatProvider = context.watch<ChatProvider>();
    final nonEmpty =
        chatProvider.conversations.where((c) => c.messageCount > 0).toList();
    final qLow = _query.trim().toLowerCase();
    final conversations = qLow.isEmpty
        ? nonEmpty
        : nonEmpty.where((c) {
            final t = LocalDbService.plainTextTitle(c.title).toLowerCase();
            final last = LocalDbService.plainTextPreview(c.lastMessage ?? '')
                .toLowerCase();
            return t.contains(qLow) ||
                last.contains(qLow) ||
                _messageSnippets.containsKey(c.id);
          }).toList();

    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        title: Text(
          'Conversations',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w700,
            color: pal.textPrimary,
          ),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: ElevatedButton.icon(
              onPressed: () async {
                await chatProvider.startNewChat();
                if (context.mounted) Navigator.pop(context);
              },
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('New chat'),
              style: ElevatedButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                textStyle:
                    const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (nonEmpty.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 6, 18, 6),
                child: TextField(
                  controller: _searchController,
                  onChanged: (v) => _onSearchChanged(v, chatProvider),
                  decoration: InputDecoration(
                    hintText: 'Search conversations...',
                    prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    suffixIcon: _query.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.close_rounded, size: 18),
                            onPressed: () {
                              _searchController.clear();
                              _onSearchChanged('', chatProvider);
                            },
                          )
                        : null,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    filled: true,
                    fillColor: pal.card,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(18),
                      borderSide: BorderSide(color: pal.border),
                    ),
                  ),
                ),
              ),
            Expanded(
              child: conversations.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(28),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(18),
                              decoration: BoxDecoration(
                                color: pal.tealTint,
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.chat_bubble_outline_rounded,
                                size: 36,
                                color: pal.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 16),
                            Text(
                              qLow.isNotEmpty
                                  ? 'No matching conversations'
                                  : 'No conversations yet',
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w600,
                                color: pal.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              qLow.isNotEmpty
                                  ? 'Try a different keyword or clear search.'
                                  : 'Your chats will appear here automatically.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 14,
                                color: pal.textSecondary,
                              ),
                            ),
                            if (qLow.isEmpty) ...[
                              const SizedBox(height: 20),
                              ElevatedButton(
                                onPressed: () async {
                                  await chatProvider.startNewChat();
                                  if (context.mounted) Navigator.pop(context);
                                },
                                child: const Text('+ Start New Chat'),
                              ),
                            ],
                          ],
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 10,
                      ),
                      itemCount: conversations.length,
                      itemBuilder: (context, index) {
                        final conv = conversations[index];
                        final isActive = conv.id == chatProvider.conversationId;
                        final dateStr = DateFormat('MMM d • h:mm a')
                            .format(conv.updatedAt.toLocal());
                        final cleanTitle =
                            LocalDbService.plainTextTitle(conv.title);
                        final matchSnippet =
                            qLow.isNotEmpty ? _messageSnippets[conv.id] : null;
                        final cleanLast = (matchSnippet != null &&
                                matchSnippet.isNotEmpty)
                            ? matchSnippet
                            : (conv.lastMessage != null
                                ? LocalDbService.plainTextPreview(
                                    conv.lastMessage!)
                                : null);

                        final card = Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          decoration: BoxDecoration(
                            color: isActive ? pal.tealTint : pal.card,
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color:
                                  isActive ? AppColors.pastelTeal : pal.border,
                              width: isActive ? 1.5 : 1,
                            ),
                          ),
                          child: Pressable(
                            borderRadius: BorderRadius.circular(20),
                            onTap: () async {
                              await chatProvider.selectConversation(conv.id);
                              if (context.mounted) Navigator.pop(context);
                            },
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      color:
                                          isActive ? pal.card : pal.yellowTint,
                                      shape: BoxShape.circle,
                                    ),
                                    child: Icon(
                                      Icons.chat_rounded,
                                      size: 18,
                                      color: pal.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          cleanTitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 15.5,
                                            fontWeight: FontWeight.w600,
                                            color: pal.textPrimary,
                                          ),
                                        ),
                                        if (cleanLast != null &&
                                            cleanLast.isNotEmpty) ...[
                                          const SizedBox(height: 4),
                                          Text(
                                            cleanLast,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 13.5,
                                              color: pal.textSecondary,
                                            ),
                                          ),
                                        ],
                                        const SizedBox(height: 6),
                                        Text(
                                          '$dateStr • ${conv.messageCount} msgs',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: pal.textTertiary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    icon: Icon(
                                      Icons.delete_outline_rounded,
                                      color: pal.textSecondary,
                                      size: 20,
                                    ),
                                    tooltip: 'Delete',
                                    onPressed: () {
                                      chatProvider.deleteConversation(conv.id);
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );

                        return Dismissible(
                          key: ValueKey<String>('conv_${conv.id}'),
                          direction: DismissDirection.endToStart,
                          background: Container(
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.only(right: 20),
                            alignment: Alignment.centerRight,
                            decoration: BoxDecoration(
                              color: AppColors.danger.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Icon(
                              Icons.delete_outline_rounded,
                              color: AppColors.danger,
                            ),
                          ),
                          onDismissed: (_) =>
                              chatProvider.deleteConversation(conv.id),
                          child: card
                              .animate()
                              .fadeIn(delay: (index * 35).ms, duration: 200.ms)
                              .slideY(begin: 0.05, end: 0),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
