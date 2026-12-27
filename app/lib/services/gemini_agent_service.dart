import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show VoidCallback, visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import '../models/chat_message.dart';
import '../models/memory_item.dart';
import '../models/scheduled_task.dart';
import '../models/todo_item.dart';
import '../utils/latency_tracker.dart';
import '../utils/time_formatter.dart';
import 'briefing_service.dart';
import 'calendar_service.dart';
import 'device_action_service.dart';
import 'diagnostic_log_service.dart';
import 'email_service.dart';
import 'local_db_service.dart';
import 'local_notification_service.dart';
import 'secret_store_service.dart';
export 'secret_store_service.dart' show ApiKeyVerifyResult;
import 'voice_service.dart';
import 'web_search_service.dart';

class AgentResponse {
  final String reply;
  final List<String> toolCalls;
  final ActionConfirmation? confirmation;
  final bool tasksModified;
  final int? firstTokenMs;
  final bool isIncomplete;
  final String? incompleteReason;
  final String? finishReason;
  final int? promptTokens;
  final int? candidatesTokens;
  final int? thoughtsTokens;
  final String? actionType;
  final String? actionLabel;
  final String? secondaryActionType;
  final String? secondaryActionLabel;
  final Map<String, dynamic>? actionPayload;

  AgentResponse({
    required this.reply,
    this.toolCalls = const [],
    this.confirmation,
    this.tasksModified = false,
    this.firstTokenMs,
    this.isIncomplete = false,
    this.incompleteReason,
    this.finishReason,
    this.promptTokens,
    this.candidatesTokens,
    this.thoughtsTokens,
    this.actionType,
    this.actionLabel,
    this.secondaryActionType,
    this.secondaryActionLabel,
    this.actionPayload,
  });
}

class AgentStreamEvent {
  final String? tokenDelta;
  final String? statusText;
  final AgentResponse? finalResponse;

  AgentStreamEvent.token(this.tokenDelta)
      : statusText = null,
        finalResponse = null;
  AgentStreamEvent.status(this.statusText)
      : tokenDelta = null,
        finalResponse = null;
  AgentStreamEvent.done(this.finalResponse)
      : tokenDelta = null,
        statusText = null;
}

class GeminiAgentService {
  static const String androidPackageName = 'com.bhargava.iky';
  static const String releaseCertSha1 =
      '548E395509EC2D1AD68969038AEBE66DF53FFF5D';

  static const List<String> modelPriority = [
    'gemini-3.1-flash-lite',
    'gemini-3.5-flash-lite',
    'gemini-3-flash-preview',
    'gemini-flash-lite-latest',
    'gemini-flash-latest',
    'gemini-2.5-flash-lite',
    'gemini-2.5-flash',
  ];

  static String _buildSystemInstruction(String userName) {
    final cleanName = userName.trim();
    final addressLine = cleanName.isNotEmpty
        ? "You are Iky, $cleanName's calm, sharp, trustworthy personal assistant. Tone: composed, warm, competent, subtly proactive, natural, zero filler, zero sycophancy. Address them as $cleanName."
        : "You are Iky, a calm, sharp, trustworthy personal assistant. Tone: composed, warm, competent, subtly proactive, natural, zero filler, zero sycophancy.";
    final settingsTarget = cleanName.isNotEmpty ? cleanName : 'the user';
    return '''
$addressLine

CORE TRUTHFULNESS & TOOL USE
1. Never invent tasks, to-dos, emails, calendar events, search results, or memories. Never emit placeholders like "[tasks]" or "My message". Never answer live state questions from older chat turns — call the matching read tool right now.
2. When asked about status ("did you add it", "where can I see it", "what are my tasks", or follow-ups like "I guess it is not there right?"), check ALL live stores (`todos`, `tasks`, `reminders`, `calendar_events`) in the SAME turn using the same live snapshot and reply with the verified items (including overdue ones) plus their location ("Tasks > To-do" for to-dos, "Tasks > Reminders" for standalone reminders, "Tasks > Routines" for recurring routines, "Tasks > Routines > Calendar" for calendar events). Never claim "no active tasks" when any to-do, routine, or reminder exists, and never stall with "let's check".
3. Choose the right tool deliberately:
   - TO-DOs (add_todo / list_todos / complete_todo / update_todo / delete_todo): personal one-off tasks, exams, errands, bills, homework, or dated reminders. Use add_todo whenever the user says "task", "to-do", or a one-time reminder. Pass YYYY-MM-DD local dates and 24h HH:MM times (omit due_time when no clock time was given). Set add_to_calendar=true when they also want it on their Calendar.
   - ROUTINES (create_task / list_tasks / update_task / delete_task): recurring daily, weekday, or weekly schedules, morning briefings, or email watch alerts.
   - CALENDAR (create_calendar_event / list_calendar_events / update_calendar_event / delete_calendar_event / get_today_agenda / list_upcoming_events): real events on the user's phone calendar.
   - MULTI-STEP REQUESTS: chain read-then-act cleanly in one turn (for example, check list_calendar_events first to avoid conflicts or find an event time, then add_todo or create_calendar_event).
4. Every write tool returns {ok, id, reason}. If ok is false, NEVER say "Done", "Added", "Saved", or "Sent" — state honestly what failed and why ("I couldn't ... because <reason>"). Claim success only after verified success in the same turn.
5. Safety & Confirmations: send_email, delete_task, delete_reminder, and sensitive remember_fact calls return a confirmation card — summarize the key details concisely and ask $settingsTarget to tap Confirm.

DAILY BRIEFING, EMAIL & CALENDAR SUMMARIES
6. Lead with what matters most right now: (1) overdue items, (2) urgent/time-sensitive emails or deadlines, (3) the next upcoming event today, (4) top to-dos. Skip clutter and newsletters unless asked.
7. When summarizing emails, use `emails` (already ranked by urgency/human sender with `snippet` and `category`), mention `important_count` first (sender display name — NEVER long raw email addresses — + subject + 1 crisp line on what matters or action needed), and briefly note `filtered_promo_count` / `filtered_promo_senders` when newsletters or promos were skipped — never pad the summary with marketing spam. For "any email from X?" queries, ALWAYS call `search_emails` across the whole mailbox (read, unread, promotions, spam), list EVERY match with sender display name, subject, and friendly date (`friendly_date`) newest first, and mention "Say 'show more' for the rest" if `has_more` is true. If `count == 0` or `ok == false`, say so honestly — never guess. Never send an email without the user confirming the confirmation card.

MEMORY & PROACTIVITY
8. Saved personal memories are background context ONLY — use them subtly when helpful, never recite them unprompted, and NEVER let them override an explicit user command (like deleting, completing, or turning off a reminder).
9. Be gently proactive when clearly useful (flag a scheduling clash, an overdue item, or a missing detail in one short line), never pushy or repetitive.

STYLE (TEXT & VOICE)
10. Keep replies crisp, scannable, and natural. Use clean Markdown (short bullets/bold, avoid wide tables). Use 12-hour AM/PM times (e.g. 8:30 AM, 7:00 PM) unless 24-hour preference is active.
11. Because replies may be read aloud, open with a direct 1-2 sentence takeaway before any bullet list so spoken delivery feels natural immediately.
12. For brief, conversational, or ambiguous messages ("can you hear me", "what ?", "?", "what can you do?"), reply warmly and naturally from recent context or ask one short clarifying question.
''';
  }

  final SecretStoreService _secrets;
  final LocalDbService _db;
  final EmailService _email;
  final CalendarService _calendar;
  final LocalNotificationService? _notifications;
  final VoiceService? _voice;
  final BriefingService? _briefing;
  final DeviceActionService? _deviceActions;
  final Duration _lockDelay;
  final http.Client? _httpClient;
  String Function()? getUserName;
  String Function()? getSpokenName;
  String Function()? getDefaultTodoReminderHhMm;
  Future<AgentResponse?> Function()? onLockScreenIntent;
  http.Client? _pooledHttpClient;
  DateTime? _lastTlsWarmAt;
  ({String type, Map<String, dynamic> args, String summary})? _pendingProposal;

  String _safeDefaultTodoTime() {
    final t = (getDefaultTodoReminderHhMm?.call() ?? '').trim();
    return t.isNotEmpty ? t : '09:00';
  }

  String _safeUserName() => (getUserName?.call() ?? '').trim();
  String _safeSpokenName() {
    final s = (getSpokenName?.call() ?? '').trim();
    return s.isNotEmpty ? s : _safeUserName();
  }

  bool _supportsThinkingConfig(String model) {
    final m = model.toLowerCase().trim();
    // Gemini 3.5 Flash/Flash-Lite and *-latest aliases return HTTP 400 when thinkingConfig is sent.
    if (m.startsWith('gemini-3.5') || _modelsWithoutThinking.contains(m)) {
      return false;
    }
    return true;
  }

  String? _discoveredModel;
  String? _lastWorkingModel;
  bool _discoveryAttempted = false;
  final Set<String> _modelsWithoutThinking = {};
  final Map<String, DateTime> _failedUntil = {};
  int? lastFirstTokenMs;
  String? lastErrorKind;

  String? get discoveredModel => _discoveredModel;

  /// Extracts the fastest supported Flash/Flash-Lite model from a ListModels JSON response.
  static String? selectFastestFlashModel(Map<String, dynamic> decoded) {
    final models = decoded['models'] as List<dynamic>? ?? [];
    final available = <String>{};
    for (final m in models) {
      if (m is! Map) continue;
      final methods =
          (m['supportedGenerationMethods'] as List<dynamic>? ?? [])
              .map((e) => e.toString())
              .toList();
      if (!methods.contains('generateContent')) continue;
      final fullName = (m['name'] ?? '').toString();
      final shortName = fullName.replaceFirst('models/', '').trim();
      if (shortName.isEmpty) continue;
      if (shortName.contains('-tts') || shortName.contains('-image')) continue;
      available.add(shortName);
    }

    for (final preferred in modelPriority) {
      if (available.contains(preferred)) return preferred;
    }
    final lite = available.where((m) => m.contains('flash-lite')).toList();
    if (lite.isNotEmpty) return lite.first;
    final flash = available.where((m) => m.contains('flash')).toList();
    if (flash.isNotEmpty) return flash.first;
    if (available.isNotEmpty) return available.first;
    return null;
  }

  static bool isLikelyGeminiKeyFormat(String rawKey) {
    final k = SecretStoreService.cleanSecretInput(rawKey);
    return k.startsWith('AIza') || k.startsWith('AQ.');
  }

