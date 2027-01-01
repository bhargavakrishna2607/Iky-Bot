import 'dart:async';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import '../models/chat_message.dart';
import '../models/conversation_summary.dart';
import '../services/diagnostic_log_service.dart';
import '../services/gemini_agent_service.dart';
import '../services/local_db_service.dart';
import '../services/memory_service.dart';
import '../services/safe_logger.dart';
import '../services/voice_service.dart';
import '../utils/latency_tracker.dart';
import '../utils/performance_tracker.dart';
import '../utils/startup_trace.dart';
import 'settings_provider.dart' show ReturnNewChatPolicy;
import 'task_provider.dart';

class ChatProvider extends ChangeNotifier {
  static const String _prefConvKey = 'iky_active_conversation_id';

  final LocalDbService _db;
  final GeminiAgentService _agent;
  final VoiceService _voiceService;
  final TaskProvider _taskProvider;
  final MemoryService? _memoryService;
  final _uuid = const Uuid();
  final bool _skipPlatformInit;
  String Function()? getUserName;
  ReturnNewChatPolicy Function()? getReturnNewChatPolicy;
  void Function(String conversationId)? onConversationActivity;

  final List<ChatMessage> _messages = [];
  List<ConversationSummary> _conversations = [];
  bool _isLoading = false;
  bool _isStreaming = false;
  String? _statusText;
  int _activeTurnId = 0;
  CancellationToken? _activeCancelToken;
  LatencyTrace? _activeTrace;
  String? _activeBotId;
  String? _activeConvId;
  final List<({String text, bool isVoice, Completer<void> done})> _sendQueue = [];
  bool _processingSendQueue = false;
  bool _isInitializing = true;
  String? _conversationId;
  String? _lastResumableConversationId;
  bool _isLiveSessionActive = false;
  bool _openedExplicitConversation = false;
  Future<void>? _initInFlight;

  List<ChatMessage> get messages => List.unmodifiable(_messages);
  List<ConversationSummary> get conversations => List.unmodifiable(_conversations);
  bool get isLoading => _isLoading;
  bool get isStreaming => _isStreaming;
  bool get canStop => _isLoading || _isStreaming || _processingSendQueue;
  String? get statusText => _statusText;
  bool get isLiveSessionActive => _isLiveSessionActive;

  void setLiveSessionActive(bool active) {
    _isLiveSessionActive = active;
  }

  String? get lastResumableConversationId {
    final id = _lastResumableConversationId;
    if (id != null &&
        id != _conversationId &&
        _conversations.any((c) => c.id == id && c.messageCount > 0)) {
      return id;
    }
    return null;
  }

  /// Immediately aborts any in-flight Gemini stream, drains queued prompts,
  /// and converts an active turn into a visible "Stopped" incomplete bubble.
  void cancelActiveRequest({bool markStoppedInChat = true}) {
    final hadPendingWork = _activeCancelToken != null ||
        _isLoading ||
        _isStreaming ||
        _processingSendQueue ||
        _sendQueue.isNotEmpty;
    if (!hadPendingWork) return;

    while (_sendQueue.isNotEmpty) {
      final item = _sendQueue.removeAt(0);
      if (!item.done.isCompleted) {
        item.done.complete();
      }
    }
    _processingSendQueue = false;

    final activeBotId = _activeBotId;
    final activeConvId = _activeConvId ?? _conversationId;
    _activeTurnId++;
    _activeCancelToken?.cancel();
    _activeCancelToken = null;
    _activeBotId = null;
    _activeConvId = null;

    if (_activeTrace != null) {
      _activeTrace!.cancelled = true;
      LatencyTracker.instance.finishTrace(_activeTrace!);
      _activeTrace = null;
    }

    if (markStoppedInChat && activeBotId != null) {
      final idx = _messages.indexWhere((m) => m.id == activeBotId);
      final stoppedMsg = idx != -1
          ? _messages[idx].copyWith(
              isStreaming: false,
              isIncomplete: true,
              incompleteReason: 'Stopped',
            )
          : ChatMessage(
              id: activeBotId,
              text: 'Reply stopped.',
              isUser: false,
              timestamp: DateTime.now(),
              isStreaming: false,
              isIncomplete: true,
              incompleteReason: 'Stopped',
            );
      if (idx != -1) {
        _messages[idx] = stoppedMsg;
      } else {
        _messages.add(stoppedMsg);
      }
      if (activeConvId != null) {
        unawaited(
          _db.addMessage(conversationId: activeConvId, message: stoppedMsg),
        );
      }
    }

    unawaited(_voiceService.stopSpeaking());
    _isLoading = false;
    _isStreaming = false;
    _statusText = null;
    notifyListeners();
  }
  bool get isInitializing => _isInitializing;
  String? get conversationId => _conversationId;

