import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../models/chat_message.dart';
import '../models/memory_item.dart';
import 'diagnostic_log_service.dart';
import 'gemini_agent_service.dart';
import 'local_db_service.dart';
import 'secret_store_service.dart';

class MemoryService {
  final LocalDbService _db;
  final SecretStoreService _secrets;
  final http.Client? _httpClient;

  bool Function()? isLearnEnabled;

  MemoryService({
    required LocalDbService db,
    required SecretStoreService secrets,
    http.Client? httpClient,
    this.isLearnEnabled,
  })  : _db = db,
        _secrets = secrets,
        _httpClient = httpClient;

  bool get learnFromChatsEnabled => isLearnEnabled?.call() ?? true;

  /// Runs a lightweight, non-blocking Gemini call to extract durable preferences,
  /// routines, people, goals, and facts + an updated rolling conversation summary.
  /// Never throws or blocks the UI if offline, unkeyed, or rate-limited.
  Future<void> extractAndSummarize({
    required String conversationId,
    required List<ChatMessage> messages,
    String? existingSummary,
    String? modelOverride,
  }) async {
    if (!learnFromChatsEnabled) return;
    final cleanMsgs = messages
        .where((m) => m.id != 'welcome_1' && m.text.trim().isNotEmpty)
        .toList();
    if (cleanMsgs.isEmpty && (existingSummary ?? '').trim().isEmpty) return;

    final apiKey = await _secrets.readSecret(SecretKeyType.geminiApiKey);
    if (!_secrets.hasProxy && apiKey.isEmpty) return;

    final existingMems = await _db.listMemoryItems();
    final existingBlock = existingMems.isEmpty
        ? '(none)'
        : existingMems
            .take(25)
            .map((m) => '- id=${m.id} [${m.category}]: ${m.text}')
            .join('\n');

    final recentMsgs = cleanMsgs.length > 14
        ? cleanMsgs.sublist(cleanMsgs.length - 14)
        : cleanMsgs;
    final transcript = recentMsgs
        .map((m) => '${m.isUser ? "User" : "Iky"}: ${m.text.trim()}')
        .join('\n');

    final prompt = '''
Extract ONLY high-signal, durable personal facts from this conversation AND update the rolling summary.
Categories: preference, routine, person, goal, fact.
Quality rules:
- Save concise, standalone facts the user directly stated about themselves: name/pronunciation, recurring schedules or focus hours, communication style preferences, important people and their roles, ongoing study/work goals, or standing constraints.
- Write each fact in clean third-person phrasing (e.g. "Prefers concise bullet replies", "Has morning workouts at 6:30 AM on weekdays", "Working toward finishing thesis by March").
- Deduplicate aggressively: if a fact refines, corrects, or paraphrases an existing memory below, set update_id to that exact existing ID instead of creating a duplicate.
- Do NOT infer habits from tool calls or UI clicks (NEVER save "Prefers to keep reminders enabled", "Deletes tasks at night", or similar).
- Do NOT save one-off errands, temporary questions, greetings, timestamps, or generic trivia.
- NEVER save health diagnoses/medications, finances/bank/salary, passwords/keys, government IDs, street addresses, or private details about other people. Set sensitive=true if anything like that appears.

Existing memories:
$existingBlock

Previous summary:
${(existingSummary ?? '').trim().isEmpty ? '(none)' : existingSummary!.trim()}

Recent messages:
$transcript

Return STRICT JSON only:
{"rolling_summary":"1-3 short sentences","memories":[{"update_id":null,"text":"concise standalone fact","category":"preference|routine|person|goal|fact","sensitive":false}]}
''';

    final model = (modelOverride != null && modelOverride.trim().isNotEmpty)
        ? modelOverride.trim()
        : _secrets.geminiModel;
    final useProxy = _secrets.hasProxy;
    final uri = useProxy
        ? Uri.parse('${_secrets.proxyUrl}/gemini')
        : Uri.parse(
            'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent',
          );
    final headers = useProxy
        ? <String, String>{
            'Authorization': 'Bearer ${_secrets.proxyToken}',
            'Content-Type': 'application/json',
          }
        : <String, String>{
            'x-goog-api-key': apiKey,
            'X-Android-Package': GeminiAgentService.androidPackageName,
            'X-Android-Cert': GeminiAgentService.releaseCertSha1,
            'Content-Type': 'application/json',
          };
    final payload = <String, dynamic>{
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': prompt}
          ],
        }
      ],
      'generationConfig': {
        'temperature': 0.1,
        'responseMimeType': 'application/json',
        if (!model.toLowerCase().startsWith('gemini-3.5'))
          'thinkingConfig': {'thinkingBudget': 0},
      },
    };
    final body = useProxy
        ? jsonEncode({'model': model, 'stream': false, 'payload': payload})
        : jsonEncode(payload);

    final client = _httpClient ?? http.Client();
    try {
      final resp = await client
          .post(uri, headers: headers, body: body)
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) {
        DiagnosticLogService.instance.log(
          'Memory',
          'Extraction skipped (HTTP ${resp.statusCode})',
        );
        return;
      }

      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      final cands = decoded['candidates'] as List<dynamic>? ?? const [];
      if (cands.isEmpty) return;
      final parts =
          ((cands.first['content'] as Map?)?['parts'] as List<dynamic>?) ??
              const [];
      final rawText = parts
          .whereType<Map>()
          .map((p) => (p['text'] ?? '').toString())
          .join()
          .trim();
      if (rawText.isEmpty) return;

      final jsonStr = _extractJsonObject(rawText);
      if (jsonStr == null) return;
      final parsed = jsonDecode(jsonStr) as Map<String, dynamic>;

      final summary = (parsed['rolling_summary'] ?? '').toString().trim();
      if (summary.isNotEmpty && conversationId.isNotEmpty) {
        await _db.saveConversationSummary(conversationId, summary);
      }

      final memList = parsed['memories'] as List<dynamic>? ?? const [];
      int savedCount = 0;
      for (final rawMem in memList) {
        if (rawMem is! Map) continue;
        final text = (rawMem['text'] ?? '').toString().trim();
        if (text.isEmpty) continue;
        final flaggedSensitive = rawMem['sensitive'] == true;
        if (flaggedSensitive ||
            SensitiveMemoryGuard.isSensitive(text) ||
            isForbiddenBehavioralInference(text)) {
          DiagnosticLogService.instance.log(
            'Memory',
            'Skipped restricted item during auto-extraction.',
          );
          continue;
        }
        final cat = (rawMem['category'] ?? 'fact').toString();
        final updId = rawMem['update_id']?.toString().trim();
        await _db.upsertMemory(
          text: text,
          category: cat,
          source: 'auto',
          updateId: (updId != null && updId.isNotEmpty) ? updId : null,
        );
        savedCount++;
      }
      if (savedCount > 0) {
        DiagnosticLogService.instance.log(
          'Memory',
          'Auto-extracted $savedCount durable memory item(s).',
        );
      }
    } catch (e) {
      DiagnosticLogService.instance.log(
        'Memory',
        'Extraction error ignored cleanly (${e.runtimeType}).',
      );
    } finally {
      if (_httpClient == null) client.close();
    }
  }

  static bool _isForbiddenBehavioralPattern(String text) {
    final lower = text.toLowerCase().trim();
    if (lower.isEmpty) return false;
    final patterns = <RegExp>[
      RegExp(r'prefers?\s+to\s+keep.*reminders?\s+enabled'),
      RegExp(r'always\s+keeps?.*reminders?\s+(on|active|enabled)'),
      RegExp(r'prefers?\s+(not\s+to\s+delete|keeping\s+all)\s+(task|reminder|to-?do)'),
      RegExp(r'triggered\s+tool|tool\s+call|clicked\s+button|used\s+(delete|create|list)_'),
    ];
    return patterns.any((rx) => rx.hasMatch(lower));
  }

  static bool isForbiddenBehavioralInference(String text) =>
      _isForbiddenBehavioralPattern(text);

  static String? _extractJsonObject(String raw) {
    final start = raw.indexOf('{');
    final end = raw.lastIndexOf('}');
    if (start == -1 || end <= start) return null;
    return raw.substring(start, end + 1);
  }
}