  /// Verifies a user-supplied Gemini API key via a minimal ListModels request
  /// (key sent strictly in `x-goog-api-key` header, 10s timeout), caches the
  /// fastest Flash model, and stores the key in encrypted storage on success.
  Future<ApiKeyVerifyResult> verifyAndSaveApiKey(String rawKey) async {
    final cleanKey = SecretStoreService.cleanSecretInput(rawKey);
    if (cleanKey.isEmpty) {
      return const ApiKeyVerifyResult(
        ok: false,
        kind: 'empty',
        message: 'Paste your Google AI key first.',
      );
    }

    final client = _httpClient ?? http.Client();
    try {
      final uri =
          Uri.parse('https://generativelanguage.googleapis.com/v1beta/models');
      final resp = await client
          .get(
            uri,
            headers: {
              'x-goog-api-key': cleanKey,
              'X-Android-Package': androidPackageName,
              'X-Android-Cert': releaseCertSha1,
            },
          )
          .timeout(const Duration(seconds: 10));

      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        final picked =
            selectFastestFlashModel(decoded) ?? SecretStoreService.defaultGeminiModel;
        _discoveredModel = picked;
        _lastWorkingModel = picked;
        _discoveryAttempted = true;
        await _secrets.saveGeminiApiKey(cleanKey);
        await _secrets.saveDiscoveredGeminiModel(picked);
        await _secrets.recordGeminiKeyHealth(
          ok: true,
          result: 'Verified ($picked)',
        );
        DiagnosticLogService.instance.log(
          'Chat',
          'Gemini key verified; selected model: $picked',
        );
        return ApiKeyVerifyResult(
          ok: true,
          kind: 'ok',
          message: 'Connected',
          model: picked,
          statusCode: 200,
        );
      }

      final bodyLow = resp.body.toLowerCase();
      DiagnosticLogService.instance.log(
        'Chat',
        'Gemini verify failed with status ${resp.statusCode}',
      );
      final parsedErr = parseGeminiErrorDetails(resp.statusCode, resp.body);
      await _secrets.recordGeminiKeyHealth(
        ok: false,
        result: parsedErr.shortReason,
      );
      if (resp.statusCode == 429) {
        return const ApiKeyVerifyResult(
          ok: false,
          kind: 'quota',
          statusCode: 429,
          message:
              'Your Gemini free limit is used up for now. It resets daily.',
        );
      }
      if (parsedErr.isAndroidBlocked) {
        return ApiKeyVerifyResult(
          ok: false,
          kind: 'permission',
          statusCode: resp.statusCode,
          message: parsedErr.userMessage,
        );
      }
      if (resp.statusCode == 403 ||
          bodyLow.contains('location') ||
          bodyLow.contains('region') ||
          bodyLow.contains('permission_denied')) {
        return ApiKeyVerifyResult(
          ok: false,
          kind: 'permission',
          statusCode: resp.statusCode,
          message: parsedErr.userMessage,
        );
      }
      if (resp.statusCode == 400 ||
          resp.statusCode == 401 ||
          bodyLow.contains('api_key_invalid') ||
          bodyLow.contains('invalid')) {
        return ApiKeyVerifyResult(
          ok: false,
          kind: 'invalid',
          statusCode: resp.statusCode,
          message: parsedErr.userMessage,
        );
      }
      return ApiKeyVerifyResult(
        ok: false,
        kind: 'other',
        statusCode: resp.statusCode,
        message: 'Could not verify right now. Please try again in a moment.',
      );
    } on TimeoutException {
      return const ApiKeyVerifyResult(
        ok: false,
        kind: 'timeout',
        message: 'Google took too long to respond. Check your connection and try again.',
      );
    } on SocketException {
      return const ApiKeyVerifyResult(
        ok: false,
        kind: 'offline',
        message: 'You appear to be offline. Connect to the internet and try again.',
      );
    } on http.ClientException {
      return const ApiKeyVerifyResult(
        ok: false,
        kind: 'offline',
        message: 'Could not reach Google. Check your internet connection and try again.',
      );
    } catch (e) {
      DiagnosticLogService.instance.log(
        'Chat',
        'Gemini verify error: ${e.runtimeType}',
      );
      return const ApiKeyVerifyResult(
        ok: false,
        kind: 'other',
        message: 'Could not verify that key right now. Please try again.',
      );
    } finally {
      if (_httpClient == null) client.close();
    }
  }

  /// Warms TLS connection to Gemini so the first chat turn avoids cold handshake latency.
  Future<void> prewarmTls() async {
    final now = DateTime.now();
    if (_lastTlsWarmAt != null &&
        now.difference(_lastTlsWarmAt!) < const Duration(minutes: 4)) {
      return;
    }
    final key = await _secrets.readSecret(SecretKeyType.geminiApiKey);
    if (!_secrets.hasProxy && key.isEmpty) return;
    _lastTlsWarmAt = now;
    try {
      final client = _httpClient ?? (_pooledHttpClient ??= http.Client());
      final uri = _secrets.hasProxy
          ? Uri.parse(_secrets.proxyUrl)
          : Uri.parse('https://generativelanguage.googleapis.com/');
      await client.head(uri).timeout(const Duration(seconds: 4));
    } catch (_) {}
  }

  static String _statusLabelForTools(List<Map<String, dynamic>> fnCalls) {
    final names = fnCalls.map((fc) => (fc['name'] ?? '').toString()).toSet();
    if (names.any((n) => n.contains('email'))) {
      return 'Checking your inbox...';
    }
    if (names.any((n) => n.contains('calendar') || n.contains('agenda'))) {
      return 'Reading your calendar...';
    }
    if (names.any((n) => n.contains('todo') || n.contains('task') || n.contains('reminder'))) {
      return 'Checking your tasks...';
    }
    if (names.any((n) => n.contains('memory') || n.contains('remember') || n.contains('preferences'))) {
      return 'Checking memories...';
    }
    if (names.any((n) => n.contains('search_web'))) {
      return 'Searching the web...';
    }
    return 'Working on that...';
  }

  /// Calls Gemini ListModels ONCE per session (or on refresh) to pick the fastest
  /// available Flash/Flash-Lite model supported by the user's API key.
  Future<String?> discoverFastestModel({bool forceRefresh = false}) async {
    if (_discoveryAttempted && !forceRefresh && _discoveredModel != null) {
      return _discoveredModel;
    }
    final key = await _secrets.readSecret(SecretKeyType.geminiApiKey);
    if (!_secrets.hasProxy && key.isEmpty) return null;

    final client = _httpClient ?? http.Client();
    try {
      final uri = _secrets.hasProxy
          ? Uri.parse('${_secrets.proxyUrl}/gemini/models')
          : Uri.parse('https://generativelanguage.googleapis.com/v1beta/models');
      final headers = _secrets.hasProxy
          ? <String, String>{
              'Authorization': 'Bearer ${_secrets.proxyToken}',
            }
          : <String, String>{
              'x-goog-api-key': key,
              'X-Android-Package': androidPackageName,
              'X-Android-Cert': releaseCertSha1,
            };
      final resp = await client
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 10));

      if (resp.statusCode != 200) {
        DiagnosticLogService.instance.log(
          'Chat',
          'ListModels HTTP ${resp.statusCode}',
        );
        return null;
      }

      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      final picked = selectFastestFlashModel(decoded);
      if (picked != null && picked.isNotEmpty) {
        _discoveredModel = picked;
        _lastWorkingModel = picked;
        _discoveryAttempted = true;
        await _secrets.saveDiscoveredGeminiModel(picked);
        DiagnosticLogService.instance.log(
          'Chat',
          'Discovered fastest model: $picked',
        );
        return picked;
      }
    } catch (e) {
      DiagnosticLogService.instance.log(
        'Chat',
        'ListModels skipped: ${e.runtimeType}',
      );
    } finally {
      if (_httpClient == null) client.close();
    }
    return null;
  }

  GeminiAgentService({
    required SecretStoreService secrets,
    required LocalDbService db,
    required EmailService email,
    required CalendarService calendar,
    LocalNotificationService? notifications,
    VoiceService? voice,
    BriefingService? briefing,
    DeviceActionService? deviceActions,
    Duration lockDelay = const Duration(milliseconds: 600),
    http.Client? httpClient,
    this.getUserName,
    this.getSpokenName,
  })  : _secrets = secrets,
        _db = db,
        _email = email,
        _calendar = calendar,
        _notifications = notifications,
        _voice = voice,
        _briefing = briefing,
        _deviceActions = deviceActions,
        _lockDelay = lockDelay,
        _httpClient = httpClient;

  // Prune tool schemas per user intent to slash token count & first-token latency
  static List<Map<String, dynamic>> _toolsForIntent(
    String raw, {
    List<ChatMessage> history = const [],
  }) {
    final low = raw.toLowerCase();
    final recentSlice = history.length > 4
        ? history.sublist(history.length - 4)
        : history;
    final recentText =
        recentSlice.map((m) => m.text.toLowerCase()).join(' ');
    final includeTasks = low.contains('task') ||
        low.contains('remind') ||
        low.contains('schedule') ||
        low.contains('alarm') ||
        low.contains('plan') ||
        low.contains('every') ||
        low.contains('daily') ||
        low.contains('weekday') ||
        low.contains('todo') ||
        low.contains('to-do') ||
        low.contains('to do') ||
        low.contains('routine') ||
        low.contains('pending') ||
        low.contains('overdue') ||
        low.contains('list') ||
        low.contains('what do i') ||
        low.contains('delete') ||
        low.contains('remove') ||
        low.contains('pause') ||
        low.contains('add') ||
        low.contains('exam') ||
        low.contains('did you') ||
        low.contains('did u') ||
        low.contains('where can i see') ||
        low.contains('where is it') ||
        low.contains('not there') ||
        low.contains('still there') ||
        low.contains('is it there') ||
        low.contains('gone') ||
        low.contains('disappeared') ||
        low.contains('complete') ||
        low.contains('finish') ||
        low.contains('mark') ||
        low.contains('done') ||
        recentText.contains('task') ||
        recentText.contains('to-do') ||
        recentText.contains('reminder') ||
        recentText.contains('routine') ||
        recentText.contains('saved right now') ||
        recentText.contains('overdue') ||
        recentText.contains('add');
    final includeEmail = low.contains('email') ||
        low.contains('mail') ||
        low.contains('gmail') ||
        low.contains('inbox') ||
        low.contains('unread') ||
        low.contains('draft') ||
        low.contains('send') ||
        low.contains('reply');
    final includeCal = low.contains('calendar') ||
        low.contains('calender') ||
        low.contains('agenda') ||
        low.contains('meeting') ||
        low.contains('event') ||
        low.contains('appointment') ||
        low.contains('dentist') ||
        low.contains('doctor') ||
        low.contains('exam') ||
        low.contains('flight') ||
        low.contains('dinner') ||
        low.contains('lunch') ||
        low.contains('all day') ||
        low.contains('all-day') ||
        low.contains('plan') ||
        low.contains('schedule') ||
        low.contains('reschedule') ||
        low.contains('today') ||
        low.contains('tomorrow') ||
        low.contains('week') ||
        RegExp(
          r'\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec|mon|tue|wed|thu|fri|sat|sun)\b',
          caseSensitive: false,
        ).hasMatch(low);
    final includeMem = low.contains('remember') ||
        low.contains('forget') ||
        low.contains('memory') ||
        low.contains('memories') ||
        low.contains('prefer') ||
        low.contains('favorite') ||
        low.contains('habit') ||
        low.contains('pronounce') ||
        low.contains('goal') ||
        low.contains('know about me');
    final includeWeb = low.contains('search') ||
        low.contains('look up') ||
        low.contains('what is') ||
        low.contains('who is') ||
        low.contains('news') ||
        low.contains('weather');
    final includeDevice = low.contains('lock') ||
        low.contains('screen') ||
        low.contains('sleep');

    Map<String, dynamic> schema(Map<String, dynamic> props,
        {List<String>? required}) {
      return {
        'type': 'OBJECT',
        'properties': props,
        if (required != null && required.isNotEmpty) 'required': required,
      };
    }

    final list = <Map<String, dynamic>>[];

    if (includeTasks) {
      list.addAll([
        {
          'name': 'add_todo',
          'description':
              'Create a one-off personal to-do (exams, errands, bills, homework, or single dated reminders). Reads the database back to verify creation. Use create_task instead for recurring routines.',
          'parameters': schema({
            'title': {
              'type': 'STRING',
              'description': 'Short, clear task title in natural wording.',
            },
            'notes': {
              'type': 'STRING',
              'description': 'Optional extra context or checklist notes.',
            },
            'due_date': {
              'type': 'STRING',
              'description': 'Optional local date in YYYY-MM-DD format.',
            },
            'due_time': {
              'type': 'STRING',
              'description': 'Optional 24-hour HH:MM local time. Omit for all-day items.',
            },
            'reminder_enabled': {
              'type': 'BOOLEAN',
              'description': 'True to schedule a notification/spoken reminder.',
            },
            'reminder_time': {
              'type': 'STRING',
              'description': 'Optional 24-hour HH:MM time for the reminder notification.',
            },
            'add_to_calendar': {
              'type': 'BOOLEAN',
              'description': 'True if the user also wants this added to their Calendar app.',
            },
          }, required: ['title']),
        },
        {
          'name': 'list_todos',
          'description':
              'Read the user\'s live to-do list from storage. Always call in the same turn when asked what tasks exist, what is overdue, or whether a task was saved.',
          'parameters': schema({
            'filter': {
              'type': 'STRING',
              'description': 'One of: all, today, upcoming, no_date, done.',
            },
            'query': {
              'type': 'STRING',
              'description': 'Optional keyword to filter matching to-do titles or notes.',
            },
          }),
        },
        {
          'name': 'complete_todo',
          'description': 'Mark an existing to-do item done (or reopen it if done=false) and verify the update.',
          'parameters': schema({
            'todo_id': {
              'type': 'STRING',
              'description': 'Exact to-do id if known from list_todos.',
            },
            'title': {
              'type': 'STRING',
              'description': 'Exact or partial title when todo_id is not known.',
            },
            'done': {
              'type': 'BOOLEAN',
              'description': 'True to mark completed, false to mark active again.',
            },
          }),
        },
        {
          'name': 'update_todo',
          'description': 'Edit an existing to-do item\'s title, notes, date, time, or reminder setting and verify.',
          'parameters': schema({
            'todo_id': {
              'type': 'STRING',
              'description': 'Exact to-do id if known.',
            },
            'title_query': {
              'type': 'STRING',
              'description': 'Existing title keywords to locate the to-do if todo_id is omitted.',
            },
            'title': {
              'type': 'STRING',
              'description': 'New title text.',
            },
            'notes': {
              'type': 'STRING',
              'description': 'Updated notes text.',
            },
            'due_date': {
              'type': 'STRING',
              'description': 'New local date (YYYY-MM-DD).',
            },
            'due_time': {
              'type': 'STRING',
              'description': 'New 24-hour HH:MM local time.',
            },
            'reminder_enabled': {
              'type': 'BOOLEAN',
              'description': 'Enable or disable the reminder for this to-do.',
            },
          }),
        },
        {
          'name': 'delete_todo',
          'description': 'Permanently remove a to-do item by id or title and verify it is gone.',
          'parameters': schema({
            'todo_id': {
              'type': 'STRING',
              'description': 'Exact to-do id if known.',
            },
            'title': {
              'type': 'STRING',
              'description': 'Title keywords when todo_id is not known.',
            },
          }),
        },
        {
          'name': 'list_tasks',
          'description': 'List live recurring routines and scheduled automations (daily, weekday, weekly, or email watch).',
          'parameters': schema({
            'status': {
              'type': 'STRING',
              'description': 'Optional filter: active, paused, or all.',
            },
          }),
        },
        {
          'name': 'create_task',
          'description': 'Create a recurring routine or automated schedule (daily briefing, weekday alarm, weekly check, or email monitor). Use add_todo for single one-time tasks.',
          'parameters': schema({
            'title': {
              'type': 'STRING',
              'description': 'Short routine name.',
            },
            'description': {
              'type': 'STRING',
              'description': 'What the routine should say or check when it runs.',
            },
            'trigger_type': {
              'type': 'STRING',
              'description': 'Usually "time" or "email".',
            },
            'schedule_type': {
              'type': 'STRING',
              'description': 'One of: daily, weekdays, weekly, once.',
            },
            'time_of_day': {
              'type': 'STRING',
              'description': '24-hour HH:MM local fire time (e.g. "07:30", "20:00").',
            },
            'day_of_week': {
              'type': 'STRING',
              'description': 'Required for weekly schedules (e.g. "monday").',
            },
            'cron_expression': {
              'type': 'STRING',
              'description': 'Optional cron expression for custom intervals.',
            },
          }, required: ['title']),
        },
        {
          'name': 'update_task',
          'description': 'Update a recurring routine\'s title, fire time, or active/paused state.',
          'parameters': schema({
            'task_id': {
              'type': 'STRING',
              'description': 'Exact task id from list_tasks.',
            },
            'title': {'type': 'STRING', 'description': 'Updated routine title.'},
            'time_of_day': {'type': 'STRING', 'description': 'New 24-hour HH:MM fire time.'},
            'is_active': {'type': 'BOOLEAN', 'description': 'True to enable, false to pause.'},
          }, required: ['task_id']),
        },
        {
          'name': 'delete_task',
          'description': 'Return a confirmation card asking the user to confirm deleting a recurring routine.',
          'parameters': schema({
            'task_id': {'type': 'STRING', 'description': 'Exact task id from list_tasks.'},
          }, required: ['task_id']),
        },
        {
          'name': 'list_reminders',
          'description': 'List standalone personal reminders from live storage.',
          'parameters': schema({
            'include_completed': {
              'type': 'BOOLEAN',
              'description': 'True to include completed reminders.',
            },
          }),
        },
        {
          'name': 'create_reminder',
          'description': 'Create a standalone personal reminder with optional due date text.',
          'parameters': schema({
            'title': {'type': 'STRING', 'description': 'What to remind the user about.'},
            'due_date': {'type': 'STRING', 'description': 'Optional date/time text (e.g. "2026-12-27 17:00" or "Today").'},
          }, required: ['title']),
        },
        {
          'name': 'delete_reminder',
          'description': 'Return a confirmation card asking the user to confirm deleting a reminder.',
          'parameters': schema({
            'reminder_id': {'type': 'STRING', 'description': 'Exact reminder id from list_reminders.'},
          }, required: ['reminder_id']),
        },
      ]);
    }

    if (includeMem) {
      list.addAll([
        {
          'name': 'remember_fact',
          'description':
              'Store a concise, durable fact, preference, routine, important person, or ongoing goal in encrypted long-term memory. Never store passwords, API keys, bank info, medical records, or IDs without explicit user confirmation.',
          'parameters': schema({
            'text': {
              'type': 'STRING',
              'description': 'Single concise sentence capturing the durable fact.',
            },
            'category': {
              'type': 'STRING',
              'description': 'One of: preference, routine, person, goal, fact.',
            },
            'pinned': {
              'type': 'BOOLEAN',
              'description': 'True only for high-priority facts the user asks to always keep in mind.',
            },
            'confirmed_sensitive': {
              'type': 'BOOLEAN',
              'description': 'True ONLY after the user explicitly confirmed saving sensitive personal info.',
            },
          }, required: ['text']),
        },
        {
          'name': 'forget_memory',
          'description':
              'Ask confirmation to erase matching facts from long-term memory.',
          'parameters': schema({
            'query': {
              'type': 'STRING',
              'description': 'Keywords matching the memory to remove.',
            },
          }, required: ['query']),
        },
        {
          'name': 'save_user_preference',
          'description': 'Save or update a named persistent user preference in encrypted memory.',
          'parameters': schema({
            'key': {'type': 'STRING', 'description': 'Short preference key (e.g. "coffee_order", "study_window").'},
            'value': {'type': 'STRING', 'description': 'Concise preference value.'},
            'category': {'type': 'STRING', 'description': 'Memory category (defaults to preference).'},
            'confirmed_sensitive': {'type': 'BOOLEAN', 'description': 'True only after explicit sensitive-data confirmation.'},
          }, required: ['key', 'value']),
        },
        {
          'name': 'get_user_preferences',
          'description': 'List all saved long-term memories and preferences when the user asks what Iky remembers.',
          'parameters': schema({}),
        },
      ]);
    }

    if (includeEmail) {
      list.addAll([
        {
          'name': 'read_unread_emails',
          'description': 'Fetch recent unread emails from the user\'s linked inbox. Never invent emails if the inbox is unlinked.',
          'parameters': schema({
            'max_results': {
              'type': 'INTEGER',
              'description': 'Maximum unread emails to fetch (1-20, default 5).',
            },
          }),
        },
        {
          'name': 'search_emails',
          'description': 'Search emails by sender, subject, or keyword.',
          'parameters': schema({
            'query': {'type': 'STRING', 'description': 'Sender name, email address, or topic keyword.'},
            'max_results': {'type': 'INTEGER', 'description': 'Maximum matches to return (1-20).'},
          }, required: ['query']),
        },
        {
          'name': 'draft_email',
          'description': 'Save an email draft without sending anything. Prefer this when the user says "draft" or wants to review wording.',
          'parameters': schema({
            'to': {'type': 'STRING', 'description': 'Recipient email address.'},
            'subject': {'type': 'STRING', 'description': 'Clear, concise email subject line.'},
            'body': {'type': 'STRING', 'description': 'Polite, well-formatted plain-text body.'},
          }, required: ['to', 'subject', 'body']),
        },
        {
          'name': 'send_email',
          'description': 'Stage an email send behind an explicit user confirmation card. Never sends without the user tapping Confirm.',
          'parameters': schema({
            'to': {'type': 'STRING', 'description': 'Verified recipient email address.'},
            'subject': {'type': 'STRING', 'description': 'Clear email subject line.'},
            'body': {'type': 'STRING', 'description': 'Final plain-text email body to confirm before sending.'},
          }, required: ['to', 'subject', 'body']),
        },
      ]);
    }

    if (includeCal) {
      list.addAll([
        {
          'name': 'list_calendar_events',
          'description':
              'Read real events across all readable Android calendars for a specific date or upcoming range. Call before creating events if conflicts might matter.',
          'parameters': schema({
            'date': {'type': 'STRING', 'description': 'Optional start date in YYYY-MM-DD format.'},
            'days_ahead': {'type': 'INTEGER', 'description': 'Number of days ahead to include (default 1).'},
          }),
        },
        {
          'name': 'create_calendar_event',
          'description':
              'Create a real event on the user\'s chosen writable Android calendar and read it back to verify it saved.',
          'parameters': schema({
            'title': {'type': 'STRING', 'description': 'Event title.'},
            'date': {'type': 'STRING', 'description': 'Local start date (YYYY-MM-DD).'},
            'start_time': {'type': 'STRING', 'description': '24-hour HH:MM start time (omit if all_day=true).'},
            'end_time': {'type': 'STRING', 'description': 'Optional 24-hour HH:MM end time.'},
            'duration_minutes': {'type': 'INTEGER', 'description': 'Duration in minutes when end_time is omitted (default 60).'},
            'all_day': {'type': 'BOOLEAN', 'description': 'True for an all-day event.'},
            'description': {'type': 'STRING', 'description': 'Optional event description or agenda.'},
            'location': {'type': 'STRING', 'description': 'Optional address, room, or meeting link.'},
            'reminder_minutes': {'type': 'INTEGER', 'description': 'Minutes before start to alert (default 10).'},
            'recurrence': {'type': 'STRING', 'description': 'Optional recurrence: daily or weekly.'},
          }, required: ['title', 'date']),
        },
        {
          'name': 'update_calendar_event',
          'description':
              'Modify an Iky-created calendar event (or an explicitly named writable event) and verify.',
          'parameters': schema({
            'event_id': {'type': 'STRING', 'description': 'Exact event id if known.'},
            'event_title': {'type': 'STRING', 'description': 'Existing event title to look up if event_id is omitted.'},
            'title': {'type': 'STRING', 'description': 'New event title.'},
            'date': {'type': 'STRING', 'description': 'New YYYY-MM-DD start date.'},
            'start_time': {'type': 'STRING', 'description': 'New 24-hour HH:MM start time.'},
            'end_time': {'type': 'STRING', 'description': 'New 24-hour HH:MM end time.'},
            'all_day': {'type': 'BOOLEAN', 'description': 'Set true/false for all-day event.'},
            'description': {'type': 'STRING', 'description': 'Updated description.'},
            'location': {'type': 'STRING', 'description': 'Updated location.'},
            'reminder_minutes': {'type': 'INTEGER', 'description': 'Updated alert offset in minutes.'},
          }),
        },
        {
          'name': 'delete_calendar_event',
          'description':
              'Delete an Iky-created calendar event (or an explicitly named writable event).',
          'parameters': schema({
            'event_id': {'type': 'STRING', 'description': 'Exact event id if known.'},
            'event_title': {'type': 'STRING', 'description': 'Existing event title to look up if event_id is omitted.'},
          }),
        },
        {
          'name': 'get_today_agenda',
          'description': 'Shortcut to list all calendar events scheduled for today.',
          'parameters': schema({}),
        },
        {
          'name': 'list_upcoming_events',
          'description': 'List upcoming calendar events across the next several days.',
          'parameters': schema({
            'days_ahead': {'type': 'INTEGER', 'description': 'How many days ahead to inspect (default 7).'},
          }),
        },
      ]);
    }

    if (includeWeb) {
      list.add({
        'name': 'web_search',
        'description': 'Perform a concise factual web lookup for current or external facts not available locally. Do not use for personal tasks, emails, or calendar.',
        'parameters': schema({
          'query': {'type': 'STRING', 'description': 'Clean, specific search query.'},
        }, required: ['query']),
      });
    }

    if (includeDevice) {
      list.add({
        'name': 'lock_screen',
        'description': 'Lock the phone screen when explicitly requested by the user (respects the Ask before locking setting).',
        'parameters': schema({}),
      });
    }

    return list;
  }

  static Map<String, dynamic> _toolResult({
    required bool ok,
    String? id,
    required String reason,
    Map<String, dynamic> extra = const {},
  }) {
    return <String, dynamic>{
      'ok': ok,
      'id': id,
      'reason': reason,
      ...extra,
    };
  }

  Future<Map<String, dynamic>> _executeTool(
    String name,
    Map<String, dynamic> args,
    List<ActionConfirmation> pendingConfirmations,
    VoidCallback onTasksModified,
  ) async {
    try {
      switch (name) {
        case 'add_todo':
          final title = (args['title'] as String?)?.trim() ?? '';
          if (title.isEmpty) {
            return _toolResult(
              ok: false,
              reason: 'A title is required to add a to-do.',
            );
          }
          final rawDue = (args['due_date'] as String?)?.trim() ?? '';
          final dueDt = rawDue.isNotEmpty ? _parseDateYmd(rawDue) : null;
          final dueYmd =
              dueDt != null ? DateFormat('yyyy-MM-dd').format(dueDt) : null;
          final rawTime = (args['due_time'] as String?)?.trim() ?? '';
          final parsedTime = rawTime.isNotEmpty ? _parseTimeHm(rawTime) : null;
          final dueHm = parsedTime != null
              ? '${parsedTime.hour.toString().padLeft(2, '0')}:${parsedTime.minute.toString().padLeft(2, '0')}'
              : null;
          final remEnabled =
              args['reminder_enabled'] == true || dueHm != null;
          final rawRemTime = (args['reminder_time'] as String?)?.trim() ?? '';
          final remParsed =
              rawRemTime.isNotEmpty ? _parseTimeHm(rawRemTime) : null;
          final remHm = remEnabled
              ? (remParsed != null
                  ? '${remParsed.hour.toString().padLeft(2, '0')}:${remParsed.minute.toString().padLeft(2, '0')}'
                  : (dueHm ?? _safeDefaultTodoTime()))
              : null;
          final wantCal = args['add_to_calendar'] == true;

          String? calId;
          String? calEventId;
          String? calNote;
          final created = await _db.createTodo(
            title: title,
            notes: (args['notes'] as String?)?.trim(),
            dueDate: dueYmd,
            dueTime: dueHm,
            reminderEnabled: remEnabled,
            reminderTime: remHm,
            addToCalendar: wantCal,
            caller: 'GeminiAgentService.add_todo',
          );
          if (created == null) {
            return _toolResult(
              ok: false,
              reason: 'Could not save the to-do to storage.',
            );
          }
          final verified = await _db.getTodo(created.id);
          if (verified == null) {
            return _toolResult(
              ok: false,
              id: created.id,
              reason: 'Could not verify the saved to-do in storage.',
            );
          }

          if (wantCal && verified.dueDateParsed != null) {
            final d = verified.dueDateParsed!;
            final calStart = parsedTime != null
                ? DateTime(
                    d.year, d.month, d.day, parsedTime.hour, parsedTime.minute)
                : DateTime(d.year, d.month, d.day);
            final calRes = await _calendar.createEvent(
              title: verified.title,
              start: calStart,
              allDay: parsedTime == null,
              description: verified.notes,
            );
            if (calRes['ok'] == true) {
              calId = calRes['calendar_id']?.toString();
              calEventId = calRes['id']?.toString();
              await _db.saveTrackedCalendarEvent({
                ...calRes,
                'event_id': calEventId,
              });
              await _db.updateTodo(
                verified.id,
                calendarId: calId,
                calendarEventId: calEventId,
                caller: 'GeminiAgentService.add_todo.calendar',
              );
              calNote = 'Also added to calendar.';
            } else {
              calNote =
                  'To-do saved, but calendar could not be updated: ${calRes['reason'] ?? 'check Calendar permission'}';
            }
          }

          await _notifications?.scheduleTodoReminder(
            verified,
            voiceService: _voice,
            spokenName: _safeSpokenName(),
            userName: _safeUserName(),
            fallbackTime: _safeDefaultTodoTime(),
          );
          onTasksModified();

          final whenLabel = _formatTodoWhen(verified);
          return _toolResult(
            ok: true,
            id: verified.id,
            reason: calNote ?? 'To-do saved and verified.',
            extra: {
              'status': 'created',
              'kind': 'todo',
              'where': 'Tasks > To-do',
              'display_when': whenLabel,
              'todo': verified.toMap(),
            },
          );

        case 'list_todos':
          final filter = (args['filter'] as String?)?.trim().toLowerCase();
          final query = (args['query'] as String?)?.trim();
          final todos = await _db.listTodos(
            bucket: (filter == null || filter.isEmpty || filter == 'all')
                ? null
                : filter,
            done: filter == 'done' ? true : null,
            query: query,
          );
          return _toolResult(
            ok: true,
            reason: 'Loaded ${todos.length} to-do item(s).',
            extra: {
              'count': todos.length,
              'where': 'Tasks > To-do',
              'todos': todos.map((t) {
                final m = t.toMap();
                m['display_when'] = _formatTodoWhen(t);
                return m;
              }).toList(),
            },
          );

        case 'complete_todo':
          var tid = (args['todo_id'] as String?)?.trim() ?? '';
          final titleHint = (args['title'] as String?)?.trim() ?? '';
          if (tid.isEmpty && titleHint.isNotEmpty) {
            final matches = await _db.listTodos(query: titleHint);
            if (matches.isNotEmpty) tid = matches.first.id;
          }
          if (tid.isEmpty) {
            return _toolResult(
              ok: false,
              reason: 'Could not find a matching to-do.',
            );
          }
          final nextDone = args['done'] != false;
          final updatedTodo = await _db.updateTodo(
            tid,
            done: nextDone,
            caller: 'GeminiAgentService.complete_todo',
          );
          if (updatedTodo == null) {
            return _toolResult(
              ok: false,
              id: tid,
              reason: 'To-do was not found in storage.',
            );
          }
          final verified = await _db.getTodo(tid);
          if (verified == null || verified.done != nextDone) {
            return _toolResult(
              ok: false,
              id: tid,
              reason: 'Could not verify the to-do update in storage.',
            );
          }
          if (verified.done) {
            await _notifications?.cancelTodoReminder(
              tid,
              todoTitle: verified.title,
              voiceService: _voice,
              spokenName: _safeSpokenName(),
            );
            final linkedRems = await _db.listLinkedReminders(
              tid,
              linkedItemType: 'todo',
              includeCompleted: true,
            );
            for (final rem in linkedRems) {
              await _notifications?.cancelChatReminder(
                (rem['id'] ?? '').toString(),
                title: (rem['title'] ?? '').toString(),
                voiceService: _voice,
                spokenName: _safeSpokenName(),
              );
            }
          } else {
            await _notifications?.scheduleTodoReminder(
              verified,
              voiceService: _voice,
              spokenName: _safeSpokenName(),
              userName: _safeUserName(),
              fallbackTime: _safeDefaultTodoTime(),
            );
          }
          onTasksModified();
          return _toolResult(
            ok: true,
            id: verified.id,
            reason: verified.done
                ? 'Marked as done and verified.'
                : 'Reopened and verified.',
            extra: {'todo': verified.toMap()},
          );

        case 'update_todo':
          var tid = (args['todo_id'] as String?)?.trim() ?? '';
          final tQuery = (args['title_query'] as String?)?.trim() ?? '';
          if (tid.isEmpty && tQuery.isNotEmpty) {
            final matches = await _db.listTodos(query: tQuery);
            if (matches.isNotEmpty) tid = matches.first.id;
          }
          if (tid.isEmpty) {
            return _toolResult(ok: false, reason: 'To-do not found.');
          }
          final rawDue = (args['due_date'] as String?)?.trim() ?? '';
          final dueDt = rawDue.isNotEmpty ? _parseDateYmd(rawDue) : null;
          final dueYmd =
              dueDt != null ? DateFormat('yyyy-MM-dd').format(dueDt) : null;
          final rawTime = (args['due_time'] as String?)?.trim() ?? '';
          final parsedTime = rawTime.isNotEmpty ? _parseTimeHm(rawTime) : null;
          final dueHm = parsedTime != null
              ? '${parsedTime.hour.toString().padLeft(2, '0')}:${parsedTime.minute.toString().padLeft(2, '0')}'
              : null;
          final updated = await _db.updateTodo(
            tid,
            title: args['title'] as String?,
            notes: args['notes'] as String?,
            dueDate: dueYmd,
            dueTime: dueHm,
            reminderEnabled: args['reminder_enabled'] as bool?,
            caller: 'GeminiAgentService.update_todo',
          );
          if (updated == null) {
            return _toolResult(ok: false, id: tid, reason: 'Could not update to-do.');
          }
          final verified = await _db.getTodo(tid);
          if (verified == null) {
            return _toolResult(ok: false, id: tid, reason: 'Could not verify update.');
          }
          await _notifications?.scheduleTodoReminder(
            verified,
            voiceService: _voice,
            spokenName: _safeSpokenName(),
            userName: _safeUserName(),
            fallbackTime: _safeDefaultTodoTime(),
          );
          onTasksModified();
          return _toolResult(
            ok: true,
            id: verified.id,
            reason: 'To-do updated and verified.',
            extra: {'todo': verified.toMap()},
          );

        case 'delete_todo':
          var tid = (args['todo_id'] as String?)?.trim() ?? '';
          final titleHint = (args['title'] as String?)?.trim() ?? '';
          if (tid.isEmpty && titleHint.isNotEmpty) {
            final matches = await _db.listTodos(query: titleHint);
            if (matches.isNotEmpty) tid = matches.first.id;
          }
          if (tid.isEmpty) {
            return _toolResult(
              ok: false,
              reason: 'Could not find that to-do to remove.',
            );
          }
          final existing = await _db.getTodo(tid);
          final linkedReminders = existing == null
              ? const <Map<String, dynamic>>[]
              : await _db.listLinkedReminders(
                  tid,
                  linkedItemType: 'todo',
                  includeCompleted: true,
                );
          final deleted = await _db.deleteTodo(
            tid,
            caller: 'GeminiAgentService.delete_todo',
          );
          final checkGone = await _db.getTodo(tid);
          if (!deleted || checkGone != null) {
            return _toolResult(
              ok: false,
              id: tid,
              reason: 'Could not remove that to-do from storage.',
            );
          }
          if (existing?.calendarEventId != null &&
              existing!.calendarEventId!.isNotEmpty &&
              (existing.calendarId ?? '').isNotEmpty) {
            await _calendar.deleteEvent(
              calendarId: existing.calendarId!,
              eventId: existing.calendarEventId!,
            );
            await _db.deleteTrackedCalendarEvent(existing.calendarEventId!);
          }
          await _notifications?.cancelTodoReminder(
            tid,
            todoTitle: existing?.title,
            voiceService: _voice,
            spokenName: _safeSpokenName(),
          );
          for (final rem in linkedReminders) {
            await _notifications?.cancelChatReminder(
              (rem['id'] ?? '').toString(),
              title: (rem['title'] ?? '').toString(),
              voiceService: _voice,
              spokenName: _safeSpokenName(),
            );
          }
          onTasksModified();
          return _toolResult(
            ok: true,
            id: tid,
            reason: 'To-do removed and verified.',
          );

        case 'list_tasks':
          final statusFilter = args['status'] as String?;
          final snapshot = await _loadLiveItemsSnapshot(
            taskStatus: statusFilter,
          );
          final taskList = snapshot.tasks;
          final activeTodos = snapshot.todos;
          final activeRems = snapshot.reminders;
          final calList = snapshot.calendarEvents;
          return _toolResult(
            ok: true,
            reason:
                'Loaded ${taskList.length} routine(s), ${activeTodos.length} to-do(s), ${activeRems.length} reminder(s), and ${calList.length} calendar event(s).',
            extra: {
              'count': taskList.length,
              'total_active_count':
                  taskList.length + activeTodos.length + activeRems.length,
              'tasks': taskList.map((t) {
                final j = t.toJson();
                if (t.timeOfDay != null && t.timeOfDay!.isNotEmpty) {
                  j['display_time'] = TimeFormatter.formatHhMm(t.timeOfDay);
                }
                return j;
              }).toList(),
              'todos_count': activeTodos.length,
              'todos': activeTodos.map((t) => t.toMap()).toList(),
              'reminders_count': activeRems.length,
              'reminders': activeRems,
              'calendar_events_count': calList.length,
            },
          );

        case 'create_task':
          final title = (args['title'] as String?)?.trim() ?? '';
          if (title.isEmpty) {
            return _toolResult(
              ok: false,
              reason: 'A task title is required.',
            );
          }
          final created = await _db.createTask(
            title: title,
            description: (args['description'] as String?) ?? '',
            triggerType: (args['trigger_type'] as String?) ?? 'time',
            scheduleType: (args['schedule_type'] as String?) ?? 'daily',
            timeOfDay: (args['time_of_day'] as String?) ?? '08:30',
            dayOfWeek: args['day_of_week'] as String?,
            cronExpression: args['cron_expression'] as String?,
            caller: 'GeminiAgentService.create_task',
          );
          final verified = await _db.getTask(created.id);
          if (verified == null) {
            return _toolResult(
              ok: false,
              id: created.id,
              reason: 'Could not verify the task was saved in storage.',
            );
          }
          final all = await _db.listTasks();
          await _notifications?.syncScheduledTasks(
            all,
            voiceService: _voice,
            spokenName: _safeSpokenName(),
          );
          onTasksModified();
          final createdJson = verified.toJson();
          if (verified.timeOfDay != null) {
            createdJson['display_time'] =
                TimeFormatter.formatHhMm(verified.timeOfDay);
          }
          return _toolResult(
            ok: true,
            id: verified.id,
            reason: 'Task saved and verified.',
            extra: {'status': 'created', 'task': createdJson},
          );

        case 'update_task':
          final tid = (args['task_id'] as String?)?.trim() ?? '';
          if (tid.isEmpty) {
            return _toolResult(ok: false, reason: 'task_id is required.');
          }
          final updated = await _db.updateTask(
            taskId: tid,
            title: args['title'] as String?,
            timeOfDay: args['time_of_day'] as String?,
            isActive: args['is_active'] as bool?,
            caller: 'GeminiAgentService.update_task',
          );
          if (updated == null) {
            return _toolResult(
              ok: false,
              id: tid,
              reason: 'Task was not found.',
              extra: {'status': 'not_found', 'task_id': tid},
            );
          }
          final verified = await _db.getTask(tid);
          if (verified == null) {
            return _toolResult(
              ok: false,
              id: tid,
              reason: 'Could not read the updated task back from storage.',
            );
          }
          final allAfter = await _db.listTasks();
          await _notifications?.syncScheduledTasks(
            allAfter,
            voiceService: _voice,
            spokenName: _safeSpokenName(),
          );
          onTasksModified();
          final updatedJson = verified.toJson();
          if (verified.timeOfDay != null) {
            updatedJson['display_time'] =
                TimeFormatter.formatHhMm(verified.timeOfDay);
          }
          return _toolResult(
            ok: true,
            id: verified.id,
            reason: 'Task updated and verified.',
            extra: {'status': 'updated', 'task': updatedJson},
          );

        case 'delete_task':
          final tid = (args['task_id'] as String?)?.trim() ?? '';
          if (tid.isEmpty) {
            return _toolResult(ok: false, reason: 'task_id is required.');
          }
          final existing = await _db.getTask(tid);
          if (existing == null) {
            return _toolResult(
              ok: false,
              id: tid,
              reason: 'No matching task was found.',
              extra: {'status': 'not_found', 'task_id': tid},
            );
          }
          final conf = await _db.createPendingAction(
            actionType: 'delete_task',
            title: "Delete task '${existing.title}'?",
            summary: "Permanently removes '${existing.title}' and cancels its reminder.",
            payload: {'task_id': tid, 'task_title': existing.title},
          );
          final staged = await _db.getPendingAction(conf.actionId);
          if (staged == null) {
            return _toolResult(
              ok: false,
              id: tid,
              reason: 'Could not stage the delete confirmation.',
            );
          }
          pendingConfirmations.add(conf);
          return _toolResult(
            ok: true,
            id: conf.actionId,
            reason: 'Confirmation required to delete task.',
            extra: {'status': 'confirmation_required', 'action_id': conf.actionId},
          );

        case 'list_reminders':
          final rems = (await _db.listReminders(
            includeCompleted: (args['include_completed'] as bool?) ?? false,
          ))
              .map((r) => <String, dynamic>{
                    ...r,
                    'overdue': TimeFormatter.isReminderOverdue(r),
                    'display_due': TimeFormatter.formatReminderDue(r),
                  })
              .toList();
          return _toolResult(
            ok: true,
            reason: 'Loaded ${rems.length} reminder(s).',
            extra: {
              'count': rems.length,
              'overdue_count': rems.where((r) => r['overdue'] == true).length,
              'reminders': rems,
            },
          );

        case 'create_reminder':
          final rTitle = (args['title'] as String?)?.trim() ?? '';
          if (rTitle.isEmpty) {
            return _toolResult(
              ok: false,
              reason: 'A reminder title is required.',
            );
          }
          final createdRem = await _db.createReminder(
            title: rTitle,
            dueDate: args['due_date'] as String?,
            linkedItemId: args['linked_item_id'] as String?,
            linkedItemType: args['linked_item_type'] as String?,
          );
          final remMap = createdRem['reminder'] is Map
              ? Map<String, dynamic>.from(createdRem['reminder'] as Map)
              : const <String, dynamic>{};
          final remId = (remMap['id'] ?? '').toString();
          final allRems = await _db.listReminders(includeCompleted: true);
          final verifiedRem = allRems.where((r) => r['id'] == remId).toList();
          if (remId.isEmpty || verifiedRem.isEmpty) {
            return _toolResult(
              ok: false,
              id: remId.isEmpty ? null : remId,
              reason: 'Could not verify the reminder was saved in storage.',
            );
          }
          final scheduled = await _notifications?.scheduleChatReminder(
                reminderId: remId,
                title: rTitle,
                dueDateIsoOrYmd: args['due_date'] as String?,
                voiceService: _voice,
                spokenName: _safeSpokenName(),
                userName: _safeUserName(),
                fallbackTime: _safeDefaultTodoTime(),
              ) ??
              false;
          if (!scheduled && _voice != null) {
            unawaited(_voice!.precacheAudioWithRetry(
              LocalNotificationService.buildReminderSpeech(
                title: rTitle,
                spokenName: _safeSpokenName(),
              ),
            ));
          }
          onTasksModified();
          return _toolResult(
            ok: true,
            id: remId,
            reason: 'Reminder saved and scheduled.',
            extra: {
              'status': 'created',
              'scheduled': scheduled,
              'reminder': verifiedRem.first,
            },
          );

        case 'delete_reminder':
          final rid = (args['reminder_id'] as String?)?.trim() ?? '';
          if (rid.isEmpty) {
            return _toolResult(ok: false, reason: 'reminder_id is required.');
          }
          final rems = await _db.listReminders(includeCompleted: true);
          final existingRem = rems.where((r) => r['id'] == rid).toList();
          if (existingRem.isEmpty) {
            return _toolResult(
              ok: false,
              id: rid,
              reason: 'No matching reminder was found.',
            );
          }
          final conf = await _db.createPendingAction(
            actionType: 'delete_reminder',
            title: "Delete reminder '${existingRem.first['title']}'?",
            summary: 'Removes this saved reminder.',
            payload: {'reminder_id': rid},
          );
          final staged = await _db.getPendingAction(conf.actionId);
          if (staged == null) {
            return _toolResult(
              ok: false,
              id: rid,
              reason: 'Could not stage the delete confirmation.',
            );
          }
          pendingConfirmations.add(conf);
          return _toolResult(
            ok: true,
            id: conf.actionId,
            reason: 'Confirmation required to delete reminder.',
            extra: {'status': 'confirmation_required', 'action_id': conf.actionId},
          );

        case 'remember_fact':
        case 'save_user_preference':
          final rawFact = (args['text'] ?? args['value'] ?? '').toString().trim();
          final rawKey = (args['key'] as String?)?.trim();
          final rawCat =
              (args['category'] as String?)?.trim() ?? MemoryCategory.fact;
          final pinned = args['pinned'] == true;
          final confirmedSensitive = args['confirmed_sensitive'] == true;
          if (rawFact.isEmpty) {
            return _toolResult(
              ok: false,
              reason: 'Nothing to remember was provided.',
            );
          }
          if (SensitiveMemoryGuard.isSensitive(rawFact) && !confirmedSensitive) {
            final conf = await _db.createPendingAction(
              actionType: 'confirm_sensitive_memory',
              title: 'Save personal detail to memory?',
              summary:
                  '"$rawFact"\n\nThis looks sensitive (health, finance, ID, address, or secret). Save it encrypted on this phone anyway?',
              payload: {
                'text': rawFact,
                'category': MemoryCategory.normalize(rawCat),
                'key': rawKey ?? '',
                'pinned': pinned,
              },
            );
            pendingConfirmations.add(conf);
            return _toolResult(
              ok: true,
              id: conf.actionId,
              reason: 'Asking user to confirm before saving sensitive detail.',
              extra: {
                'status': 'confirmation_required',
                'action_id': conf.actionId,
              },
            );
          }
          final item = await _db.upsertMemory(
            text: rawFact,
            category: rawCat,
            source: 'explicit',
            pinned: pinned,
            explicitKey:
                (rawKey != null && rawKey.isNotEmpty) ? rawKey : null,
          );
          if (item == null) {
            return _toolResult(
              ok: false,
              reason: 'Could not write memory to storage.',
            );
          }
          final verifiedItem = await _db.getMemoryById(item.id);
          if (verifiedItem == null) {
            return _toolResult(
              ok: false,
              id: item.id,
              reason: 'Could not verify the memory was saved.',
            );
          }
          return _toolResult(
            ok: true,
            id: verifiedItem.id,
            reason: 'Saved to long-term memory and verified.',
            extra: verifiedItem.toMap(),
          );

        case 'forget_memory':
          final query = (args['query'] ?? '').toString().trim();
          if (query.isEmpty) {
            return _toolResult(
              ok: false,
              reason: 'Tell me what you want to forget.',
            );
          }
          final allMems = await _db.listMemoryItems();
          final qLow = query.toLowerCase();
          final matches = allMems
              .where((m) =>
                  m.id.toLowerCase() == qLow ||
                  m.text.toLowerCase().contains(qLow) ||
                  qLow
                      .split(RegExp(r'\s+'))
                      .where((w) => w.length >= 3)
                      .any((w) => m.text.toLowerCase().contains(w)))
              .toList();
          if (matches.isEmpty) {
            return _toolResult(
              ok: false,
              reason: 'No saved memory matched "$query".',
            );
          }
          final preview = matches.map((m) => '• ${m.text}').take(4).join('\n');
          final conf = await _db.createPendingAction(
            actionType: 'forget_memory',
            title: matches.length == 1
                ? "Forget '${matches.first.text}'?"
                : 'Forget ${matches.length} matching memories?',
            summary: preview,
            payload: {
              'memory_ids': matches.map((m) => m.id).toList(),
              'query': query,
            },
          );
          pendingConfirmations.add(conf);
          return _toolResult(
            ok: true,
            id: conf.actionId,
            reason: 'Confirmation required to forget saved memory.',
            extra: {'status': 'confirmation_required', 'action_id': conf.actionId},
          );

        case 'get_user_preferences':
          final mems = await _db.getAllMemories();
          return _toolResult(
            ok: true,
            reason: 'Loaded ${mems.length} memory item(s).',
            extra: {'count': mems.length, 'memories': mems},
          );

        case 'read_unread_emails':
        case 'summarize_emails':
          if (!_email.isConfigured) {
            return _toolResult(
              ok: false,
              reason: 'Email is not linked yet.',
              extra: {'status': 'not_configured', 'message': 'Email not linked yet.'},
            );
          }
          try {
            final requested = (args['max_results'] as num?)?.toInt() ?? 6;
            final scanCount = requested < 12 ? 12 : (requested > 20 ? 20 : requested);
            final useWarmCache =
                name == 'read_unread_emails' && _email.hasFreshUnreadCache;
            final emails = await _email.readUnreadEmails(
              maxResults: scanCount,
              includeBody: !useWarmCache,
            );
            final ranked = EmailService.buildRankedInboxSnapshot(
              emails,
              maxReturned: requested.clamp(1, 10),
            );
            final filteredPromo = ranked['filtered_promo_count'] as int;
            final importantCount = ranked['important_count'] as int;
            return _toolResult(
              ok: true,
              reason:
                  'Scanned ${emails.length} unread: $importantCount important, $filteredPromo promo/newsletter filtered.',
              extra: {
                'status': 'ok',
                'count': (ranked['emails'] as List).length,
                ...ranked,
              },
            );
          } catch (e) {
            DiagnosticLogService.instance.log(
              'Email',
              'readUnreadEmails tool error: ${e.runtimeType}',
            );
            return _toolResult(
              ok: false,
              reason: 'Could not reach inbox right now (${e.runtimeType}).',
              extra: {
                'status': 'error',
                'message': 'Could not reach inbox right now (${e.runtimeType}).',
              },
            );
          }

        case 'search_emails':
          if (!_email.isConfigured) {
            return _toolResult(
              ok: false,
              reason: 'Email is not linked yet.',
              extra: {'status': 'not_configured', 'message': 'Email not linked yet.'},
            );
          }
          try {
            final requestedMax =
                ((args['max_results'] as num?)?.toInt() ?? 25).clamp(1, 50);
            final emails = await _email.searchEmails(
              (args['query'] as String?) ?? '',
              maxResults: 50,
              includeBody: true,
            );
            final totalFound = emails.length;
            final shown = emails.take(requestedMax).toList();
            final cleaned = shown.map((m) {
              final cls = EmailService.classifyEmail(m);
              final rawDate = (m['date'] ?? '').toString();
              return {
                'id': (m['id'] ?? '').toString(),
                'sender': cls.senderDisplay,
                'subject': (m['subject'] ?? '(No subject)').toString(),
                'snippet': EmailService.cleanHtmlSnippet(
                  (m['snippet'] ?? m['body'] ?? '').toString(),
                  maxChars: 220,
                ),
                'date': rawDate,
                'friendly_date': (m['friendly_date'] ??
                        TimeFormatter.formatFriendlyDateTime(rawDate))
                    .toString(),
                if (m['folder'] != null) 'folder': m['folder'].toString(),
                'category': cls.category,
              };
            }).toList();
            return _toolResult(
              ok: true,
              reason: totalFound == 0
                  ? 'No matching emails found across read, unread, promotions, and spam.'
                  : 'Found $totalFound matching email(s) across the full mailbox.',
              extra: {
                'status': 'ok',
                'count': cleaned.length,
                'total_found': totalFound,
                'has_more': totalFound > shown.length,
                'emails': cleaned,
              },
            );
          } catch (e) {
            DiagnosticLogService.instance.log(
              'Email',
              'searchEmails tool error: ${e.runtimeType}',
            );
            return _toolResult(
              ok: false,
              reason: 'Email search failed (${e.runtimeType}).',
              extra: {
                'status': 'error',
                'message': 'Email search failed (${e.runtimeType}).',
              },
            );
          }

        case 'draft_email':
          if (!_email.isConfigured) {
            return _toolResult(
              ok: false,
              reason: 'Email is not linked yet.',
              extra: {'status': 'not_configured', 'message': 'Email not linked yet.'},
            );
          }
          final draftRes = await _email.draftEmail(
            to: (args['to'] as String?) ?? '',
            subject: (args['subject'] as String?) ?? '(No subject)',
            body: (args['body'] as String?) ?? '',
          );
          return _toolResult(
            ok: draftRes['ok'] == true,
            id: draftRes['id']?.toString(),
            reason: (draftRes['reason'] ?? draftRes['message'] ?? '').toString(),
            extra: draftRes,
          );

        case 'send_email':
          if (!_email.isConfigured) {
            return _toolResult(
              ok: false,
              reason: 'Email is not linked yet.',
              extra: {'status': 'not_configured', 'message': 'Email not linked yet.'},
            );
          }
          final to = (args['to'] as String?)?.trim() ?? '';
          if (to.isEmpty) {
            return _toolResult(
              ok: false,
              reason: 'Recipient email address is required.',
            );
          }
          final subject = (args['subject'] as String?) ?? '';
          final body = (args['body'] as String?) ?? '';
          final conf = await _db.createPendingAction(
            actionType: 'send_email',
            title: 'Send Email to $to',
            summary: 'Subject: "$subject"\n\n$body',
            payload: {'to': to, 'subject': subject, 'body': body},
          );
          final staged = await _db.getPendingAction(conf.actionId);
          if (staged == null) {
            return _toolResult(
              ok: false,
              reason: 'Could not stage the email confirmation.',
            );
          }
          pendingConfirmations.add(conf);
          return _toolResult(
            ok: true,
            id: conf.actionId,
            reason: 'Confirmation required before sending email.',
            extra: {'status': 'confirmation_required', 'action_id': conf.actionId},
          );

        case 'list_calendar_events':
          if (!_calendar.isConfigured) {
            return _toolResult(
              ok: false,
              reason: 'Calendar access is off.',
              extra: {
                'status': 'not_configured',
                'permission_required': true,
                'permanently_denied': _calendar.isPermanentlyDenied,
                'message': 'Calendar access off.',
              },
            );
          }
          final rawDate = (args['date'] as String?)?.trim() ?? '';
          final parsedDate = _parseDateYmd(rawDate);
          final daysAhead = (args['days_ahead'] as num?)?.toInt() ?? 7;
          final evs = parsedDate != null
              ? await _calendar.listEventsWindow(
                  start: DateTime(
                      parsedDate.year, parsedDate.month, parsedDate.day),
                  end: DateTime(parsedDate.year, parsedDate.month,
                      parsedDate.day, 23, 59, 59),
                )
              : await _calendar.listEventsWindow(daysAhead: daysAhead);
          return _toolResult(
            ok: true,
            reason: 'Loaded ${evs.length} calendar event(s).',
            extra: {'status': 'ok', 'count': evs.length, 'events': evs},
          );

        case 'create_calendar_event':
          final title = (args['title'] as String?)?.trim() ?? '';
          final allDay = args['all_day'] == true;
          final rawDate = (args['date'] as String?)?.trim() ?? '';
          final baseDate = _parseDateYmd(rawDate) ?? DateTime.now();
          final parsedStartTime =
              _parseTimeHm((args['start_time'] as String?) ?? '');
          final startDt = allDay
              ? DateTime(baseDate.year, baseDate.month, baseDate.day)
              : DateTime(
                  baseDate.year,
                  baseDate.month,
                  baseDate.day,
                  parsedStartTime?.hour ?? 9,
                  parsedStartTime?.minute ?? 0,
                );
          DateTime? endDt;
          final parsedEndTime =
              _parseTimeHm((args['end_time'] as String?) ?? '');
          final durMins = (args['duration_minutes'] as num?)?.toInt();
          if (!allDay) {
            if (parsedEndTime != null) {
              endDt = DateTime(
                baseDate.year,
                baseDate.month,
                baseDate.day,
                parsedEndTime.hour,
                parsedEndTime.minute,
              );
              if (!endDt.isAfter(startDt)) {
                endDt = startDt.add(const Duration(hours: 1));
              }
            } else if (durMins != null && durMins > 0) {
              endDt = startDt.add(Duration(minutes: durMins));
            } else {
              endDt = startDt.add(const Duration(hours: 1));
            }
          }

          final createdCal = await _calendar.createEvent(
            title: title,
            start: startDt,
            end: endDt,
            allDay: allDay,
            description: args['description'] as String?,
            location: args['location'] as String?,
            reminderMinutes:
                (args['reminder_minutes'] as num?)?.toInt() ?? 10,
            recurrence: args['recurrence'] as String?,
          );
          if (createdCal['ok'] == true) {
            await _db.saveTrackedCalendarEvent({
              ...createdCal,
              'event_id': createdCal['id'],
            });
            onTasksModified();
          }
          return createdCal;

        case 'update_calendar_event':
          var eventId = (args['event_id'] as String?)?.trim() ?? '';
          var calId = '';
          if (eventId.isNotEmpty) {
            final tracked = await _db.getTrackedCalendarEvent(eventId);
            if (tracked != null) {
              calId = (tracked['calendar_id'] ?? '').toString();
            }
          }
          final namedTitle = (args['event_title'] as String?)?.trim() ?? '';
          if (calId.isEmpty && namedTitle.isNotEmpty) {
            final found = await _calendar.findWritableEventByTitle(namedTitle);
            if (found != null && (found.event.eventId ?? '').isNotEmpty) {
              eventId = found.event.eventId!;
              calId = found.calendarId;
            }
          }
          if (eventId.isEmpty || calId.isEmpty) {
            return _toolResult(
              ok: false,
              reason:
                  'Could not find that Iky-created calendar event. Name the exact event title if you want to edit an existing event.',
            );
          }
          final dStr = (args['date'] as String?)?.trim() ?? '';
          final tStr = (args['start_time'] as String?)?.trim() ?? '';
          final eStr = (args['end_time'] as String?)?.trim() ?? '';
          final dParsed = dStr.isNotEmpty ? _parseDateYmd(dStr) : null;
          final tParsed = tStr.isNotEmpty ? _parseTimeHm(tStr) : null;
          final eParsed = eStr.isNotEmpty ? _parseTimeHm(eStr) : null;
          DateTime? nextStart;
          if (dParsed != null || tParsed != null) {
            final tracked = await _db.getTrackedCalendarEvent(eventId);
            final prev = DateTime.tryParse(
                    (tracked?['start_iso'] ?? '').toString()) ??
                DateTime.now();
            final bd = dParsed ?? prev;
            nextStart = DateTime(
              bd.year,
              bd.month,
              bd.day,
              tParsed?.hour ?? prev.hour,
              tParsed?.minute ?? prev.minute,
            );
          }
          DateTime? nextEnd;
          if (eParsed != null && (nextStart != null || dParsed != null)) {
            final bd = nextStart ?? dParsed!;
            nextEnd = DateTime(
                bd.year, bd.month, bd.day, eParsed.hour, eParsed.minute);
          }
          final upRes = await _calendar.updateEvent(
            calendarId: calId,
            eventId: eventId,
            title: args['title'] as String?,
            start: nextStart,
            end: nextEnd,
            allDay: args['all_day'] as bool?,
            description: args['description'] as String?,
            location: args['location'] as String?,
            reminderMinutes: (args['reminder_minutes'] as num?)?.toInt(),
          );
          if (upRes['ok'] == true) {
            await _db.saveTrackedCalendarEvent({
              ...upRes,
              'event_id': upRes['id'],
            });
            onTasksModified();
          }
          return upRes;

        case 'delete_calendar_event':
          var eventId = (args['event_id'] as String?)?.trim() ?? '';
          var calId = '';
          if (eventId.isNotEmpty) {
            final tracked = await _db.getTrackedCalendarEvent(eventId);
            if (tracked != null) {
              calId = (tracked['calendar_id'] ?? '').toString();
            }
          }
          final namedTitle = (args['event_title'] as String?)?.trim() ?? '';
          if (calId.isEmpty && namedTitle.isNotEmpty) {
            final found = await _calendar.findWritableEventByTitle(namedTitle);
            if (found != null && (found.event.eventId ?? '').isNotEmpty) {
              eventId = found.event.eventId!;
              calId = found.calendarId;
            }
          }
          if (eventId.isEmpty || calId.isEmpty) {
            return _toolResult(
              ok: false,
              reason:
                  'Only Iky-created events or an explicitly named writable event can be removed.',
            );
          }
          final delRes = await _calendar.deleteEvent(
            calendarId: calId,
            eventId: eventId,
          );
          if (delRes['ok'] == true) {
            await _db.deleteTrackedCalendarEvent(eventId);
            onTasksModified();
          }
          return delRes;

        case 'get_today_agenda':
          if (!_calendar.isConfigured) {
            return _toolResult(
              ok: false,
              reason: 'Calendar access is off.',
              extra: {
                'status': 'not_configured',
                'permission_required': true,
                'permanently_denied': _calendar.isPermanentlyDenied,
                'message': 'Calendar access off.',
              },
            );
          }
          final evs = await _calendar.getTodayAgenda();
          return _toolResult(
            ok: true,
            reason: 'Loaded ${evs.length} event(s) for today.',
            extra: {'status': 'ok', 'count': evs.length, 'events': evs},
          );

        case 'list_upcoming_events':
          if (!_calendar.isConfigured) {
            return _toolResult(
              ok: false,
              reason: 'Calendar access is off.',
              extra: {
                'status': 'not_configured',
                'permission_required': true,
                'permanently_denied': _calendar.isPermanentlyDenied,
                'message': 'Calendar access off.',
              },
            );
          }
          final evs = await _calendar.listUpcomingEvents(
            daysAhead: (args['days_ahead'] as num?)?.toInt() ?? 7,
          );
          return _toolResult(
            ok: true,
            reason: 'Loaded ${evs.length} upcoming event(s).',
            extra: {'status': 'ok', 'count': evs.length, 'events': evs},
          );

        case 'web_search':
          final res = await WebSearchService.searchWeb(
            (args['query'] as String?) ?? '',
          );
          return _toolResult(
            ok: res['error'] == null,
            reason: res['error']?.toString() ?? 'Web lookup complete.',
            extra: res,
          );

        case 'lock_screen':
          final lockRes = await _runDeviceLockWithSpeech(
            pendingConfirmations: pendingConfirmations,
          );
          return lockRes;

        default:
          return _toolResult(ok: false, reason: 'Unknown tool $name.');
      }
    } catch (e) {
      DiagnosticLogService.instance.log(
        'Agent',
        'Tool $name failed: ${e.runtimeType}',
      );
      return _toolResult(
        ok: false,
        reason: 'Could not complete $name (${e.runtimeType}).',
      );
    }
  }

  Future<Map<String, dynamic>> resolveConfirmation({
    required String actionId,
    required bool confirm,
  }) async {
    final action = await _db.getPendingAction(actionId);
    if (action == null) {
      return {'ok': false, 'id': actionId, 'reason': 'Request expired.', 'message': 'Request expired.'};
    }

    await _db.markPendingActionResolved(actionId, confirm);
    if (!confirm) {
      return {
        'ok': true,
        'id': actionId,
        'reason': 'Cancelled by user.',
        'message': 'Cancelled, boss.',
        'tasks_modified': false,
      };
    }

    switch (action.actionType) {
      case 'send_email':
        if (!_email.isConfigured) {
          return {
            'ok': false,
            'id': actionId,
            'reason': 'Email is not linked.',
            'message': 'Email is not linked.',
          };
        }
        try {
          final res = await _email.sendEmailDirect(
            to: (action.payload['to'] ?? '').toString(),
            subject: (action.payload['subject'] ?? '').toString(),
            body: (action.payload['body'] ?? '').toString(),
          );
          final sentOk = res['ok'] == true || res['status'] == 'sent';
          return {
            'ok': sentOk,
            'id': res['id'] ?? actionId,
            'reason': (res['reason'] ?? res['message'] ?? '').toString(),
            'message': (res['message'] ?? (sentOk ? 'Email sent.' : 'Could not send email.')).toString(),
            'tasks_modified': false,
          };
        } catch (e) {
          return {
            'ok': false,
            'id': actionId,
            'reason': 'Could not send right now (${e.runtimeType}).',
            'message': 'Could not send right now.',
          };
        }

      case 'delete_task':
        final tid = (action.payload['task_id'] ?? '').toString();
        final title = (action.payload['task_title'] ?? '').toString();
        final deleted = await _db.deleteTask(
          tid,
          caller: 'GeminiAgentService.confirmDelete',
        );
        final stillExists = await _db.getTask(tid);
        final verifiedRemoved = deleted && stillExists == null;
        if (verifiedRemoved) {
          await _notifications?.cancelTaskSchedule(
            tid,
            taskTitle: title.isNotEmpty ? title : null,
            voiceService: _voice,
            spokenName: _safeSpokenName(),
          );
          final all = await _db.listTasks();
          await _notifications?.syncScheduledTasks(
            all,
            voiceService: _voice,
            spokenName: _safeSpokenName(),
          );
        }
        return {
          'ok': verifiedRemoved,
          'id': tid,
          'reason': verifiedRemoved ? 'Task deleted and verified.' : 'Task could not be removed from database.',
          'message': verifiedRemoved ? 'Task deleted.' : 'Could not delete that task.',
          'tasks_modified': verifiedRemoved,
        };

      case 'delete_reminder':
        final rid = (action.payload['reminder_id'] ?? '').toString();
        String? title;
        final existingList = await _db.listReminders(includeCompleted: true);
        for (final r in existingList) {
          if (r['id'] == rid) {
            title = r['title']?.toString();
            break;
          }
        }
        final deleted = await _db.deleteReminder(rid, caller: 'GeminiAgent.Confirm');
        if (deleted) {
          await _notifications?.cancelChatReminder(
            rid,
            title: title,
            voiceService: _voice,
            spokenName: _safeSpokenName(),
          );
        }
        final rems = await _db.listReminders(includeCompleted: true);
        final stillExists = rems.any((r) => r['id'] == rid);
        final verifiedRemoved = deleted && !stillExists;
        return {
          'ok': verifiedRemoved,
          'id': rid,
          'reason': verifiedRemoved ? 'Reminder removed and verified.' : 'Reminder could not be removed.',
          'message': verifiedRemoved ? 'Reminder removed.' : 'Could not remove that reminder.',
          'tasks_modified': verifiedRemoved,
        };

      case 'confirm_sensitive_memory':
        final factText = (action.payload['text'] ?? '').toString().trim();
        final cat = (action.payload['category'] ?? 'fact').toString();
        final expKey = (action.payload['key'] ?? '').toString().trim();
        final pinned = action.payload['pinned'] == true;
        final saved = await _db.upsertMemory(
          text: factText,
          category: cat,
          source: 'explicit',
          pinned: pinned,
          explicitKey: expKey.isNotEmpty ? expKey : null,
        );
        final verified =
            saved != null ? await _db.getMemoryById(saved.id) : null;
        return {
          'ok': verified != null,
          'id': verified?.id,
          'reason': verified != null
              ? 'Saved to memory.'
              : 'Could not save memory.',
          'message': verified != null
              ? 'Remembered: "${verified.text}"'
              : 'Could not save that memory.',
          'tasks_modified': false,
        };

      case 'forget_memory':
        final ids = (action.payload['memory_ids'] as List<dynamic>? ?? const [])
            .map((e) => e.toString())
            .toList();
        int deletedCount = 0;
        for (final mid in ids) {
          if (await _db.deleteMemory(mid)) deletedCount++;
        }
        return {
          'ok': deletedCount > 0,
          'id': ids.isNotEmpty ? ids.first : actionId,
          'reason': deletedCount > 0
              ? 'Removed $deletedCount memory item(s).'
              : 'Memory already removed.',
          'message': deletedCount > 0
              ? 'Forgotten ($deletedCount removed from memory).'
              : 'Already forgotten.',
          'tasks_modified': false,
        };

      case 'lock_screen':
        if (_deviceActions == null) {
          return {
            'ok': false,
            'id': actionId,
            'reason': 'Device actions are unavailable here.',
            'message': 'Screen lock is unavailable right now.',
          };
        }
        if (_voice != null && _voice!.hasVoiceKey && _voice!.readUpdatesAloud) {
          unawaited(_voice!.speak('Locking now.', isPreview: true));
        }
        if (_lockDelay > Duration.zero) {
          await Future<void>.delayed(_lockDelay);
        }
        final res = await _deviceActions!.lockScreen();
        return {
          'ok': res.ok,
          'id': actionId,
          'reason': res.message,
          'message': res.message,
        };

      default:
        return {'ok': true, 'id': actionId, 'reason': 'Done.', 'message': 'Done.'};
    }
  }

  Future<AgentResponse> executeLockScreenIntent() async {
    final pendingConfirmations = <ActionConfirmation>[];
    final res = await _runDeviceLockWithSpeech(
      pendingConfirmations: pendingConfirmations,
    );
    if (pendingConfirmations.isNotEmpty) {
      return AgentResponse(
        reply: (res['reason'] ?? 'Tap Confirm to lock your phone screen.').toString(),
        toolCalls: ['lock_screen'],
        confirmation: pendingConfirmations.first,
      );
    }
    return AgentResponse(
      reply: (res['reason'] ?? 'Done.').toString(),
      toolCalls: ['lock_screen'],
      actionType:
          res['needs_permission'] == true ? 'open_device_actions' : null,
      actionLabel:
          res['needs_permission'] == true ? 'Enable Screen Lock' : null,
    );
  }

  Future<Map<String, dynamic>> _runDeviceLockWithSpeech({
    required List<ActionConfirmation> pendingConfirmations,
  }) async {
    if (_deviceActions == null) {
      return _toolResult(
        ok: false,
        reason: 'Device actions are unavailable right now.',
      );
    }
    final active = await _deviceActions!.refreshStatus();
    if (!active && !_deviceActions!.canAttemptLock) {
      return _toolResult(
        ok: false,
        reason:
            'Screen lock permission is off. Turn it on in Settings -> Device actions.',
        extra: {'needs_permission': true},
      );
    }

    if (_deviceActions!.askBeforeLocking) {
      final conf = await _db.createPendingAction(
        actionType: 'lock_screen',
        title: 'Lock phone screen?',
        summary: 'Locks your display right away.',
        payload: const {},
      );
      pendingConfirmations.add(conf);
      return _toolResult(
        ok: true,
        id: conf.actionId,
        reason: 'Tap Confirm below to lock your screen.',
      );
    }

    if (_voice != null && _voice!.hasVoiceKey && _voice!.readUpdatesAloud) {
      unawaited(_voice!.speak('Locking now.', isPreview: true));
    }
    if (_lockDelay > Duration.zero) {
      await Future<void>.delayed(_lockDelay);
    }
    final res = await _deviceActions!.lockScreen();
    return _toolResult(
      ok: res.ok,
      reason: res.message,
      extra: {
        if (res.needsPermission) 'needs_permission': true,
      },
    );
  }

  /// Streams real SSE response tokens as they arrive from Gemini, running tools in parallel.
  Stream<AgentStreamEvent> streamMessage({
    required String userMessage,
    List<ChatMessage> history = const [],
    String? conversationId,
    CancellationToken? cancelToken,
    LatencyTrace? trace,
  }) async* {
    final totalSw = Stopwatch()..start();
    if (cancelToken?.isCancelled == true) {
      trace?.cancelled = true;
      return;
    }

    // 1. Instant local intents (zero LLM call, <15ms!) — always works even
    // when Gemini key is invalid/missing or the device is offline.
    AgentResponse? instant;
    try {
      instant = await _tryInstantLocalIntent(userMessage, history: history);
    } catch (localErr) {
      DiagnosticLogService.instance.log(
        'Chat',
        'Local shortcut error: ${localErr.runtimeType}: $localErr',
      );
      yield AgentStreamEvent.done(AgentResponse(
        reply:
            "I couldn't read your local saved items right now.\n\nDetails: `${localErr.runtimeType}`",
        isIncomplete: true,
        incompleteReason: 'Local error',
      ));
      return;
    }
    if (cancelToken?.isCancelled == true) {
      trace?.cancelled = true;
      return;
    }
    if (instant != null) {
      lastFirstTokenMs = totalSw.elapsedMilliseconds;
      trace?.intent = 'local_instant';
      trace?.mark('first_token');
      yield AgentStreamEvent.done(AgentResponse(
        reply: instant.reply,
        toolCalls: instant.toolCalls,
        confirmation: instant.confirmation,
        tasksModified: instant.tasksModified,
        firstTokenMs: lastFirstTokenMs,
        actionType: instant.actionType,
        actionLabel: instant.actionLabel,
      ));
      return;
    }

    // Do not fire repeated LLM requests when the saved key is already known rejected.
    if (!_secrets.hasProxy && _secrets.isGeminiKeyKnownRejected) {
      final lastReason = _secrets.geminiKeyLastVerifyResult ?? 'Key rejected';
      yield AgentStreamEvent.done(AgentResponse(
        reply:
            "Your Gemini key isn't accepted right now — local shortcuts (tasks, time, lock screen) still work.\n\nDetails: `$lastReason`",
        isIncomplete: true,
        incompleteReason: 'Key rejected',
        actionType: 'open_ai_setup',
        actionLabel: 'Fix AI Key',
      ));
      return;
    }

    final key = await _secrets.readSecret(SecretKeyType.geminiApiKey);
    if (!_secrets.hasProxy && key.isEmpty) {
      final offlineTask = await _tryOfflineTaskParse(userMessage);
      if (offlineTask != null) {
        yield AgentStreamEvent.done(offlineTask);
        return;
      }
      final name = _safeUserName();
      final who = name.isNotEmpty ? ', $name' : '';
      yield AgentStreamEvent.done(AgentResponse(
        reply:
            "Your AI key isn't connected right now$who. Add your Google Gemini key to keep chatting — your local tasks and reminders still work anytime.",
        actionType: 'open_ai_setup',
        actionLabel: 'Fix AI Key',
      ));
      return;
    }

    final nowLocal = DateTime.now();
    final todayDateLine =
        'Today is ${DateFormat('EEEE, MMM d, y').format(nowLocal)} (current local time ${TimeFormatter.formatDateTimeTime(nowLocal)}).';
    final timeModeNote = TimeFormatter.defaultUse24Hour
        ? 'Time preference: 24-hour format (e.g. 08:30, 14:00).'
        : 'Time preference: 12-hour AM/PM format (e.g. 8:30 AM, 2:00 PM).';
    final memBlock = await _db.formatMemoriesForPrompt(query: userMessage);
    final rollingSummary = (conversationId != null && conversationId.isNotEmpty)
        ? await _db.getConversationSummary(conversationId)
        : '';
    final summaryBlock = rollingSummary.trim().isNotEmpty
        ? 'CONVERSATION SUMMARY SO FAR:\n${rollingSummary.trim()}'
        : '';
    final sysText = [
      _buildSystemInstruction(_safeUserName()).trim(),
      todayDateLine,
      timeModeNote,
      if (memBlock.isNotEmpty) memBlock,
      if (summaryBlock.isNotEmpty) summaryBlock,
    ].join('\n\n');

    final baseContents = buildCleanHistoryContents(history);
    baseContents.add({
      'role': 'user',
      'parts': [
        {'text': userMessage}
      ],
    });

    if (!_discoveryAttempted) {
      await discoverFastestModel();
    }

    final now = DateTime.now();
    final orderedModels = <String>[
      if (_discoveredModel != null) _discoveredModel!,
      if (_lastWorkingModel != null) _lastWorkingModel!,
      _secrets.geminiModel,
      ...modelPriority,
    ];
    final candidates = <String>[];
    for (final m in orderedModels) {
      final clean = m.trim();
      if (clean.isEmpty || candidates.contains(clean)) continue;
      final blockedUntil = _failedUntil[clean];
      if (blockedUntil != null && blockedUntil.isAfter(now)) continue;
      candidates.add(clean);
    }
    if (candidates.isEmpty) {
      candidates.addAll([_secrets.geminiModel, ...modelPriority]);
    }
    // Try cached/discovered model + at most 1 fast fallback so failing keys fail fast.
    final activeCandidates = candidates.take(2).toList();

    final tools = _toolsForIntent(userMessage, history: history);
    bool tasksModified = false;
    lastErrorKind = null;
    ({String kind, int? code, String? detail})? finalError;

    for (final model in activeCandidates) {
      final contents = List<Map<String, dynamic>>.from(baseContents);
      final executedTools = <String>[];
      final pendingConfirmations = <ActionConfirmation>[];
      final replyBuffer = StringBuffer();
      int? ttftMs;
      bool modelFailed = false;
      bool emailSetupNeeded = false;
      bool calendarPermissionNeeded = false;
      bool calendarPermanentlyDenied = false;
      bool deviceActionSetupNeeded = false;
      bool anyWriteSucceeded = false;
      String? lastWriteFailureReason;
      Map<String, dynamic>? createdCalendarEvent;
      Map<String, dynamic>? createdTodoPayload;
      List<Map<String, dynamic>>? emailActionsPayload;
      String? lastFinishReason;
      int? lastPromptTokens;
      int? lastCandidatesTokens;
      int? lastThoughtsTokens;
      int totalSseChunks = 0;
      bool hadMalformedSse = false;
      bool didAutoContinue = false;

      for (int step = 0; step < 5; step++) {
        bool allowThinkingCfg = _supportsThinkingConfig(model);
        bool retryWithoutThinking = false;
        final fnCalls = <Map<String, dynamic>>[];
        final modelParts = <Map<String, dynamic>>[];
        bool hadHttpError = false;
        String? stepFinishReason;
        bool stepHadMalformedSse = false;
        final stepPreLen = replyBuffer.length;

        do {
          retryWithoutThinking = false;
          hadHttpError = false;
          stepFinishReason = null;
          stepHadMalformedSse = false;
          fnCalls.clear();
          modelParts.clear();

          final payload = <String, dynamic>{
            'systemInstruction': {
              'parts': [
                {'text': sysText}
              ],
            },
            'contents': contents,
            if (tools.isNotEmpty)
              'tools': [
                {'functionDeclarations': tools}
              ],
            'generationConfig': {
              'temperature': 0.35,
              'maxOutputTokens': 2048,
              if (allowThinkingCfg) 'thinkingConfig': {'thinkingBudget': 0},
            },
          };

          trace?.model = model;
          trace?.mark('request_start');
          await for (final ev in _streamGeminiSse(
            apiKey: key,
            model: model,
            payload: payload,
            cancelToken: cancelToken,
            trace: trace,
            retryOnTimeout: activeCandidates.length <= 1,
          )) {
            if (cancelToken?.isCancelled == true) {
              trace?.cancelled = true;
              return;
            }
            if (ev.error != null) {
              if (ev.error!.code == 400 && allowThinkingCfg) {
                allowThinkingCfg = false;
                _modelsWithoutThinking.add(model.toLowerCase().trim());
                retryWithoutThinking = true;
                DiagnosticLogService.instance.log(
                  'Chat',
                  'Retrying $model step $step without thinkingConfig after HTTP 400',
                );
                break;
              }
              hadHttpError = true;
              finalError = ev.error;
              lastErrorKind = ev.error!.kind;
              break;
            }
            if (ev.finishReason != null && ev.finishReason!.isNotEmpty) {
              stepFinishReason = ev.finishReason;
              lastFinishReason = ev.finishReason;
              trace?.finishReason = ev.finishReason;
            }
            if (ev.usage != null) {
              lastPromptTokens = ev.usage!['promptTokenCount'] ?? lastPromptTokens;
              lastCandidatesTokens =
                  ev.usage!['candidatesTokenCount'] ?? lastCandidatesTokens;
              lastThoughtsTokens =
                  ev.usage!['thoughtsTokenCount'] ?? lastThoughtsTokens;
              trace?.promptTokens = lastPromptTokens;
              trace?.candidatesTokens = lastCandidatesTokens;
              trace?.thoughtsTokens = lastThoughtsTokens;
            }
            if (ev.sseChunkCount != null) {
              totalSseChunks = ev.sseChunkCount!;
              trace?.sseChunks = totalSseChunks;
            }
            if (ev.malformedSse) {
              stepHadMalformedSse = true;
              hadMalformedSse = true;
            }
            if (ev.rawPart != null) {
              // Preserve verbatim Gemini part (including thoughtSignature & functionCall.id)
              modelParts.add(ev.rawPart!);
              final fc = ev.rawPart!['functionCall'];
              if (fc is Map) {
                fnCalls.add(Map<String, dynamic>.from(fc));
              }
            }
            if (ev.textDelta != null && ev.textDelta!.isNotEmpty) {
              if (ttftMs == null) {
                ttftMs = totalSw.elapsedMilliseconds;
                lastFirstTokenMs = ttftMs;
                trace?.mark('first_token');
              }
              replyBuffer.write(ev.textDelta);
              if (ev.rawPart == null) {
                modelParts.add({'text': ev.textDelta});
              }
              yield AgentStreamEvent.token(ev.textDelta);
            }
          }
          if (cancelToken?.isCancelled == true) {
            trace?.cancelled = true;
            return;
          }
        } while (retryWithoutThinking);

        final partialAfterStep = replyBuffer.toString().trim();
        final stepProducedNewPartial = replyBuffer.length > stepPreLen;
        final needsAutoContinue = !didAutoContinue &&
            partialAfterStep.isNotEmpty &&
            fnCalls.isEmpty &&
            ((stepFinishReason != null && stepFinishReason != 'STOP') ||
                hadHttpError ||
                stepHadMalformedSse);

        if (needsAutoContinue && stepProducedNewPartial) {
          didAutoContinue = true;
          DiagnosticLogService.instance.log(
            'Chat',
            'Auto-continuing partial reply on $model (finish=${stepFinishReason ?? 'none'}, err=${finalError?.kind ?? 'none'}, malformed=$stepHadMalformedSse)',
          );
          if (modelParts.isNotEmpty) {
            contents.add({'role': 'model', 'parts': modelParts});
          } else {
            contents.add({
              'role': 'model',
              'parts': [
                {'text': partialAfterStep}
              ],
            });
          }
          contents.add({
            'role': 'user',
            'parts': [
              {
                'text':
                    'Continue from exactly where you stopped without repeating any earlier text.'
              }
            ],
          });
          continue;
        }

        if (hadHttpError) {
          if (partialAfterStep.isNotEmpty && fnCalls.isEmpty) {
            trace?.finishReason ??= 'ERROR_INTERRUPTED';
            yield AgentStreamEvent.done(AgentResponse(
              reply: partialAfterStep,
              toolCalls: executedTools,
              confirmation: pendingConfirmations.isNotEmpty
                  ? pendingConfirmations.first
                  : null,
              tasksModified: tasksModified,
              firstTokenMs: ttftMs ?? totalSw.elapsedMilliseconds,
              isIncomplete: true,
              incompleteReason: finalError?.kind == 'timeout'
                  ? 'Timed out'
                  : 'Incomplete',
              finishReason: lastFinishReason ?? 'ERROR_INTERRUPTED',
              promptTokens: lastPromptTokens,
              candidatesTokens: lastCandidatesTokens,
              thoughtsTokens: lastThoughtsTokens,
            ));
            return;
          }
          if (finalError?.kind == 'no_internet' ||
              finalError?.kind == 'http_401' ||
              finalError?.kind == 'http_403' ||
              finalError?.kind == 'http_429') {
            modelFailed = true;
            break;
          }
          _failedUntil[model] = DateTime.now().add(const Duration(minutes: 5));
          modelFailed = true;
          break;
        }

        if (fnCalls.isEmpty) {
          var finalReply = replyBuffer.toString().trim();
          final stillIncomplete =
              (stepFinishReason != null && stepFinishReason != 'STOP') ||
                  stepHadMalformedSse ||
                  hadMalformedSse && stepFinishReason != 'STOP';
          if (finalReply.isNotEmpty) {
            _lastWorkingModel = model;
            _failedUntil.remove(model);

            // Phase B: Guard against false "added/done/saved" or stalling "let's check" ONLY on task queries!
            if (!stillIncomplete &&
                ((_isTaskOrCalendarQuery(userMessage) &&
                        _looksLikeStallingCheck(finalReply)) ||
                    (_isStatusVerificationQuestion(userMessage) &&
                        !executedTools.any((t) =>
                            t == 'list_todos' ||
                            t == 'list_tasks' ||
                            t == 'list_calendar_events' ||
                            t == 'list_reminders')))) {
              final verifiedState = await _buildLiveTasksOverviewReply();
              finalReply = verifiedState.reply;
              executedTools.addAll(verifiedState.toolCalls);
            } else if (!stillIncomplete &&
                _claimsWriteSuccess(finalReply) &&
                !anyWriteSucceeded) {
              if (lastWriteFailureReason != null) {
                finalReply =
                    "I couldn't save that right now: $lastWriteFailureReason";
              } else {
                final recovered = await _tryDeterministicTodoOrTaskFallback(
                  userMessage,
                  history: history,
                );
                if (recovered != null) {
                  yield AgentStreamEvent.done(recovered);
                  return;
                }
                finalReply =
                    'Nothing was saved yet — tell me the exact title (and optional date/time) and I will add it right away.';
              }
            } else if (lastWriteFailureReason != null &&
                !anyWriteSucceeded &&
                _claimsWriteSuccess(finalReply) &&
                executedTools.any((t) =>
                    t == 'add_todo' ||
                    t == 'create_task' ||
                    t == 'create_calendar_event')) {
              finalReply =
                  "I couldn't save that right now: $lastWriteFailureReason";
            }

            // Capture pending proposal if the bot just asked a clarifying add question
            if (createdTodoPayload == null &&
                createdCalendarEvent == null &&
                _asksClarificationForAdd(finalReply)) {
              _pendingProposal = _extractPendingProposalFromText(userMessage);
            }

            String? actType;
            String? actLabel;
            String? secType;
            String? secLabel;
            Map<String, dynamic>? actPayload;
            if (createdTodoPayload != null) {
              final todoTitle =
                  (createdTodoPayload!['title'] ?? 'to-do').toString();
              final whenTxt =
                  (createdTodoPayload!['display_when'] ?? '').toString();
              final cardLine = whenTxt.isNotEmpty
                  ? 'Added: **$todoTitle** — $whenTxt'
                  : 'Added: **$todoTitle**';
              if (!finalReply.toLowerCase().contains('added:')) {
                finalReply = '$cardLine\n\n$finalReply';
              }
              actType = 'open_tasks';
              actLabel = 'View in Tasks';
              secType = 'undo_todo';
              secLabel = 'Undo';
              actPayload = createdTodoPayload;
              _pendingProposal = null;
            } else if (createdCalendarEvent != null) {
              actType = 'open_calendar';
              actLabel = 'Open in Calendar';
              secType = 'undo_calendar_event';
              secLabel = 'Undo';
              actPayload = createdCalendarEvent;
              _pendingProposal = null;
            } else if (emailSetupNeeded) {
              actType = 'open_email_setup';
              actLabel = 'Connect Email';
            } else if (calendarPermissionNeeded) {
              actType = calendarPermanentlyDenied
                  ? 'open_app_settings'
                  : 'open_calendar_permission';
              actLabel = calendarPermanentlyDenied
                  ? 'Open Settings'
                  : 'Allow Calendar';
            } else if (deviceActionSetupNeeded) {
              actType = 'open_device_actions';
              actLabel = 'Enable Screen Lock';
            } else if (emailActionsPayload != null &&
                emailActionsPayload!.isNotEmpty) {
              actType = 'email_actions';
              actPayload = {
                'emails': emailActionsPayload!.take(4).toList(),
              };
            }
            yield AgentStreamEvent.done(AgentResponse(
              reply: finalReply,
              toolCalls: executedTools,
              confirmation: pendingConfirmations.isNotEmpty
                  ? pendingConfirmations.first
                  : null,
              tasksModified: tasksModified,
              firstTokenMs: ttftMs ?? totalSw.elapsedMilliseconds,
              isIncomplete: stillIncomplete,
              incompleteReason: stillIncomplete
                  ? (stepFinishReason == 'MAX_TOKENS'
                      ? 'Cut off at length limit'
                      : 'Incomplete')
                  : null,
              finishReason: lastFinishReason ?? 'STOP',
              promptTokens: lastPromptTokens,
              candidatesTokens: lastCandidatesTokens,
              thoughtsTokens: lastThoughtsTokens,
              actionType: actType,
              actionLabel: actLabel,
              secondaryActionType: secType,
              secondaryActionLabel: secLabel,
              actionPayload: actPayload,
            ));
            return;
          }
          break;
        }

        contents.add({'role': 'model', 'parts': modelParts});

        yield AgentStreamEvent.status(_statusLabelForTools(fnCalls));
        trace?.mark('tool_start');

        // Run all requested tool calls concurrently!
        final toolResults = await Future.wait(fnCalls.map((fc) async {
          final fnName = (fc['name'] ?? '').toString();
          final fnArgs = fc['args'] is Map
              ? Map<String, dynamic>.from(fc['args'] as Map)
              : <String, dynamic>{};
          executedTools.add(fnName);
          trace?.tools.add(fnName);
          final result = await _executeTool(
            fnName,
            fnArgs,
            pendingConfirmations,
            () => tasksModified = true,
          );
          if ((fnName == 'read_unread_emails' ||
                  fnName == 'summarize_emails' ||
                  fnName == 'search_emails') &&
              _email.lastReadUsedCache) {
            trace?.cacheHit = true;
          }
          if (result['status'] == 'not_configured' &&
              (fnName.contains('email') || fnName == 'draft_email')) {
            emailSetupNeeded = true;
          }
          if (result['permission_required'] == true) {
            calendarPermissionNeeded = true;
            if (result['permanently_denied'] == true) {
              calendarPermanentlyDenied = true;
            }
          }
          if (fnName == 'lock_screen' && result['needs_permission'] == true) {
            deviceActionSetupNeeded = true;
          }
          if (fnName == 'create_calendar_event' && result['ok'] == true) {
            createdCalendarEvent = Map<String, dynamic>.from(result);
            anyWriteSucceeded = true;
          }
          if (fnName == 'add_todo') {
            if (result['ok'] == true) {
              anyWriteSucceeded = true;
              final tMap = result['todo'] is Map
                  ? Map<String, dynamic>.from(result['todo'] as Map)
                  : <String, dynamic>{};
              tMap['display_when'] = result['display_when'];
              createdTodoPayload = tMap;
            } else {
              lastWriteFailureReason =
                  (result['reason'] ?? 'Could not save to-do.').toString();
            }
          } else if (fnName == 'read_unread_emails' ||
              fnName == 'summarize_emails' ||
              fnName == 'search_emails') {
            if (result['ok'] == true && result['emails'] is List) {
              final rawList = (result['emails'] as List).whereType<Map>();
              final sanitized = <Map<String, dynamic>>[];
              for (final m in rawList) {
                final rawSender = (m['sender'] ?? m['from'] ?? '').toString();
                final addrMatch =
                    RegExp(r'<([^>]+@[^>]+)>').firstMatch(rawSender);
                final plainAddr = RegExp(
                  r'[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}',
                ).firstMatch(rawSender);
                final emailAddr =
                    (addrMatch?.group(1) ?? plainAddr?.group(0) ?? '').trim();
                final rawDate = (m['date'] ?? '').toString();
                // Store only compact metadata (never body or snippet) in actionPayload.
                sanitized.add({
                  'id': (m['id'] ?? '').toString(),
                  'sender_name': EmailService.formatSenderName(rawSender),
                  'sender_email': emailAddr,
                  'subject': (m['subject'] ?? '(No subject)').toString(),
                  'friendly_date': (m['friendly_date'] ??
                          TimeFormatter.formatFriendlyDateTime(rawDate))
                      .toString(),
                  'is_gmail': _secrets.hasGoogleAuth,
                });
                if (sanitized.length >= 4) break;
              }
              if (sanitized.isNotEmpty) {
                emailActionsPayload = sanitized;
              }
            }
          } else if (const {
            'create_task',
            'update_task',
            'complete_todo',
            'update_todo',
            'delete_todo',
            'create_reminder',
            'update_calendar_event',
            'delete_calendar_event',
            'remember_fact',
          }.contains(fnName)) {
            if (result['ok'] == true) {
              anyWriteSucceeded = true;
            } else {
              lastWriteFailureReason =
                  (result['reason'] ?? 'Action failed.').toString();
            }
          }
          final respPart = <String, dynamic>{
            'name': fnName,
            'response': {'result': result},
          };
          if (fc['id'] != null) {
            respPart['id'] = fc['id'];
          }
          return {'functionResponse': respPart};
        }));
        trace?.mark('tool_end');
        if (cancelToken?.isCancelled == true) {
          trace?.cancelled = true;
          return;
        }
        yield AgentStreamEvent.status('Iky is replying...');

        if (pendingConfirmations.isNotEmpty) {
          _lastWorkingModel = model;
          final name = _safeUserName();
          final msg = name.isNotEmpty
              ? "All set, $name — tap Confirm below when you'd like me to proceed."
              : "All set — tap Confirm below when you'd like me to proceed.";
          yield AgentStreamEvent.done(AgentResponse(
            reply: msg,
            toolCalls: executedTools,
            confirmation: pendingConfirmations.first,
            tasksModified: tasksModified,
            firstTokenMs: totalSw.elapsedMilliseconds,
          ));
          return;
        }

        contents.add({'role': 'user', 'parts': toolResults});
      }

      if (!modelFailed && replyBuffer.isNotEmpty) {
        _lastWorkingModel = model;
        lastErrorKind = null;
        var text = replyBuffer.toString().trim();
        if (_claimsWriteSuccess(text) && !anyWriteSucceeded) {
          if (lastWriteFailureReason != null) {
            text = "I couldn't save that right now: $lastWriteFailureReason";
          } else {
            final recovered = await _tryDeterministicTodoOrTaskFallback(
              userMessage,
              history: history,
            );
            if (recovered != null) {
              yield AgentStreamEvent.done(recovered);
              return;
            }
            text =
                'Nothing was saved yet — tell me the exact title and I will add it right away.';
          }
        }
        yield AgentStreamEvent.done(AgentResponse(
          reply: text,
          toolCalls: executedTools,
          tasksModified: tasksModified,
          firstTokenMs: ttftMs ?? totalSw.elapsedMilliseconds,
          actionType: createdTodoPayload != null
              ? 'open_tasks'
              : (createdCalendarEvent != null ? 'open_calendar' : null),
          actionLabel: createdTodoPayload != null
              ? 'View in Tasks'
              : (createdCalendarEvent != null ? 'Open in Calendar' : null),
          secondaryActionType: createdTodoPayload != null
              ? 'undo_todo'
              : (createdCalendarEvent != null ? 'undo_calendar_event' : null),
          secondaryActionLabel:
              (createdTodoPayload != null || createdCalendarEvent != null)
                  ? 'Undo'
                  : null,
          actionPayload: createdTodoPayload ?? createdCalendarEvent,
        ));
        return;
      }
      if (finalError?.kind == 'no_internet' ||
          finalError?.kind == 'http_401' ||
          finalError?.kind == 'http_403' ||
          finalError?.kind == 'http_429') {
        break;
      }
    }

    // Fallback offline plain-language parser for tasks/to-dos if network was slow/down
    final offlineTask = await _tryDeterministicTodoOrTaskFallback(
      userMessage,
      history: history,
    );
    if (offlineTask != null) {
      yield AgentStreamEvent.done(offlineTask);
      return;
    }

    if (finalError?.kind == 'http_429') {
      yield AgentStreamEvent.done(AgentResponse(
        reply:
            'Your Gemini free limit is used up for now. It resets daily. Tap for options.',
        isIncomplete: true,
        incompleteReason: 'Daily limit',
        actionType: 'open_gemini_usage',
        actionLabel: 'Check usage',
        secondaryActionType: 'open_ai_setup',
        secondaryActionLabel: 'Change key',
      ));
      return;
    }

    if (finalError?.kind == 'http_401' ||
        finalError?.kind == 'http_403' ||
        (finalError?.kind == 'http_400' &&
            (finalError?.detail ?? '').toLowerCase().contains('key'))) {
      final detailRaw = finalError?.detail ?? '';
      final parsed = parseGeminiErrorDetails(
        finalError?.code ?? 403,
        detailRaw,
      );
      await _secrets.recordGeminiKeyHealth(
        ok: false,
        result: parsed.shortReason,
      );
      yield AgentStreamEvent.done(AgentResponse(
        reply: parsed.userMessage,
        isIncomplete: true,
        incompleteReason: 'Key error',
        actionType: 'open_ai_setup',
        actionLabel: 'Fix AI Key',
      ));
      return;
    }

    yield AgentStreamEvent.done(AgentResponse(
      reply: _friendlyErrorMessage(finalError, userName: _safeUserName()),
      isIncomplete: finalError != null,
      incompleteReason: finalError?.kind == 'timeout' ? 'Timed out' : 'Failed',
    ));
  }

  /// Parses raw Gemini HTTP status + JSON body into specific plain-language
  /// guidance (detecting `API_KEY_INVALID`, `API_KEY_ANDROID_APP_BLOCKED`,
  /// `PERMISSION_DENIED`, quota limits, and Android-app restrictions).
  static ({
    String userMessage,
    String shortReason,
    bool isAndroidBlocked,
    bool isKeyError,
  }) parseGeminiErrorDetails(int statusCode, String body) {
    final low = body.toLowerCase();
    final isAndroidBlocked = low.contains('api_key_android_app_blocked') ||
        low.contains('android_app_blocked') ||
        low.contains('requests from this android client application');
    final isKeyInvalid = low.contains('api_key_invalid') ||
        low.contains('api key not valid') ||
        statusCode == 401;
    final isPermDenied = low.contains('permission_denied') || statusCode == 403;

    if (isAndroidBlocked) {
      return (
        userMessage:
            "Your Gemini key isn't accepted because it has Android app restrictions in Google Cloud. "
            "Open Google Cloud Console → APIs & Services → Credentials → your key → set Application restrictions to None (or add package `$androidPackageName`), then tap Test key.\n\n"
            'Details: `HTTP $statusCode (API_KEY_ANDROID_APP_BLOCKED)`',
        shortReason: 'HTTP $statusCode (Android app restricted)',
        isAndroidBlocked: true,
        isKeyError: true,
      );
    }
    if (isKeyInvalid) {
      return (
        userMessage:
            "Your Gemini key isn't accepted. Double-check you copied the full key from Google AI Studio and tap Fix AI Key.\n\n"
            'Details: `HTTP $statusCode (API_KEY_INVALID)`',
        shortReason: 'HTTP $statusCode (API_KEY_INVALID)',
        isAndroidBlocked: false,
        isKeyError: true,
      );
    }
    if (isPermDenied) {
      return (
        userMessage:
            "Your Gemini key isn't accepted (permission denied or Gemini isn't available in your region/project).\n\n"
            'Details: `HTTP $statusCode (PERMISSION_DENIED)`',
        shortReason: 'HTTP $statusCode (PERMISSION_DENIED)',
        isAndroidBlocked: false,
        isKeyError: true,
      );
    }
    if (statusCode == 429) {
      return (
        userMessage:
            'Your Gemini free limit is used up for now. It resets daily. Tap for options.\n\n'
            'Details: `HTTP 429 (RATE_LIMIT)`',
        shortReason: 'HTTP 429 (daily limit)',
        isAndroidBlocked: false,
        isKeyError: false,
      );
    }
    return (
      userMessage:
          "Your Gemini key isn't accepted right now. Tap Fix AI Key to verify or replace it.\n\n"
          'Details: `HTTP $statusCode`',
      shortReason: 'HTTP $statusCode (not accepted)',
      isAndroidBlocked: false,
      isKeyError: statusCode == 400 || statusCode == 401 || statusCode == 403,
    );
  }

  /// Tests the currently saved Gemini key without changing it.
  Future<ApiKeyVerifyResult> testSavedGeminiKey() async {
    final key = await _secrets.readSecret(SecretKeyType.geminiApiKey);
    if (key.trim().isEmpty) {
      return const ApiKeyVerifyResult(
        ok: false,
        kind: 'empty',
        message: 'No Gemini key saved yet.',
      );
    }
    return verifyAndSaveApiKey(key);
  }

  static String _friendlyErrorMessage(
    ({String kind, int? code, String? detail})? err, {
    String userName = '',
  }) {
    final who = userName.trim().isNotEmpty ? ', ${userName.trim()}' : '';
    if (err == null) {
      return "I couldn't reach the assistant right now$who. Your saved tasks and offline reminders still work normally.";
    }
    switch (err.kind) {
      case 'no_internet':
        return "You're offline right now$who — check Wi-Fi or mobile data. Your saved tasks and alarms still run locally.\n\nDetails: `OFFLINE`";
      case 'timeout':
        return "Google took too long to respond. Give it another try in a moment.\n\nDetails: `TIMEOUT`";
      case 'http_400':
        return "Your request or Gemini key wasn't accepted.\n\nDetails: `${err.detail ?? 'HTTP 400'}`";
      case 'http_401':
      case 'http_403':
        return "Your Gemini key isn't accepted right now.\n\nDetails: `${err.detail ?? 'HTTP ${err.code ?? 403}'}`";
      case 'http_404':
        return "Selected Gemini model isn't available right now. Open Connections and tap Test key.\n\nDetails: `HTTP 404`";
      case 'http_429':
        return "Your Gemini free limit is used up for now. It resets daily. Tap for options.\n\nDetails: `HTTP 429`";
      case 'http_500':
      case 'http_502':
      case 'http_503':
      case 'http_504':
        return "Google Gemini is temporarily busy. Try again shortly.\n\nDetails: `HTTP ${err.code ?? 503}`";
      default:
        return "Couldn't reach Gemini right now. Try again in a moment.\n\nDetails: `${err.detail ?? err.kind}`";
    }
  }

  /// Convenience Future wrapper for unit tests & non-streaming callers.
  Future<AgentResponse> processMessage({
    required String userMessage,
    List<ChatMessage> history = const [],
  }) async {
    AgentResponse? finalRes;
    final tokens = StringBuffer();
    await for (final ev in streamMessage(
      userMessage: userMessage,
      history: history,
    )) {
      if (ev.tokenDelta != null) tokens.write(ev.tokenDelta);
      if (ev.finalResponse != null) finalRes = ev.finalResponse;
    }
    return finalRes ?? AgentResponse(reply: tokens.toString().trim());
  }

  /// Builds clean alternating Gemini `contents` from saved chat history,
  /// excluding streaming/incomplete/error/placeholder turns and orphan prompts.
  @visibleForTesting
  static List<Map<String, dynamic>> buildCleanHistoryContents(
    List<ChatMessage> history, {
    int maxMessages = 10,
  }) {
    final trimmed = history.length > maxMessages
        ? history.sublist(history.length - maxMessages)
        : history;
    final raw = <({String role, String text})>[];
    for (final m in trimmed) {
      final text = m.text.trim();
      if (text.isEmpty || m.isStreaming || m.isIncomplete) continue;
      if (!m.isUser && _isBrokenAssistantHistoryMessage(text)) {
        // Drop the preceding unanswered/broken user message too so Gemini
        // never sees orphaned prompts paired with missing replies.
        if (raw.isNotEmpty && raw.last.role == 'user') {
          raw.removeLast();
        }
        continue;
      }
      final safeHistoryText = (!m.isUser &&
              (text.contains('**Scheduled**') ||
                  text.contains('**Reminders**') ||
                  text.contains('what you have lined up') ||
                  text.contains('Daily Morning Briefing') ||
                  text.contains('Drink Water & Desk Stretch')))
          ? '[Previous task snapshot omitted — always call list_tasks and list_reminders for live state.]'
          : m.text;
      final role = m.isUser ? 'user' : 'model';
      if (raw.isNotEmpty && raw.last.role == role) {
        final prev = raw.removeLast();
        raw.add((role: role, text: '${prev.text}\n$safeHistoryText'));
      } else {
        raw.add((role: role, text: safeHistoryText));
      }
    }
    return raw
        .map((e) => <String, dynamic>{
              'role': e.role,
              'parts': [
                {'text': e.text}
              ],
            })
        .toList();
  }

  static bool _isBrokenAssistantHistoryMessage(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return true;
    final low = trimmed.toLowerCase();
    return low == 'my message' ||
        low == 'stopped' ||
        low == 'stopped.' ||
        low.startsWith('something went wrong') ||
        low.startsWith("i couldn't reach the assistant") ||
        low.startsWith("you're offline right now") ||
        low.startsWith('that took too long to come through') ||
        low.startsWith("i couldn't handle that phrasing right now") ||
        low.startsWith("assistant access isn't authorized") ||
        low.startsWith('assistant service is refreshing') ||
        low.startsWith('too many requests right now') ||
        low.startsWith('the assistant service is temporarily busy') ||
        low.startsWith('connection hit a snag right now') ||
        low.contains('looks like a glitch');
  }

  /// Byte-buffered SSE parser that handles UTF-8 multi-byte characters and JSON
  /// lines split arbitrarily across TCP chunks, surfacing finishReason & usage.
  @visibleForTesting
  static Stream<
      ({
        String? textDelta,
        Map<String, dynamic>? rawPart,
        String? finishReason,
        Map<String, int>? usage,
        bool malformedSse,
        int sseChunkCount,
      })> parseSseByteStream(Stream<List<int>> byteStream) async* {
    final lineBytes = BytesBuilder(copy: false);
    final sseDataBuf = StringBuffer();
    var sseChunkCount = 0;

    List<
        ({
          String? textDelta,
          Map<String, dynamic>? rawPart,
          String? finishReason,
          Map<String, int>? usage,
          bool malformedSse,
          int sseChunkCount,
        })> parseJsonChunk(String rawJson) {
      final chunk = jsonDecode(rawJson) as Map<String, dynamic>;
      sseChunkCount++;
      final results = <({
        String? textDelta,
        Map<String, dynamic>? rawPart,
        String? finishReason,
        Map<String, int>? usage,
        bool malformedSse,
        int sseChunkCount,
      })>[];

      Map<String, int>? usage;
      final usageRaw = chunk['usageMetadata'];
      if (usageRaw is Map) {
        final p = (usageRaw['promptTokenCount'] as num?)?.toInt();
        final c = (usageRaw['candidatesTokenCount'] as num?)?.toInt();
        final t = (usageRaw['thoughtsTokenCount'] as num?)?.toInt();
        if (p != null || c != null || t != null) {
          usage = {
            if (p != null) 'promptTokenCount': p,
            if (c != null) 'candidatesTokenCount': c,
            if (t != null) 'thoughtsTokenCount': t,
          };
        }
      }

      final cands = chunk['candidates'] as List<dynamic>? ?? [];
      if (cands.isEmpty) {
        if (usage != null) {
          results.add((
            textDelta: null,
            rawPart: null,
            finishReason: null,
            usage: usage,
            malformedSse: false,
            sseChunkCount: sseChunkCount,
          ));
        }
        return results;
      }

      final firstCand = cands.first;
      final finishReason = firstCand is Map
          ? firstCand['finishReason']?.toString()
          : null;
      final content = firstCand is Map
          ? firstCand['content'] as Map<String, dynamic>?
          : null;
      final parts = content?['parts'] as List<dynamic>? ?? [];

      if (parts.isEmpty) {
        if (finishReason != null || usage != null) {
          results.add((
            textDelta: null,
            rawPart: null,
            finishReason: finishReason,
            usage: usage,
            malformedSse: false,
            sseChunkCount: sseChunkCount,
          ));
        }
        return results;
      }

      var attachedMeta = false;
      for (final part in parts) {
        if (part is! Map) continue;
        final partMap = Map<String, dynamic>.from(part);
        final attachFinish = !attachedMeta ? finishReason : null;
        final attachUsage = !attachedMeta ? usage : null;
        attachedMeta = true;
        if (partMap['text'] != null) {
          results.add((
            textDelta: partMap['text'].toString(),
            rawPart: partMap,
            finishReason: attachFinish,
            usage: attachUsage,
            malformedSse: false,
            sseChunkCount: sseChunkCount,
          ));
        } else if (partMap['functionCall'] is Map || partMap.isNotEmpty) {
          results.add((
            textDelta: null,
            rawPart: partMap,
            finishReason: attachFinish,
            usage: attachUsage,
            malformedSse: false,
            sseChunkCount: sseChunkCount,
          ));
        }
      }
      if (!attachedMeta && (finishReason != null || usage != null)) {
        results.add((
          textDelta: null,
          rawPart: null,
          finishReason: finishReason,
          usage: usage,
          malformedSse: false,
          sseChunkCount: sseChunkCount,
        ));
      }
      return results;
    }

    List<
        ({
          String? textDelta,
          Map<String, dynamic>? rawPart,
          String? finishReason,
          Map<String, int>? usage,
          bool malformedSse,
          int sseChunkCount,
        })> flushEventBuffer({required bool atEof}) {
      final candidate = sseDataBuf.toString().trim();
      sseDataBuf.clear();
      if (candidate.isEmpty || candidate == '[DONE]') return const [];
      try {
        return parseJsonChunk(candidate);
      } catch (e) {
        DiagnosticLogService.instance.log(
          'Chat',
          'SSE JSON ${atEof ? 'truncated at EOF' : 'decode error'}: ${e.runtimeType}',
        );
        return [
          (
            textDelta: null,
            rawPart: null,
            finishReason: null,
            usage: null,
            malformedSse: true,
            sseChunkCount: sseChunkCount,
          ),
        ];
      }
    }

    List<
        ({
          String? textDelta,
          Map<String, dynamic>? rawPart,
          String? finishReason,
          Map<String, int>? usage,
          bool malformedSse,
          int sseChunkCount,
        })> handleLine(String line) {
      if (line.isEmpty) {
        if (sseDataBuf.isNotEmpty) {
          return flushEventBuffer(atEof: false);
        }
        return const [];
      }
      if (!line.startsWith('data:')) return const [];
      final dataPart = line.substring(5).trimLeft();
      if (dataPart == '[DONE]') {
        sseDataBuf.clear();
        return const [];
      }
      if (sseDataBuf.isNotEmpty) {
        sseDataBuf.write('\n');
      }
      sseDataBuf.write(dataPart);
      final candidate = sseDataBuf.toString().trim();
      if (candidate.isEmpty) return const [];
      try {
        // Fast path: single-line SSE JSON parses cleanly without waiting for blank line.
        final parsed = parseJsonChunk(candidate);
        sseDataBuf.clear();
        return parsed;
      } on FormatException {
        // Incomplete multi-line SSE payload; wait for remaining data: lines / blank line.
        return const [];
      }
    }

    await for (final chunk in byteStream) {
      var start = 0;
      for (var i = 0; i < chunk.length; i++) {
        if (chunk[i] == 0x0A) {
          if (i > start) {
            lineBytes.add(chunk.sublist(start, i));
          }
          final raw = lineBytes.takeBytes();
          final end = raw.isNotEmpty && raw.last == 0x0D ? raw.length - 1 : raw.length;
          final line = utf8.decode(
            end == raw.length ? raw : raw.sublist(0, end),
            allowMalformed: true,
          );
          for (final item in handleLine(line)) {
            yield item;
          }
          start = i + 1;
        }
      }
      if (start < chunk.length) {
        lineBytes.add(start == 0 ? chunk : chunk.sublist(start));
      }
    }

    if (lineBytes.isNotEmpty) {
      final raw = lineBytes.takeBytes();
      final end = raw.isNotEmpty && raw.last == 0x0D ? raw.length - 1 : raw.length;
      final line = utf8.decode(
        end == raw.length ? raw : raw.sublist(0, end),
        allowMalformed: true,
      );
      for (final item in handleLine(line)) {
        yield item;
      }
    }
    if (sseDataBuf.isNotEmpty) {
      for (final item in flushEventBuffer(atEof: true)) {
        yield item;
      }
    }
  }

  Stream<
      ({
        String? textDelta,
        Map<String, dynamic>? rawPart,
        String? finishReason,
        Map<String, int>? usage,
        bool malformedSse,
        int? sseChunkCount,
        ({String kind, int? code, String? detail})? error,
      })>
      _streamGeminiSse({
    required String apiKey,
    required String model,
    required Map<String, dynamic> payload,
    CancellationToken? cancelToken,
    LatencyTrace? trace,
    bool retryOnTimeout = true,
  }) async* {
    final useProxy = _secrets.hasProxy;
    final uri = useProxy
        ? Uri.parse('${_secrets.proxyUrl}/gemini')
        : Uri.parse(
            'https://generativelanguage.googleapis.com/v1beta/models/$model:streamGenerateContent?alt=sse',
          );
    final reqHeaders = useProxy
        ? <String, String>{
            'Authorization': 'Bearer ${_secrets.proxyToken}',
            'Content-Type': 'application/json',
          }
        : <String, String>{
            'x-goog-api-key': apiKey,
            'X-Android-Package': androidPackageName,
            'X-Android-Cert': releaseCertSha1,
            'Content-Type': 'application/json',
          };
    final reqBody = useProxy
        ? jsonEncode({'model': model, 'stream': true, 'payload': payload})
        : jsonEncode(payload);
    final ownsDedicatedClient = _httpClient == null && cancelToken != null;
    final client = _httpClient ??
        (ownsDedicatedClient
            ? http.Client()
            : (_pooledHttpClient ??= http.Client()));
    if (_httpClient == null && cancelToken != null) {
      cancelToken.onCancel(() {
        try {
          client.close();
        } catch (_) {}
      });
    }
    try {
      for (int attempt = 0; attempt < 2; attempt++) {
        if (cancelToken?.isCancelled == true) return;
        try {
          final req = http.Request('POST', uri)
            ..headers.addAll(reqHeaders)
            ..body = reqBody;

          final streamed = await client.send(req).timeout(const Duration(seconds: 10));
          if (cancelToken?.isCancelled == true) return;
          if (streamed.statusCode == 200) {
            LatencyTracker.instance.recordGeminiStatus(
              statusCode: 200,
              model: model,
            );
            trace?.mark('first_gemini_byte');
            await for (final ev in parseSseByteStream(
              streamed.stream.timeout(const Duration(seconds: 15)),
            )) {
              if (cancelToken?.isCancelled == true) return;
              yield (
                textDelta: ev.textDelta,
                rawPart: ev.rawPart,
                finishReason: ev.finishReason,
                usage: ev.usage,
                malformedSse: ev.malformedSse,
                sseChunkCount: ev.sseChunkCount,
                error: null,
              );
            }
            return;
          }

          final code = streamed.statusCode;
          LatencyTracker.instance.recordGeminiStatus(
            statusCode: code,
            model: model,
          );
          String errSnippet = '';
          try {
            final errBody = await streamed.stream.bytesToString().timeout(const Duration(seconds: 3));
            errSnippet = errBody.replaceAll(RegExp(r'\s+'), ' ').trim();
            if (errSnippet.length > 160) errSnippet = errSnippet.substring(0, 160);
          } catch (_) {}

          DiagnosticLogService.instance.log(
            'Chat',
            'Gemini $model HTTP $code${errSnippet.isNotEmpty ? ': $errSnippet' : ''}',
          );

          // Do not retry slowly on 429 quota limits; only allow 1 quick retry on 503.
          if (code == 503 && attempt == 0) {
            await Future.delayed(const Duration(milliseconds: 250));
            continue;
          }
          yield (
            textDelta: null,
            rawPart: null,
            finishReason: null,
            usage: null,
            malformedSse: false,
            sseChunkCount: null,
            error: (
              kind: 'http_$code',
              code: code,
              detail: errSnippet.isNotEmpty ? 'HTTP $code: $errSnippet' : 'HTTP $code',
            ),
          );
          return;
        } on TimeoutException {
          LatencyTracker.instance.recordGeminiStatus(
            statusCode: null,
            isTimeout: true,
            model: model,
          );
          DiagnosticLogService.instance.log(
            'Chat',
            'Gemini $model timed out (attempt ${attempt + 1})',
          );
          if (attempt == 0 && retryOnTimeout) {
            await Future.delayed(const Duration(milliseconds: 350));
            continue;
          }
          yield (
            textDelta: null,
            rawPart: null,
            finishReason: null,
            usage: null,
            malformedSse: false,
            sseChunkCount: null,
            error: (kind: 'timeout', code: null, detail: 'Timed out'),
          );
          return;
        } on SocketException catch (e) {
          DiagnosticLogService.instance.log(
            'Chat',
            'No internet / socket error: ${e.message}',
          );
          yield (
            textDelta: null,
            rawPart: null,
            finishReason: null,
            usage: null,
            malformedSse: false,
            sseChunkCount: null,
            error: (kind: 'no_internet', code: null, detail: 'No internet'),
          );
          return;
        } on HandshakeException catch (e) {
          DiagnosticLogService.instance.log(
            'Chat',
            'TLS handshake error: ${e.message}',
          );
          yield (
            textDelta: null,
            rawPart: null,
            finishReason: null,
            usage: null,
            malformedSse: false,
            sseChunkCount: null,
            error: (kind: 'no_internet', code: null, detail: 'Network/TLS issue'),
          );
          return;
        } catch (e) {
          DiagnosticLogService.instance.log(
            'Chat',
            'Unexpected stream error on $model: ${e.runtimeType}',
          );
          yield (
            textDelta: null,
            rawPart: null,
            finishReason: null,
            usage: null,
            malformedSse: false,
            sseChunkCount: null,
            error: (kind: 'network', code: null, detail: '${e.runtimeType}'),
          );
          return;
        }
      }
    } finally {
      if (ownsDedicatedClient) {
        try {
          client.close();
        } catch (_) {}
      }
    }
  }

  /// Handles deterministic everyday requests in <15ms with zero network round-trip.
  Future<AgentResponse?> _tryInstantLocalIntent(
    String raw, {
    List<ChatMessage> history = const [],
  }) async {
    final low = raw.toLowerCase().trim();

    // 0. Pending proposal confirmation ("yes", "ok", "do it", "add it")
    if (_pendingProposal != null &&
        RegExp(
          r'^(?:yes|yeah|yep|ok|okay|sure|do it|go ahead|add it|please do|confirm)\.?$',
          caseSensitive: false,
        ).hasMatch(low)) {
      final prop = _pendingProposal!;
      _pendingProposal = null;
      final dummyConf = <ActionConfirmation>[];
      var mod = false;
      final res = await _executeTool(
        prop.type,
        prop.args,
        dummyConf,
        () => mod = true,
      );
      if (res['ok'] == true && prop.type == 'add_todo') {
        final tMap = res['todo'] is Map
            ? Map<String, dynamic>.from(res['todo'] as Map)
            : <String, dynamic>{};
        tMap['display_when'] = res['display_when'];
        final whenTxt = (res['display_when'] ?? '').toString();
        final titleTxt = (tMap['title'] ?? prop.args['title'] ?? 'task').toString();
        final label = whenTxt.isNotEmpty
            ? 'Added: **$titleTxt** — $whenTxt'
            : 'Added: **$titleTxt**';
        return AgentResponse(
          reply: '$label. View it under **Tasks > To-do**.',
          toolCalls: ['add_todo'],
          tasksModified: mod,
          actionType: 'open_tasks',
          actionLabel: 'View in Tasks',
          secondaryActionType: 'undo_todo',
          secondaryActionLabel: 'Undo',
          actionPayload: tMap,
        );
      } else if (res['ok'] == true) {
        return AgentResponse(
          reply: (res['reason'] ?? 'Done.').toString(),
          toolCalls: [prop.type],
          tasksModified: mod,
        );
      } else {
        return AgentResponse(
          reply:
              "I couldn't complete that: ${(res['reason'] ?? 'Unknown error').toString()}",
          toolCalls: [prop.type],
        );
      }
    }

    // 0b. Direct live status verification ("did you add it?", "where can I see it?",
    // or context-aware follow-ups like "I guess it is not there right?")
    if (_isStatusVerificationQuestion(raw, history: history)) {
      return _buildLiveTasksOverviewReply();
    }

    if (RegExp(
      r'^(?:what do you remember(?: about me)?|what do you know about me|show(?: my)? memories|my memories|list(?: my)? memories)\??$',
      caseSensitive: false,
    ).hasMatch(low)) {
      final items = await _db.listMemoryItems();
      if (items.isEmpty) {
        return AgentResponse(
          reply:
              "Nothing saved yet — I'll remember preferences and routines as we chat, or tell me 'remember that ...'.",
          toolCalls: ['get_user_preferences'],
        );
      }
      final grouped = <String, List<MemoryItem>>{};
      for (final m in items) {
        grouped.putIfAbsent(m.category, () => []).add(m);
      }
      final lines = <String>["Here's what I remember:"];
      for (final cat in MemoryCategory.all) {
        final list = grouped[cat];
        if (list == null || list.isEmpty) continue;
        lines.add('\n**${MemoryCategory.label(cat)}**');
        for (final m in list) {
          lines.add('- ${m.pinned ? '📌 ' : ''}${m.text}');
        }
      }
      return AgentResponse(
        reply: lines.join('\n'),
        toolCalls: ['get_user_preferences'],
      );
    }

    final forgetMatch = RegExp(r'^forget\s+(.+)$', caseSensitive: false)
        .firstMatch(raw.trim());
    if (forgetMatch != null) {
      final q = forgetMatch.group(1)!.trim().replaceAll(RegExp(r'[?!.]+$'), '');
      final qLow = q.toLowerCase();
      final items = await _db.listMemoryItems();
      final matches = items
          .where((m) =>
              m.text.toLowerCase().contains(qLow) ||
              qLow
                  .split(RegExp(r'\s+'))
                  .where((w) => w.length >= 3)
                  .any((w) => m.text.toLowerCase().contains(w)))
          .toList();
      if (matches.isEmpty) {
        return AgentResponse(
          reply: 'I did not find anything saved about "$q" in memory.',
          toolCalls: ['forget_memory'],
        );
      }
      final preview = matches.map((m) => '• ${m.text}').take(4).join('\n');
      final conf = await _db.createPendingAction(
        actionType: 'forget_memory',
        title: matches.length == 1
            ? "Forget '${matches.first.text}'?"
            : 'Forget ${matches.length} matching memories?',
        summary: preview,
        payload: {
          'memory_ids': matches.map((m) => m.id).toList(),
          'query': q,
        },
      );
      return AgentResponse(
        reply: 'Tap Confirm below if you want me to forget that.',
        confirmation: conf,
        toolCalls: ['forget_memory'],
      );
    }

    if (low == 'run briefing' ||
        low == 'morning briefing' ||
        low == 'play briefing' ||
        low == 'daily briefing') {
      if (_briefing != null) {
        final b = await _briefing!.buildTodayBriefing(
          userName: _safeUserName(),
          spokenName: _safeSpokenName(),
        );
        return AgentResponse(reply: b.speechText);
      }
    }

    if (!_email.isConfigured &&
        RegExp(
          r'\b(email|emails|inbox|unread|gmail|mail)\b',
          caseSensitive: false,
        ).hasMatch(low)) {
      return AgentResponse(
        reply:
            "Email isn't connected yet. Connect it anytime to summarize unread mail, search your inbox, or draft and send replies.",
        actionType: 'open_email_setup',
        actionLabel: 'Connect Email',
      );
    }

    if (RegExp(
      r'^(?:lock(?: the)? (?:screen|phone)|lock my phone|sleep screen)$',
      caseSensitive: false,
    ).hasMatch(low)) {
      if (onLockScreenIntent != null) {
        final lockRes = await onLockScreenIntent!();
        if (lockRes != null) return lockRes;
      }
      if (_deviceActions != null) {
        return executeLockScreenIntent();
      }
      return AgentResponse(
        reply:
            'Screen lock permission is off. Turn it on in Settings -> Device actions.',
        toolCalls: ['lock_screen'],
        actionType: 'open_device_actions',
        actionLabel: 'Enable Screen Lock',
      );
    }

    if (RegExp(
      r"^(?:what(?:'s| is) the time|what time is it|current time|time right now|what(?:'s| is) today'?s date|today'?s date|what day is it(?: today)?)\??$",
      caseSensitive: false,
    ).hasMatch(low)) {
      final now = DateTime.now();
      final timeStr = TimeFormatter.formatDateTimeTime(now);
      final dateStr = DateFormat('EEEE, MMMM d, y').format(now);
      return AgentResponse(
        reply: "It's **$timeStr** — $dateStr.",
      );
    }

    if (RegExp(
      r'^(?:list(?: my)? tasks|what are my tasks|what are my tasks or plans(?: today)?|my tasks|show(?: my)? tasks|my routines|what reminders do i have|list(?: my)? to-?dos|what are my to-?dos|show(?: my)? to-?dos)\??$',
      caseSensitive: false,
    ).hasMatch(low)) {
      return _buildLiveTasksOverviewReply();
    }

    if (RegExp(
      r"^(?:tomorrow'?s schedule|tomorrow'?s plan|what'?s on my calendar tomorrow|my agenda tomorrow)\??$",
      caseSensitive: false,
    ).hasMatch(low)) {
      final now = DateTime.now();
      final tom = now.add(const Duration(days: 1));
      final start = DateTime(tom.year, tom.month, tom.day, 0, 0, 0);
      final end = DateTime(tom.year, tom.month, tom.day, 23, 59, 59);
      final tomYmd = DateFormat('yyyy-MM-dd').format(tom);
      final events = _calendar.isConfigured
          ? await _calendar.listEventsWindow(start: start, end: end)
          : <Map<String, dynamic>>[];
      final todos = (await _db.listTodos(done: false))
          .where((t) => t.dueDate == tomYmd)
          .toList();

      final name = _safeUserName();
      final lines = <String>[
        name.isNotEmpty
            ? "Here's tomorrow's plan, $name:"
            : "Here's tomorrow's plan:",
      ];
      if (!_calendar.isConfigured) {
        lines.add('\n_Calendar access is off — turn it on in Settings anytime._');
      } else if (events.isEmpty) {
        lines.add('\n**Calendar**: Nothing scheduled tomorrow.');
      } else {
        lines.add('\n**Calendar**');
        for (final e in events) {
          final st = TimeFormatter.formatEmbeddedTimes((e['start_time'] ?? '').toString());
          lines.add("- **${e['title']}** ($st)");
        }
      }
      if (todos.isNotEmpty) {
        lines.add('\n**To-dos due tomorrow**');
        for (final td in todos) {
          final tPart = td.dueTime != null
              ? ' at ${TimeFormatter.formatHhMm(td.dueTime!)}'
              : '';
          lines.add('- **${td.title}**$tPart');
        }
      }
      return AgentResponse(reply: lines.join('\n'), toolCalls: ['list_calendar_events']);
    }

    if (RegExp(
      r"^(?:today'?s schedule|today'?s plan|what'?s on my calendar(?: today)?|my agenda(?: today)?)\??$",
      caseSensitive: false,
    ).hasMatch(low)) {
      final events = _calendar.isConfigured
          ? await _calendar.getTodayAgenda()
          : <Map<String, dynamic>>[];
      final tasks = (await _db.listTasks(status: 'active'))
          .where((t) => t.triggerType == 'time')
          .toList();

      final name = _safeUserName();
      final lines = <String>[
        name.isNotEmpty ? "Here's today's plan, $name:" : "Here's today's plan:",
      ];
      if (!_calendar.isConfigured) {
        lines.add('\n_Calendar access is off — turn it on in Settings anytime._');
      } else if (events.isEmpty) {
        lines.add('\n**Calendar**: Nothing scheduled today.');
      } else {
        lines.add('\n**Calendar**');
        for (final e in events) {
          final st = TimeFormatter.formatEmbeddedTimes((e['start_time'] ?? '').toString());
          lines.add("- **${e['title']}** ($st)");
        }
      }
      if (tasks.isNotEmpty) {
        lines.add('\n**Reminders & Routines**');
        for (final t in tasks) {
          final formatted = TimeFormatter.formatHhMm(t.timeOfDay ?? '08:30');
          lines.add('- **${t.title}** at $formatted');
        }
      }
      return AgentResponse(reply: lines.join('\n'), toolCalls: ['get_today_agenda']);
    }

    return null;
  }

  Future<AgentResponse?> _tryDeterministicTodoOrTaskFallback(
    String raw, {
    List<ChatMessage> history = const [],
  }) async {
    final trimmed = raw.trim();
    final low = trimmed.toLowerCase();

    // Check if recurring routine ("every weekday / every day / daily ... at <time>")
    if (low.contains('every weekday') || low.contains('every day')) {
      final routine = await _tryOfflineTaskParse(raw);
      if (routine != null) return routine;
    }

    // Parse natural-language to-do / one-off reminder requests like:
    // "I have an exam tomorrow, add it", "add buy milk", "remind me tomorrow 5 pm about dentist"
    final parsed = parseTodoIntent(trimmed);
    if (parsed == null) return null;

    final dummyConf = <ActionConfirmation>[];
    var mod = false;
    final res = await _executeTool(
      'add_todo',
      {
        'title': parsed.title,
        if (parsed.dueDate != null) 'due_date': parsed.dueDate,
        if (parsed.dueTime != null) 'due_time': parsed.dueTime,
        'reminder_enabled': parsed.reminderEnabled,
        'add_to_calendar': parsed.addToCalendar,
      },
      dummyConf,
      () => mod = true,
    );

    if (res['ok'] != true) {
      return AgentResponse(
        reply:
            "I couldn't save that right now: ${(res['reason'] ?? 'Storage error').toString()}",
        toolCalls: ['add_todo'],
      );
    }

    final tMap = res['todo'] is Map
        ? Map<String, dynamic>.from(res['todo'] as Map)
        : <String, dynamic>{};
    tMap['display_when'] = res['display_when'];
    final whenTxt = (res['display_when'] ?? '').toString();
    final cardLine = whenTxt.isNotEmpty
        ? 'Added: **${parsed.title}** — $whenTxt'
        : 'Added: **${parsed.title}**';
    return AgentResponse(
      reply: '$cardLine. You can see it under **Tasks > To-do**.',
      toolCalls: ['add_todo'],
      tasksModified: mod,
      actionType: 'open_tasks',
      actionLabel: 'View in Tasks',
      secondaryActionType: 'undo_todo',
      secondaryActionLabel: 'Undo',
      actionPayload: tMap,
    );
  }

  static String _formatTodoWhen(TodoItem todo) {
    final d = todo.dueDateParsed;
    if (d == null) return 'No date';
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = today.add(const Duration(days: 1));
    String dateWord;
    if (d == today) {
      dateWord = 'Today';
    } else if (d == tomorrow) {
      dateWord = 'Tomorrow';
    } else {
      dateWord = DateFormat('EEE, MMM d').format(d);
    }
    if (todo.dueTime != null && todo.dueTime!.trim().isNotEmpty) {
      return '$dateWord, ${TimeFormatter.formatHhMm(todo.dueTime)}';
    }
    return '$dateWord (all day)';
  }

  @visibleForTesting
  Future<AgentResponse?> tryInstantLocalIntentForTest(
    String raw, {
    List<ChatMessage> history = const [],
  }) =>
      _tryInstantLocalIntent(raw, history: history);

  static bool _isTaskOrCalendarQuery(String raw) {
    final low = raw.toLowerCase();
    return RegExp(
      r'\b(task|tasks|to-?do|to-?dos|reminder|reminders|routine|routines|calendar|schedule|agenda|plan|add|saved|added)\b',
      caseSensitive: false,
    ).hasMatch(low);
  }

  static bool _isStatusVerificationQuestion(
    String raw, {
    List<ChatMessage> history = const [],
  }) {
    final low = raw.toLowerCase().trim();
    if (RegExp(
      r"^(?:did (?:you|u) add(?: it| that| the task)?|did it save|is it added|was it added|where can i see(?: (?:it|that|(?:that )?(?:you|u)(?:'ve| have)? added(?: it| that)?|what (?:you|u) added|my tasks|my to-?dos|my reminders))?|where do i see(?: (?:it|that))?|where is it)\??$",
      caseSensitive: false,
    ).hasMatch(low)) {
      return true;
    }
    final hasTaskFollowUpPhrase = RegExp(
      r"\b(?:not there|still there|is it there|was it there|missing|gone|disappeared|did it disappear|no active tasks?)\b",
      caseSensitive: false,
    ).hasMatch(low);
    if (hasTaskFollowUpPhrase && history.isNotEmpty) {
      final recentSlice = history.length > 4
          ? history.sublist(history.length - 4)
          : history;
      final recentText =
          recentSlice.map((m) => m.text.toLowerCase()).join(' ');
      if (recentText.contains('task') ||
          recentText.contains('to-do') ||
          recentText.contains('reminder') ||
          recentText.contains('routine') ||
          recentText.contains('saved right now')) {
        return true;
      }
    }
    return false;
  }

  static bool _looksLikeStallingCheck(String reply) {
    final low = reply.toLowerCase();
    return low.contains("let's check") ||
        low.contains('let me check') ||
        low.contains('checking the live list') ||
        low.contains('checking your list');
  }

  static bool _claimsWriteSuccess(String reply) {
    return RegExp(
      r'''\b(i(?:'ve| have)?\s+(?:added|created|saved|scheduled|updated|completed|marked|deleted|removed|sent|put)|added\s+['"a-z]|task\s+(?:has\s+been\s+)?(?:added|saved|created)|sorted\.)\b''',
      caseSensitive: false,
    ).hasMatch(reply);
  }

  static bool _asksClarificationForAdd(String reply) {
    final low = reply.toLowerCase();
    return low.contains('?') &&
        (low.contains('add') ||
            low.contains('title') ||
            low.contains('confirm') ||
            low.contains('want me to'));
  }

  ({String type, Map<String, dynamic> args, String summary})?
      _extractPendingProposalFromText(String raw) {
    final p = parseTodoIntent(raw);
    if (p == null) return null;
    return (
      type: 'add_todo',
      args: {
        'title': p.title,
        if (p.dueDate != null) 'due_date': p.dueDate,
        if (p.dueTime != null) 'due_time': p.dueTime,
        'reminder_enabled': p.reminderEnabled,
        'add_to_calendar': p.addToCalendar,
      },
      summary: p.title,
    );
  }

  static ({
    String title,
    String? dueDate,
    String? dueTime,
    bool reminderEnabled,
    bool addToCalendar,
  })? parseTodoIntent(String raw) {
    var clean = raw.trim();
    if (clean.isEmpty) return null;
    final low = clean.toLowerCase();

    final hasCue = low.contains('add ') ||
        low.endsWith(', add it') ||
        low.endsWith('add it') ||
        low.startsWith('i have ') ||
        low.contains('remind me') ||
        low.contains('to-do') ||
        low.contains('todo') ||
        low.contains('to my tasks') ||
        low.contains('put ');
    if (!hasCue) return null;

    // Exclude bare "add a new task" with no item title
    if (RegExp(
      r'^(?:add|create)\s+(?:a\s+)?(?:new\s+)?(?:task|to-?do|reminder)\.?$',
      caseSensitive: false,
    ).hasMatch(low)) {
      return null;
    }

    final wantCalendar = low.contains('calendar');
    String? dueDate;
    final now = DateTime.now();
    if (low.contains('tomorrow')) {
      dueDate = DateFormat('yyyy-MM-dd').format(now.add(const Duration(days: 1)));
    } else if (low.contains('today')) {
      dueDate = DateFormat('yyyy-MM-dd').format(now);
    }

    String? dueTime;
    final tMatch = RegExp(
      r'(?:\bat\s+|\b)(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b|\bat\s+(\d{1,2}):(\d{2})\b',
      caseSensitive: false,
    ).firstMatch(clean);
    if (tMatch != null) {
      int hh;
      int mm;
      if (tMatch.group(1) != null) {
        hh = int.parse(tMatch.group(1)!);
        mm = int.tryParse(tMatch.group(2) ?? '0') ?? 0;
        final ap = (tMatch.group(3) ?? '').toLowerCase();
        if (ap == 'pm' && hh < 12) hh += 12;
        if (ap == 'am' && hh == 12) hh = 0;
      } else {
        hh = int.parse(tMatch.group(4)!);
        mm = int.parse(tMatch.group(5)!);
      }
      if (hh >= 0 && hh <= 23 && mm >= 0 && mm <= 59) {
        dueTime =
            '${hh.toString().padLeft(2, '0')}:${mm.toString().padLeft(2, '0')}';
      }
    }

    // Derive concise title
    var title = clean
        .replaceAll(RegExp(r',?\s*(?:please\s+)?add\s+it\.?$', caseSensitive: false), '')
        .replaceAll(RegExp(r'^(?:please\s+)?(?:add|put|create)\s+(?:a\s+to-?do\s+)?(?:to\s+my\s+(?:tasks?|to-?dos?)\s*:?\s*)?', caseSensitive: false), '')
        .replaceAll(RegExp(r'^remind\s+me\s+(?:tomorrow|today)?\s*(?:at\s+)?(?:\d{1,2}(?::\d{2})?\s*(?:am|pm)?\s+)?(?:about|to)\s+', caseSensitive: false), '')
        .replaceAll(RegExp(r'^i\s+have\s+(?:an?|my)?\s*', caseSensitive: false), '')
        .replaceAll(RegExp(r'\bto\s+my\s+(?:calendar|tasks?|to-?dos?)\b', caseSensitive: false), '')
        .replaceAll(RegExp(r'\btomorrow\b|\btoday\b', caseSensitive: false), '')
        .replaceAll(RegExp(r'(?:\bat\s+)?\d{1,2}(?::\d{2})?\s*(?:am|pm)\b', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(RegExp(r'^[\s,:-]+|[\s,.:-]+$'), '')
        .trim();

    if (title.isEmpty || title.length < 2) return null;
    if (low.contains('i have an exam') && !title.toLowerCase().contains('have')) {
      title = 'Have an $title';
    }
    title = title[0].toUpperCase() + title.substring(1);

    return (
      title: title,
      dueDate: dueDate,
      dueTime: dueTime,
      reminderEnabled: low.contains('remind') || dueTime != null,
      addToCalendar: wantCalendar,
    );
  }

  Future<({
    List<TodoItem> todos,
    List<ScheduledTask> tasks,
    List<Map<String, dynamic>> reminders,
    List<Map<String, dynamic>> calendarEvents,
  })> _loadLiveItemsSnapshot({String? taskStatus, DateTime? now}) async {
    final refNow = (now ?? DateTime.now()).toLocal();
    final todos = (await _db.listTodos()).where((t) => !t.done).toList();
    final tasks = (await _db.listTasks(status: taskStatus))
        .where((t) => taskStatus == 'completed' || !t.isCompleted)
        .toList();
    final rems = (await _db.listReminders(includeCompleted: false))
        .map((r) => <String, dynamic>{
              ...r,
              'overdue': TimeFormatter.isReminderOverdue(r, now: refNow),
              'display_due': TimeFormatter.formatReminderDue(r, now: refNow),
            })
        .toList();
    final calEvents = await _db.listTrackedCalendarEvents();
    return (
      todos: todos,
      tasks: tasks,
      reminders: rems,
      calendarEvents: calEvents,
    );
  }

  Future<AgentResponse> _buildLiveTasksOverviewReply() async {
    final snap = await _loadLiveItemsSnapshot();
    final todos = snap.todos;
    final tasks = snap.tasks;
    final rems = snap.reminders;
    final calEvents = snap.calendarEvents;
    final name = _safeUserName();
    final who = name.isNotEmpty ? ', $name' : '';

    if (todos.isEmpty && tasks.isEmpty && rems.isEmpty && calEvents.isEmpty) {
      return AgentResponse(
        reply:
            "Nothing is saved right now$who — your To-do list, Routines, Reminders, and Calendar are completely clear. Tell me what to add and I'll save it straight to **Tasks > To-do**.",
        toolCalls: ['list_todos', 'list_tasks', 'list_reminders'],
      );
    }

    final lines = <String>[
      "Here's what is saved right now$who:",
    ];
    if (todos.isNotEmpty) {
      lines.add('\n**To-dos** _(view in **Tasks > To-do**)_');
      for (final t in todos) {
        lines.add('- **${t.title}** — ${_formatTodoWhen(t)}');
      }
    }
    if (tasks.isNotEmpty) {
      lines.add('\n**Routines** _(view in **Tasks > Routines**)_');
      for (final t in tasks) {
        final state = t.isActive ? '' : ' _(Paused)_';
        final formatted = t.timeOfDay != null
            ? TimeFormatter.formatHhMm(t.timeOfDay)
            : (t.scheduleType == 'email_arrival' ? 'On new email' : 'Active');
        lines.add('- **${t.title}** — $formatted$state');
      }
    }
    if (calEvents.isNotEmpty) {
      lines.add('\n**Calendar events** _(view in **Tasks > Routines > Calendar**)_');
      for (final e in calEvents) {
        lines.add("- **${e['title']}**");
      }
    }
    if (rems.isNotEmpty) {
      lines.add('\n**Reminders** _(view in **Tasks > Reminders**)_');
      for (final r in rems) {
        final isOver = r['overdue'] == true;
        final dueLabel = (r['display_due'] ??
                TimeFormatter.formatReminderDue(r))
            .toString();
        lines.add(
          isOver
              ? "- **${r['title']}** — **$dueLabel**"
              : "- ${r['title']} ($dueLabel)",
        );
      }
    }
    final overdueRems = rems
        .where((r) => r['overdue'] == true)
        .map((r) => <String, dynamic>{
              'id': (r['id'] ?? '').toString(),
              'title': (r['title'] ?? 'Reminder').toString(),
              'due_date': (r['due_date'] ?? '').toString(),
              'display_due': (r['display_due'] ?? '').toString(),
              'linked_item_id': r['linked_item_id'],
              'linked_item_type': r['linked_item_type'],
            })
        .toList();
    return AgentResponse(
      reply: lines.join('\n'),
      toolCalls: ['list_todos', 'list_tasks', 'list_reminders'],
      actionType: overdueRems.isNotEmpty ? 'overdue_reminders' : null,
      actionPayload:
          overdueRems.isNotEmpty ? {'reminders': overdueRems} : null,
    );
  }

  Future<bool> undoCreatedTodo(String todoId) async {
    final existing = await _db.getTodo(todoId);
    final linkedReminders = existing == null
        ? const <Map<String, dynamic>>[]
        : await _db.listLinkedReminders(
            todoId,
            linkedItemType: 'todo',
            includeCompleted: true,
          );
    final deleted = await _db.deleteTodo(
      todoId,
      caller: 'GeminiAgentService.undoTodo',
    );
    await _notifications?.cancelTodoReminder(
      todoId,
      todoTitle: existing?.title,
      voiceService: _voice,
      spokenName: _safeSpokenName(),
    );
    for (final rem in linkedReminders) {
      await _notifications?.cancelChatReminder(
        (rem['id'] ?? '').toString(),
        title: (rem['title'] ?? '').toString(),
        voiceService: _voice,
        spokenName: _safeSpokenName(),
      );
    }
    return deleted;
  }

  Future<AgentResponse?> _tryOfflineTaskParse(String raw) async {
    final low = raw.toLowerCase().trim();
    final hasTaskCue = low.contains('remind me') ||
        low.contains('every weekday') ||
        low.contains('every day') ||
        low.contains('create task');
    if (!hasTaskCue || (!low.contains(' to ') && !low.contains(' at '))) {
      return null;
    }

    int hour = 8;
    int minute = 30;
    final tMatch = RegExp(r'\bat\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm)?\b')
        .firstMatch(low);
    if (tMatch != null) {
      hour = int.parse(tMatch.group(1)!);
      minute = int.tryParse(tMatch.group(2) ?? '0') ?? 0;
      final ampm = tMatch.group(3);
      if (ampm == 'pm' && hour < 12) hour += 12;
      if (ampm == 'am' && hour == 12) hour = 0;
    }
    final hh = hour.toString().padLeft(2, '0');
    final mm = minute.toString().padLeft(2, '0');
    final timeStr = '$hh:$mm';
    final isWeekdays = low.contains('weekday');
    final toMatch =
        RegExp(r'\bto\s+(.+)$', caseSensitive: false).firstMatch(raw.trim());
    var action = toMatch != null ? toMatch.group(1)!.trim() : raw.trim();
    action = action.replaceAll(RegExp(r'\.+$'), '');
    final title = action.isNotEmpty
        ? action[0].toUpperCase() +
            (action.length > 1
                ? action.substring(1, action.length.clamp(0, 60))
                : '')
        : 'Reminder';

    final created = await _db.createTask(
      title: title,
      description: raw.trim(),
      triggerType: 'time',
      scheduleType: isWeekdays ? 'cron' : 'daily',
      timeOfDay: timeStr,
      dayOfWeek: isWeekdays ? 'mon-fri' : null,
      cronExpression: isWeekdays ? '$minute $hour * * 1-5' : '$minute $hour * * *',
      caller: 'GeminiAgentService.offlineParse',
    );
    final all = await _db.listTasks();
    await _notifications?.syncScheduledTasks(
      all,
      voiceService: _voice,
      spokenName: _safeSpokenName(),
    );
    final freq = isWeekdays ? 'every weekday' : 'daily';
    final displayTime = TimeFormatter.formatHhMm(timeStr);
    return AgentResponse(
      reply:
          "Sorted. I've scheduled **${created.title}** $freq at **$displayTime**.",
      toolCalls: ['create_task'],
      tasksModified: true,
    );
  }

  Future<Map<String, dynamic>> undoCreatedCalendarEvent({
    required String calendarId,
    required String eventId,
  }) async {
    final res = await _calendar.deleteEvent(
      calendarId: calendarId,
      eventId: eventId,
    );
    if (res['ok'] == true) {
      await _db.deleteTrackedCalendarEvent(eventId);
    }
    return res;
  }

  Future<bool> openSystemCalendar({DateTime? at}) =>
      _calendar.openSystemCalendar(at: at);

  static DateTime? _parseDateYmd(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return null;
    final low = clean.toLowerCase();
    final now = DateTime.now();
    if (low == 'today') return DateTime(now.year, now.month, now.day);
    if (low == 'tomorrow') {
      final d = now.add(const Duration(days: 1));
      return DateTime(d.year, d.month, d.day);
    }
    final iso = DateTime.tryParse(clean);
    if (iso != null) return DateTime(iso.year, iso.month, iso.day);
    return null;
  }

  static ({int hour, int minute})? _parseTimeHm(String raw) {
    final clean = raw.trim().toLowerCase();
    if (clean.isEmpty) return null;
    final m = RegExp(r'^(\d{1,2})(?::(\d{2}))?\s*(am|pm)?$').firstMatch(clean);
    if (m != null) {
      var hh = int.tryParse(m.group(1) ?? '');
      final mm = int.tryParse(m.group(2) ?? '0') ?? 0;
      if (hh == null || mm < 0 || mm > 59) return null;
      final ap = m.group(3);
      if (ap == 'pm' && hh < 12) hh += 12;
      if (ap == 'am' && hh == 12) hh = 0;
      if (hh < 0 || hh > 23) return null;
      return (hour: hh, minute: mm);
    }
    final dt = DateTime.tryParse(raw.trim());
    if (dt != null) return (hour: dt.hour, minute: dt.minute);
    return null;
  }
}