  ChatProvider({
    required LocalDbService db,
    required GeminiAgentService agent,
    required VoiceService voiceService,
    required TaskProvider taskProvider,
    MemoryService? memoryService,
    this.getUserName,
    bool skipPlatformInit = false,
    bool autoInit = true,
  }) : _db = db,
        _agent = agent,
        _voiceService = voiceService,
        _taskProvider = taskProvider,
        _memoryService = memoryService,
        _skipPlatformInit = skipPlatformInit {
    if (skipPlatformInit) {
      _isInitializing = false;
      _addWelcomeGreeting();
    } else if (autoInit) {
      initialize();
    }
  }

  Future<void> initialize() {
    if (_initInFlight != null) return _initInFlight!;
    final f = _initializeImpl();
    _initInFlight = f;
    return f.whenComplete(() {
      if (identical(_initInFlight, f)) {
        _initInFlight = null;
      }
    });
  }

  Future<void> _initializeImpl() async {
    _isInitializing = true;
    notifyListeners();

    try {
      String? savedId;
      if (!_skipPlatformInit) {
        final prefs = await SharedPreferences.getInstance();
        savedId = prefs.getString(_prefConvKey);
      }

      _conversations = (await _db.listConversations())
          .where((c) => c.messageCount > 0)
          .toList();
      unawaited(_db.pruneEmptyConversations());

      final policy =
          getReturnNewChatPolicy?.call() ?? ReturnNewChatPolicy.after2Minutes;
      final hasSaved =
          savedId != null && _conversations.any((c) => c.id == savedId);
      final candidatePrevId = hasSaved
          ? savedId
          : (_conversations.isNotEmpty ? _conversations.first.id : null);

      if (policy == ReturnNewChatPolicy.never || _openedExplicitConversation) {
        if (candidatePrevId != null) {
          _conversationId = candidatePrevId;
          if (!hasSaved) {
            await _persistActiveId(_conversationId!);
          }
        }
      } else {
        // Fresh app launch starts a new empty chat without inserting a DB row.
        _conversationId = null;
        _lastResumableConversationId = candidatePrevId;
      }

      _messages.clear();
      if (_conversationId != null) {
        final history = await _db.getConversationMessages(_conversationId!);
        if (history.isNotEmpty) {
          _addMessagesDeduplicated(history);
        } else {
          _addWelcomeGreeting();
        }
      } else {
        _addWelcomeGreeting();
      }
      StartupTrace.instance.mark('chat_init', detail: 'msgs=${_messages.length}');
    } catch (_) {
      if (_messages.isEmpty) _addWelcomeGreeting();
    } finally {
      _isInitializing = false;
      notifyListeners();
    }
  }

  void _addMessagesDeduplicated(List<ChatMessage> history) {
    bool seenWelcome = false;
    for (final m in history) {
      if (m.id == 'welcome_1') {
        if (seenWelcome) continue;
        seenWelcome = true;
      }
      _messages.add(m);
    }
  }

  Future<void> _persistActiveId(String id) async {
    if (_skipPlatformInit) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefConvKey, id);
    } catch (_) {}
  }

  String _safeName() => (getUserName?.call() ?? '').trim();

  String _welcomeText() {
    final n = _safeName();
    return n.isNotEmpty
        ? "Hey $n, I'm here. Ask me about your schedule, tasks, unread emails, or anything else you need."
        : "Hi, I'm Iky. Ask me about your schedule, tasks, unread emails, or anything else you need.";
  }

  void _addWelcomeGreeting() {
    if (_messages.any((m) => m.id == 'welcome_1')) return;
    _messages.add(
      ChatMessage(
        id: 'welcome_1',
        text: _welcomeText(),
        isUser: false,
        timestamp: DateTime.now(),
      ),
    );
  }

  void refreshGreetingIfApplicable() {
    if (_messages.length == 1 && _messages.first.id == 'welcome_1') {
      _messages[0] = ChatMessage(
        id: 'welcome_1',
        text: _welcomeText(),
        isUser: false,
        timestamp: _messages.first.timestamp,
      );
      notifyListeners();
    }
  }

  Future<void> refreshConversations() async {
    _conversations = (await _db.listConversations())
        .where((c) => c.messageCount > 0)
        .toList();
    if (_lastResumableConversationId != null &&
        !_conversations.any((c) => c.id == _lastResumableConversationId)) {
      _lastResumableConversationId = null;
    }
    notifyListeners();
  }

  /// On-device message search across all stored chats (`%` and `_` literal).
  Future<Map<String, String>> searchConversationMessages(String query) {
    return _db.searchConversationMessages(query);
  }

  /// Reloads the active conversation from SQLite (e.g. to show background reminder logs).
  Future<void> reloadActiveConversation({bool openLatestIfNone = false}) async {
    if (_isLoading || _isStreaming) return;
    try {
      String? targetId = _conversationId;
      if (openLatestIfNone) {
        _openedExplicitConversation = true;
        if (!_skipPlatformInit) {
          final prefs = await SharedPreferences.getInstance();
          targetId ??= prefs.getString(_prefConvKey);
        }
      }
      _conversations = (await _db.listConversations())
          .where((c) => c.messageCount > 0)
          .toList();
      if (openLatestIfNone &&
          (targetId == null ||
              targetId.isEmpty ||
              !_conversations.any((c) => c.id == targetId)) &&
          _conversations.isNotEmpty) {
        targetId = _conversations.first.id;
      }
      if (targetId != null &&
          targetId.isNotEmpty &&
          _conversations.any((c) => c.id == targetId)) {
        _conversationId = targetId;
        final history = await _db.getConversationMessages(targetId);
        if (history.isNotEmpty) {
          _messages
            ..clear()
            ..addAll(history);
        }
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> selectConversation(String convId, {bool explicit = true}) async {
    cancelActiveRequest();
    if (explicit) _openedExplicitConversation = true;
    _conversationId = convId;
    _isLoading = true;
    notifyListeners();

    try {
      await _persistActiveId(convId);
      final history = await _db.getConversationMessages(convId);
      _messages.clear();
      if (history.isNotEmpty) {
        _messages.addAll(history);
      } else {
        _addWelcomeGreeting();
      }
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> continueLastChat() async {
    final target = lastResumableConversationId;
    if (target == null) return;
    await selectConversation(target);
  }

  Future<bool> applyNewChatOnReturnIfNeeded({
    required ReturnNewChatPolicy policy,
    Duration? backgroundElapsed,
    bool hasPendingNotificationOpen = false,
  }) async {
    if (canStop ||
        _voiceService.isListening ||
        _isLiveSessionActive ||
        hasPendingNotificationOpen ||
        _openedExplicitConversation) {
      return false;
    }

    final shouldReset = switch (policy) {
      ReturnNewChatPolicy.immediately => backgroundElapsed != null,
      ReturnNewChatPolicy.after2Minutes =>
        backgroundElapsed != null && backgroundElapsed >= const Duration(minutes: 2),
      ReturnNewChatPolicy.after15Minutes =>
        backgroundElapsed != null && backgroundElapsed >= const Duration(minutes: 15),
      ReturnNewChatPolicy.never => false,
    };
    if (!shouldReset) return false;

    final hasContent = _conversationId != null ||
        _messages.any((m) => m.id != 'welcome_1');
    if (!hasContent) return false;

    final prevConvId = _conversationId;
    final prevMsgs = List<ChatMessage>.from(_messages);
    if (prevMsgs.where((m) => m.isUser).length >= 2) {
      unawaited(_extractFromMessages(prevConvId, prevMsgs));
    }
    if (prevConvId != null) {
      await refreshConversations();
      if (_conversations.any((c) => c.id == prevConvId && c.messageCount > 0)) {
        _lastResumableConversationId = prevConvId;
      }
    }

    _conversationId = null;
    _openedExplicitConversation = false;
    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_prefConvKey);
      } catch (_) {}
    }
    _messages.clear();
    _addWelcomeGreeting();
    notifyListeners();
    return true;
  }

  Future<void> _extractFromMessages(
    String? convId,
    List<ChatMessage> msgs,
  ) async {
    if (_memoryService == null || convId == null || convId.isEmpty) return;
    try {
      final summary = await _db.getConversationSummary(convId);
      await _memoryService!.extractAndSummarize(
        conversationId: convId,
        messages: msgs,
        existingSummary: summary,
      );
    } catch (_) {}
  }

  Future<void> startNewChat() async {
    cancelActiveRequest(markStoppedInChat: false);
    final prevConvId = _conversationId;
    final prevMsgs = List<ChatMessage>.from(_messages);
    if (prevMsgs.where((m) => m.isUser).length >= 2) {
      unawaited(_extractFromMessages(prevConvId, prevMsgs));
    }
    if (prevConvId != null &&
        _conversations.any((c) => c.id == prevConvId && c.messageCount > 0)) {
      _lastResumableConversationId = prevConvId;
    }
    _conversationId = null;
    _openedExplicitConversation = false;
    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_prefConvKey);
      } catch (_) {}
    }
    _messages.clear();
    _addWelcomeGreeting();
    notifyListeners();
  }

  Future<void> editAndResendMessage(
    String messageId,
    String editedText,
  ) async {
    final clean = editedText.trim();
    if (clean.isEmpty) return;
    final idx = _messages.indexWhere((m) => m.id == messageId);
    if (idx == -1 || !_messages[idx].isUser) return;

    final wasVoice = _messages[idx].isVoice;
    cancelActiveRequest(markStoppedInChat: false);

    final idsToRemove =
        _messages.sublist(idx).map((m) => m.id).where((id) => id != 'welcome_1').toList();
    _messages.removeRange(idx, _messages.length);
    if (_messages.isEmpty) _addWelcomeGreeting();
    notifyListeners();

    if (_conversationId != null && idsToRemove.isNotEmpty) {
      await _db.deleteMessagesByIds(
        conversationId: _conversationId!,
        messageIds: idsToRemove,
      );
      if (!await _convStillExists(_conversationId!)) {
        _conversationId = null;
      }
      await refreshConversations();
    }

    await sendMessage(clean, isVoice: wasVoice);
  }

  Future<void> regenerateLastReply({String? assistantMessageId}) async {
    int targetIdx;
    if (assistantMessageId != null) {
      targetIdx = _messages.indexWhere((m) => m.id == assistantMessageId);
    } else {
      targetIdx = _messages.lastIndexWhere((m) => !m.isUser && m.id != 'welcome_1');
    }
    if (targetIdx <= 0) return;

    int userIdx = -1;
    for (int i = targetIdx - 1; i >= 0; i--) {
      if (_messages[i].isUser) {
        userIdx = i;
        break;
      }
    }
    if (userIdx == -1) return;

    final userText = _messages[userIdx].text;
    final wasVoice = _messages[userIdx].isVoice;
    cancelActiveRequest(markStoppedInChat: false);

    final idsToRemove = _messages
        .sublist(userIdx)
        .map((m) => m.id)
        .where((id) => id != 'welcome_1')
        .toList();
    _messages.removeRange(userIdx, _messages.length);
    if (_messages.isEmpty) _addWelcomeGreeting();
    notifyListeners();

    if (_conversationId != null && idsToRemove.isNotEmpty) {
      await _db.deleteMessagesByIds(
        conversationId: _conversationId!,
        messageIds: idsToRemove,
      );
      if (!await _convStillExists(_conversationId!)) {
        _conversationId = null;
      }
      await refreshConversations();
    }

    await sendMessage(userText, isVoice: wasVoice);
  }

  Future<void> deleteMessage(String messageId) async {
    if (messageId == 'welcome_1') return;
    final idx = _messages.indexWhere((m) => m.id == messageId);
    if (idx == -1) return;

    _messages.removeAt(idx);
    if (_messages.isEmpty) _addWelcomeGreeting();
    notifyListeners();

    if (_conversationId != null) {
      await _db.deleteMessage(
        conversationId: _conversationId!,
        messageId: messageId,
      );
      if (!await _convStillExists(_conversationId!)) {
        _conversationId = null;
      }
      await refreshConversations();
    }
  }

  Future<bool> _convStillExists(String convId) async {
    final list = await _db.listConversations();
    return list.any((c) => c.id == convId);
  }

  Future<void> deleteConversation(String convId) async {
    await _db.deleteConversation(convId);
    _conversations.removeWhere((c) => c.id == convId);
    if (_lastResumableConversationId == convId) {
      _lastResumableConversationId = null;
    }

    if (_conversationId == convId) {
      if (_conversations.isNotEmpty) {
        await selectConversation(_conversations.first.id, explicit: false);
      } else {
        _conversationId = null;
        if (!_skipPlatformInit) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.remove(_prefConvKey);
        }
        _messages.clear();
        _addWelcomeGreeting();
      }
    }
    notifyListeners();
  }

  Future<void> clearAllChats() async {
    cancelActiveRequest();
    // Extract durable facts from active chat / rolling summary before clearing messages.
    await _extractFromMessages(_conversationId, List<ChatMessage>.from(_messages));
    final ids = _conversations.map((c) => c.id).toList();
    for (final id in ids) {
      await _db.deleteConversation(id);
    }
    _conversations = [];
    _conversationId = null;
    if (!_skipPlatformInit) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_prefConvKey);
      } catch (_) {}
    }
    _messages.clear();
    _addWelcomeGreeting();
    notifyListeners();
  }

  void resetAfterDataWipe() {
    cancelActiveRequest(markStoppedInChat: false);
    _conversations = [];
    _conversationId = null;
    _isLoading = false;
    _isStreaming = false;
    _statusText = null;
    _messages.clear();
    _addWelcomeGreeting();
    notifyListeners();
  }

  /// Retries an incomplete or failed assistant bubble in place.
  Future<void> retryMessage(String assistantMessageId) async {
    await regenerateLastReply(assistantMessageId: assistantMessageId);
  }

  /// Sends a chat message. If another reply is currently in progress, queues
  /// this turn sequentially so neither message is silently dropped.
  Future<void> sendMessage(String text, {bool isVoice = false}) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;

    final completer = Completer<void>();
    _sendQueue.add((text: trimmed, isVoice: isVoice, done: completer));
    if (!_processingSendQueue) {
      unawaited(_drainSendQueue());
    }
    return completer.future;
  }

  Future<void> _drainSendQueue() async {
    if (_processingSendQueue) return;
    _processingSendQueue = true;
    try {
      while (_sendQueue.isNotEmpty) {
        final next = _sendQueue.removeAt(0);
        try {
          await _executeSend(next.text, isVoice: next.isVoice);
        } finally {
          if (!next.done.isCompleted) {
            next.done.complete();
          }
        }
      }
    } finally {
      _processingSendQueue = false;
      if (!_isLoading && !_isStreaming) {
        notifyListeners();
      }
    }
  }

  Future<void> _executeSend(String trimmed, {bool isVoice = false}) async {
    final turnId = ++_activeTurnId;
    final cancelToken = CancellationToken();
    _activeCancelToken = cancelToken;

    final userMsg = ChatMessage(
      id: _uuid.v4(),
      text: trimmed,
      isUser: true,
      timestamp: DateTime.now(),
      isVoice: isVoice,
    );

    _messages.add(userMsg);
    _isLoading = true;
    _isStreaming = false;
    _statusText = 'Iky is replying...';
    notifyListeners();

    final botId = _uuid.v4();
    _activeBotId = botId;
    final trace = LatencyTracker.instance.startTrace(botId);
    _activeTrace = trace;
    int? botIndex;
    final tokenBuf = StringBuffer();
    int spokenCursor = 0;
    int spokenCharsEnqueued = 0;
    final shouldSpeak = _voiceService.readUpdatesAloud || isVoice;

    try {
      String? convId;
      try {
        convId = await _db.ensureConversation(_conversationId);
        if (cancelToken.isCancelled || turnId != _activeTurnId) return;
        _activeConvId = convId;
        if (_conversationId != convId) {
          _conversationId = convId;
          await _persistActiveId(convId);
        }
      } catch (dbErr) {
        final safeDbErr = SafeLogger.redact('${dbErr.runtimeType}: $dbErr');
        DiagnosticLogService.instance
            .log('Chat', 'ensureConversation failed (continuing turn): $safeDbErr');
      }

      final priorHistory = _messages
          .where((m) =>
              m.id != userMsg.id &&
              m.id != botId &&
              m.id != 'welcome_1' &&
              !m.isIncomplete &&
              !m.isStreaming)
          .toList();

      if (convId != null) {
        try {
          await _db.addMessage(conversationId: convId, message: userMsg);
          _openedExplicitConversation = false;
          onConversationActivity?.call(convId);
        } catch (dbErr) {
          final safeDbErr = SafeLogger.redact('${dbErr.runtimeType}: $dbErr');
          DiagnosticLogService.instance
              .log('Chat', 'addMessage(user) failed (continuing turn): $safeDbErr');
        }
      }
      if (cancelToken.isCancelled || turnId != _activeTurnId) return;

      AgentResponse? finalResponse;
      bool resetVoiceQueue = true;
      final streamNotifySw = Stopwatch()..start();
      int lastStreamUiNotifyMs = -100;
      PerformanceTracker.instance.setInteraction(
        'streaming',
        ttl: const Duration(seconds: 3),
      );

      await for (final ev in _agent.streamMessage(
        userMessage: trimmed,
        history: priorHistory,
        conversationId: convId,
        cancelToken: cancelToken,
        trace: trace,
      )) {
        if (cancelToken.isCancelled || turnId != _activeTurnId) return;

        if (ev.statusText != null && ev.statusText!.isNotEmpty) {
          _statusText = ev.statusText;
          notifyListeners();
        }
        if (ev.tokenDelta != null && ev.tokenDelta!.isNotEmpty) {
          tokenBuf.write(ev.tokenDelta);
          _isLoading = false;
          _isStreaming = true;
          _statusText = null;
          PerformanceTracker.instance.setInteraction(
            'streaming',
            ttl: const Duration(seconds: 3),
          );

          final isFirstToken = botIndex == null;
          final streamingMsg = ChatMessage(
            id: botId,
            text: tokenBuf.toString(),
            isUser: false,
            timestamp: DateTime.now(),
            isStreaming: true,
          );
          if (isFirstToken) {
            _messages.add(streamingMsg);
            botIndex = _messages.length - 1;
            lastStreamUiNotifyMs = streamNotifySw.elapsedMilliseconds;
            notifyListeners();
          } else {
            _messages[botIndex] = streamingMsg;
            final nowMs = streamNotifySw.elapsedMilliseconds;
            // Throttle intermediate Markdown rebuilds to ~40 fps (24ms) so scrolling & rendering stay smooth.
            if (nowMs - lastStreamUiNotifyMs >= 24) {
              lastStreamUiNotifyMs = nowMs;
              notifyListeners();
            }
          }

          // Stream finished sentences straight into ElevenLabs audio playback!
          if (shouldSpeak &&
              (!_voiceService.shortSummaryMode ||
                  spokenCharsEnqueued < VoiceService.shortSpeechMaxChars)) {
            final soFar = tokenBuf.toString();
            final remaining = soFar.substring(spokenCursor);
            final endMatch = RegExp(r'[.!?](?:\s|$)').firstMatch(remaining);
            if (endMatch != null) {
              final sentence = remaining.substring(0, endMatch.end).trim();
              spokenCursor += endMatch.end;
              if (sentence.isNotEmpty) {
                spokenCharsEnqueued += sentence.length;
                unawaited(_voiceService.enqueueSentences(
                  [sentence],
                  resetQueue: resetVoiceQueue,
                  trace: trace,
                ));
                resetVoiceQueue = false;
              }
            }
          }
        }
        if (ev.finalResponse != null) {
          finalResponse = ev.finalResponse;
        }
      }

      if (cancelToken.isCancelled || turnId != _activeTurnId) return;

      final n = _safeName();
      final who = n.isNotEmpty ? ', $n' : '';
      final replyText = finalResponse?.reply ?? tokenBuf.toString().trim();
      final botMsg = ChatMessage(
        id: botId,
        text: replyText.isNotEmpty
            ? replyText
            : "Sorry$who — I didn't quite catch that.",
        isUser: false,
        timestamp: DateTime.now(),
        confirmation: finalResponse?.confirmation,
        isIncomplete: finalResponse?.isIncomplete ?? false,
        incompleteReason: finalResponse?.incompleteReason,
        actionType: finalResponse?.actionType,
        actionLabel: finalResponse?.actionLabel,
        secondaryActionType: finalResponse?.secondaryActionType,
        secondaryActionLabel: finalResponse?.secondaryActionLabel,
        actionPayload: finalResponse?.actionPayload,
      );

      if (botIndex == null) {
        _messages.add(botMsg);
      } else {
        _messages[botIndex] = botMsg;
      }

      if (convId != null) {
        try {
          await _db.addMessage(conversationId: convId, message: botMsg);
        } catch (dbErr) {
          DiagnosticLogService.instance.log(
            'Chat',
            'addMessage(bot) failed: ${SafeLogger.redact('${dbErr.runtimeType}: $dbErr')}',
          );
        }
      }

      final userTurns = _messages.where((m) => m.isUser).length;
      if (convId != null && userTurns > 0 && userTurns % 6 == 0) {
        unawaited(_extractFromMessages(convId, List<ChatMessage>.from(_messages)));
      }

      if (finalResponse?.tasksModified == true) {
        await _taskProvider.loadTasks();
      }
      await refreshConversations();

      if (shouldSpeak && botMsg.text.isNotEmpty && !cancelToken.isCancelled) {
        final leftover = botMsg.text.length > spokenCursor
            ? botMsg.text.substring(spokenCursor).trim()
            : '';
        if (resetVoiceQueue) {
          unawaited(_voiceService.speak(botMsg.text, trace: trace));
        } else if (leftover.isNotEmpty &&
            (!_voiceService.shortSummaryMode ||
                spokenCharsEnqueued < VoiceService.shortSpeechMaxChars)) {
          unawaited(_voiceService.enqueueSentences(
            VoiceService.splitSentences(VoiceService.prepareForSpeech(leftover)),
            resetQueue: false,
            trace: trace,
          ));
        }
      }
    } catch (e, st) {
      if (cancelToken.isCancelled || turnId != _activeTurnId) return;
      final safeErr = SafeLogger.redact('${e.runtimeType}: $e');
      DiagnosticLogService.instance.log('Chat', 'sendMessage failed: $safeErr');
      SafeLogger.warn('Chat', 'sendMessage exception: $safeErr\n$st');
      final friendlyText = LocalDbService.isDatabaseClosedException(e)
          ? "I lost touch with your saved items for a second — please try again."
          : "Something went wrong while answering that — please try again in a moment.";
      final errMsg = ChatMessage(
        id: botId,
        text: friendlyText,
        isUser: false,
        timestamp: DateTime.now(),
        isIncomplete: true,
        incompleteReason: 'Failed',
      );
      if (botIndex == null) {
        _messages.add(errMsg);
      } else {
        _messages[botIndex] = errMsg;
      }
    } finally {
      if (turnId == _activeTurnId) {
        _activeCancelToken = null;
        _activeBotId = null;
        _activeConvId = null;
        _isLoading = false;
        _isStreaming = false;
        _statusText = null;
        if (_activeTrace?.turnId == trace.turnId) {
          LatencyTracker.instance.finishTrace(trace);
          _activeTrace = null;
        }
        notifyListeners();
      }
    }
  }

  Future<void> resolveConfirmation(
    String messageId,
    String actionId,
    bool confirm,
  ) async {
    _isLoading = true;
    notifyListeners();

    try {
      final res = await _agent.resolveConfirmation(
        actionId: actionId,
        confirm: confirm,
      );

      final msgIdx = _messages.indexWhere((m) => m.id == messageId);
      if (msgIdx != -1 && _messages[msgIdx].confirmation != null) {
        final orig = _messages[msgIdx].confirmation!;
        final updatedConf = ActionConfirmation(
          actionId: orig.actionId,
          actionType: orig.actionType,
          title: orig.title,
          summary: orig.summary,
          payload: orig.payload,
          isConfirmed: confirm,
          isCancelled: !confirm,
        );
        final prev = _messages[msgIdx];
        _messages[msgIdx] = ChatMessage(
          id: prev.id,
          text: prev.text,
          isUser: prev.isUser,
          timestamp: prev.timestamp,
          confirmation: updatedConf,
          isVoice: prev.isVoice,
        );
        await _db.updateMessageConfirmation(messageId, updatedConf);
      }

      final followUp = ChatMessage(
        id: _uuid.v4(),
        text: (res['message'] ?? (confirm ? 'Done.' : 'Cancelled.')).toString(),
        isUser: false,
        timestamp: DateTime.now(),
      );
      _messages.add(followUp);
      if (_conversationId != null) {
        await _db.addMessage(conversationId: _conversationId!, message: followUp);
      }
      if (res['tasks_modified'] == true) {
        await _taskProvider.loadTasks();
      }
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<Map<String, dynamic>> undoCalendarEvent(String messageId) async {
    final msgIdx = _messages.indexWhere((m) => m.id == messageId);
    if (msgIdx == -1) {
      return {'ok': false, 'reason': 'Message not found.'};
    }
    final msg = _messages[msgIdx];
    final payload = msg.actionPayload ?? const <String, dynamic>{};
    final calId = (payload['calendar_id'] ?? '').toString();
    final eventId = (payload['id'] ?? payload['event_id'] ?? '').toString();
    final title = (payload['title'] ?? 'event').toString();
    if (calId.isEmpty || eventId.isEmpty) {
      return {'ok': false, 'reason': 'Missing calendar event reference.'};
    }

    final res = await _agent.undoCreatedCalendarEvent(
      calendarId: calId,
      eventId: eventId,
    );
    if (res['ok'] == true) {
      final updatedText = 'Removed **$title** from your calendar.';
      _messages[msgIdx] = ChatMessage(
        id: msg.id,
        text: updatedText,
        isUser: msg.isUser,
        timestamp: msg.timestamp,
        isVoice: msg.isVoice,
        toolCalls: msg.toolCalls,
      );
      await _db.updateMessageActionState(
        messageId,
        text: updatedText,
      );
      await _taskProvider.loadTasks();
      notifyListeners();
    }
    return res;
  }

  Future<bool> openCalendarApp({int? startMs}) {
    final dt = startMs != null && startMs > 0
        ? DateTime.fromMillisecondsSinceEpoch(startMs)
        : null;
    return _agent.openSystemCalendar(at: dt);
  }

  Future<Map<String, dynamic>> undoCreatedTodo(String messageId) async {
    final msgIdx = _messages.indexWhere((m) => m.id == messageId);
    if (msgIdx == -1) {
      return {'ok': false, 'reason': 'Message not found.'};
    }
    final msg = _messages[msgIdx];
    final payload = msg.actionPayload ?? const <String, dynamic>{};
    final todoId = (payload['id'] ?? '').toString();
    final title = (payload['title'] ?? 'to-do').toString();
    if (todoId.isEmpty) {
      return {'ok': false, 'reason': 'Missing to-do reference.'};
    }
    final ok = await _agent.undoCreatedTodo(todoId);
    if (ok) {
      final updatedText = 'Removed **$title** from your to-do list.';
      _messages[msgIdx] = ChatMessage(
        id: msg.id,
        text: updatedText,
        isUser: msg.isUser,
        timestamp: msg.timestamp,
        isVoice: msg.isVoice,
        toolCalls: msg.toolCalls,
      );
      await _db.updateMessageActionState(messageId, text: updatedText);
      await _taskProvider.loadTasks();
      notifyListeners();
      return {'ok': true, 'id': todoId};
    }
    return {'ok': false, 'reason': 'Could not remove to-do.'};
  }
}
