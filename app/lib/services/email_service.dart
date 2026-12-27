import 'dart:async';
import 'dart:convert';
import 'package:enough_mail/enough_mail.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../utils/time_formatter.dart';
import 'diagnostic_log_service.dart';
import 'google_auth_service.dart';
import 'secret_store_service.dart';

class EmailVerifyResult {
  final bool ok;
  final String kind;
  final String message;
  final bool showGmailImapHelp;

  const EmailVerifyResult({
    required this.ok,
    required this.kind,
    required this.message,
    this.showGmailImapHelp = false,
  });

  Map<String, dynamic> toMap() => {
        'ok': ok,
        'kind': kind,
        'message': message,
        'showGmailImapHelp': showGmailImapHelp,
      };
}

/// Unified email reader/sender supporting:
/// 1) App Password / custom IMAP+SMTP (`enough_mail`)
/// 2) Optional Google Sign-In REST API when built with `GOOGLE_WEB_CLIENT_ID`
class EmailService {
  static const String imapHost = 'imap.gmail.com';
  static const int imapPort = 993;
  static const String smtpHost = 'smtp.gmail.com';
  static const int smtpPort = 587;
  static const String gmailApiBase = 'https://gmail.googleapis.com/gmail/v1/users/me';

  final SecretStoreService _secrets;
  final GoogleAuthService? _googleAuth;
  final http.Client? _httpClient;
  final Future<int> Function({
    required String host,
    required int port,
    required bool useSsl,
    required String username,
    required String password,
  })? _imapProbeOverride;
  final Future<List<Map<String, dynamic>>> Function(
    String criteria,
    int maxResults,
    bool includeBody,
  )? _imapSearchOverride;

  static const String _prefHeaderCacheKey = 'iky_email_headers_cache_v1';
  static const Duration _unreadCacheTtl = Duration(seconds: 90);
  static const Duration _unreadStaleRefreshAfter = Duration(seconds: 25);

  ImapClient? _pooledImapClient;
  String? _pooledImapKey;
  Future<void> _imapQueue = Future<void>.value();
  List<Map<String, dynamic>>? _unreadHeaderCache;
  DateTime? _unreadHeaderCacheAt;
  bool _unreadRefreshInFlight = false;
  bool lastReadUsedCache = false;

  EmailService(
    this._secrets, {
    GoogleAuthService? googleAuth,
    http.Client? httpClient,
    Future<int> Function({
      required String host,
      required int port,
      required bool useSsl,
      required String username,
      required String password,
    })? imapProbeOverride,
    Future<List<Map<String, dynamic>>> Function(
      String criteria,
      int maxResults,
      bool includeBody,
    )? imapSearchOverride,
  })  : _googleAuth = googleAuth,
        _httpClient = httpClient,
        _imapProbeOverride = imapProbeOverride,
        _imapSearchOverride = imapSearchOverride;

  bool get isConfigured => _secrets.hasGmail;

  Future<String?> _validAccessToken() async {
    final existing = _secrets.googleAccessToken;
    if (existing.isNotEmpty) return existing;
    return _googleAuth?.refreshAccessToken();
  }

  Future<http.Response> _gmailGet(String pathAndQuery) async {
    var token = await _validAccessToken();
    if (token == null || token.isEmpty) {
      throw Exception('Google access token unavailable');
    }
    final client = _httpClient ?? http.Client();
    try {
      var resp = await client.get(
        Uri.parse('$gmailApiBase$pathAndQuery'),
        headers: {'Authorization': 'Bearer $token'},
      ).timeout(const Duration(seconds: 12));

      if (resp.statusCode == 401 && _googleAuth != null) {
        final refreshed = await _googleAuth!.refreshAccessToken();
        if (refreshed != null && refreshed.isNotEmpty) {
          resp = await client.get(
            Uri.parse('$gmailApiBase$pathAndQuery'),
            headers: {'Authorization': 'Bearer $refreshed'},
          ).timeout(const Duration(seconds: 12));
        }
      }
      return resp;
    } finally {
      if (_httpClient == null) client.close();
    }
  }

  Future<http.Response> _gmailPost(
      String path, Map<String, dynamic> body) async {
    var token = await _validAccessToken();
    if (token == null || token.isEmpty) {
      throw Exception('Google access token unavailable');
    }
    final client = _httpClient ?? http.Client();
    try {
      var resp = await client
          .post(
            Uri.parse('$gmailApiBase$path'),
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json',
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 14));

      if (resp.statusCode == 401 && _googleAuth != null) {
        final refreshed = await _googleAuth!.refreshAccessToken();
        if (refreshed != null && refreshed.isNotEmpty) {
          resp = await client
              .post(
                Uri.parse('$gmailApiBase$path'),
                headers: {
                  'Authorization': 'Bearer $refreshed',
                  'Content-Type': 'application/json',
                },
                body: jsonEncode(body),
              )
              .timeout(const Duration(seconds: 14));
        }
      }
      return resp;
    } finally {
      if (_httpClient == null) client.close();
    }
  }

  /// Prewarms inbox header cache at startup / resume without fetching full email bodies.
  Future<void> prewarmCache({int maxResults = 8}) async {
    if (!isConfigured) return;
    try {
      await _loadPersistedHeaderCache();
      await readUnreadEmails(
        maxResults: maxResults,
        forceRefresh: true,
        includeBody: false,
      );
    } catch (_) {}
  }

  static final RegExp _bulkSenderRx = RegExp(
    r'\b(no[-_.]?reply|donotreply|newsletter|marketing|promo|promotions|offers?|deals?|sales?|digest|updates?|notifications?|alerts?|bounce|mailer-daemon|news@|info@|hello@)\b',
    caseSensitive: false,
  );
  static final RegExp _urgentSignalRx = RegExp(
    r'\b(urgent|asap|action required|deadline|due today|due soon|overdue|invoice|payment due|bill due|interview|exam|flight|boarding|reschedule|approval|meeting|confirm your|rsvp)\b',
    caseSensitive: false,
  );
  static final RegExp _securitySignalRx = RegExp(
    r'\b(otp|verification code|one[- ]time password|security alert|new sign[- ]in|password reset|2fa|passcode)\b',
    caseSensitive: false,
  );
  static final RegExp _promoSignalRx = RegExp(
    r'\b(unsubscribe|sale|%\s*off|discount|limited time|special offer|newsletter|weekly digest|roundup|webinar|black friday|cyber monday|free trial|upgrade now|promo code|coupon)\b',
    caseSensitive: false,
  );

  /// Extracts a clean human-readable display name from an RFC From header.
  static String formatSenderName(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return 'Unknown sender';
    final angle = RegExp(r'^"?([^"<]+?)"?\s*<[^>]+>$').firstMatch(s);
    if (angle != null && angle.group(1)!.trim().isNotEmpty) {
      return angle.group(1)!.trim();
    }
    final bareEmail = RegExp(r'<([^>]+)>').firstMatch(s);
    if (bareEmail != null) return bareEmail.group(1)!.trim();
    return s;
  }

  /// Strips HTML `<style>`/`<script>` blocks, tags, entities, and quoted reply
  /// chains into a clean short snippet without storing bodies on disk.
  static String cleanHtmlSnippet(String raw, {int maxChars = 220}) {
    if (raw.trim().isEmpty) return '';
    var s = raw
        .replaceAll(RegExp(r'<style[\s\S]*?</style>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'<script[\s\S]*?</script>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'<!--[\s\S]*?-->'), ' ')
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'");
    // Drop common quoted reply tails so summaries reflect the new message.
    final quoteMatch = RegExp(r'\bOn\s+.{10,80}\bwrote:').firstMatch(s);
    if (quoteMatch != null && quoteMatch.start > 30) {
      s = s.substring(0, quoteMatch.start);
    }
    s = s
        .replaceAll(RegExp(r'^\s*>.*$', multiLine: true), ' ')
        .replaceAll(RegExp(r'https?://\S{45,}'), '[link]')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (s.length <= maxChars) return s;
    final cut = s.substring(0, maxChars - 3);
    final sp = cut.lastIndexOf(' ');
    return '${(sp > maxChars ~/ 2 ? cut.substring(0, sp) : cut).trim()}...';
  }

  /// Classifies an email using RFC headers, Gmail labels, sender patterns,
  /// and subject/snippet signals so promos never drown real messages.
  static ({
    String category,
    int priorityScore,
    bool isBulk,
    String senderDisplay,
  }) classifyEmail(Map<String, dynamic> mail) {
    final rawSender = (mail['sender'] ?? '').toString();
    final senderDisplay = formatSenderName(rawSender);
    final senderLow = rawSender.toLowerCase();
    final subject = (mail['subject'] ?? '').toString();
    final snippet = (mail['snippet'] ?? '').toString();
    final combined = '$subject $snippet';
    final labels = (mail['label_ids'] is List)
        ? (mail['label_ids'] as List)
            .map((e) => e.toString().toUpperCase())
            .toSet()
        : const <String>{};
    final hasUnsub = mail['has_list_unsubscribe'] == true ||
        (mail['list_unsubscribe'] ?? '').toString().trim().isNotEmpty;
    final precedence = (mail['precedence'] ?? '').toString().toLowerCase();
    final autoSub = (mail['auto_submitted'] ?? '').toString().toLowerCase();

    final isBulkHeader = hasUnsub ||
        precedence == 'bulk' ||
        precedence == 'list' ||
        precedence == 'junk' ||
        (autoSub.isNotEmpty && autoSub != 'no');
    final isPromoLabel = labels.contains('CATEGORY_PROMOTIONS') ||
        labels.contains('CATEGORY_SOCIAL') ||
        labels.contains('CATEGORY_FORUMS');
    final isBulkSender = _bulkSenderRx.hasMatch(senderLow);
    final isPromoText = _promoSignalRx.hasMatch(combined);
    final isUrgent = _urgentSignalRx.hasMatch(combined);
    final isSecurity = _securitySignalRx.hasMatch(combined);
    final isReply = RegExp(r'^(re|fwd):', caseSensitive: false).hasMatch(subject.trim());

    if (isSecurity) {
      return (
        category: 'security',
        priorityScore: 25,
        isBulk: true,
        senderDisplay: senderDisplay,
      );
    }

    if (isPromoLabel || (hasUnsub && !isUrgent) || (isPromoText && !isUrgent)) {
      return (
        category: 'promo',
        priorityScore: -20,
        isBulk: true,
        senderDisplay: senderDisplay,
      );
    }

    if (isBulkHeader || isBulkSender || labels.contains('CATEGORY_UPDATES')) {
      return (
        category: isUrgent ? 'primary' : 'automated',
        priorityScore: isUrgent ? 45 : 5,
        isBulk: !isUrgent,
        senderDisplay: senderDisplay,
      );
    }

    int score = 30;
    if (isUrgent) score += 35;
    if (isReply) score += 12;
    return (
      category: 'primary',
      priorityScore: score,
      isBulk: false,
      senderDisplay: senderDisplay,
    );
  }

  /// Prepares a compact, ranked inbox summary payload for Gemini & Briefing.
  static Map<String, dynamic> buildRankedInboxSnapshot(
    List<Map<String, dynamic>> rawEmails, {
    int maxReturned = 8,
  }) {
    final important = <Map<String, dynamic>>[];
    final automated = <Map<String, dynamic>>[];
    final promoSenders = <String>[];
    int promoCount = 0;

    for (final mail in rawEmails) {
      final cls = classifyEmail(mail);
      final rawSubj = (mail['subject'] ?? '').toString().trim();
      final compact = <String, dynamic>{
        'id': (mail['id'] ?? '').toString(),
        'sender': cls.senderDisplay,
        'subject': rawSubj.isNotEmpty ? rawSubj : '(No subject)',
        'snippet': cleanHtmlSnippet(
          (mail['snippet'] ?? mail['body'] ?? '').toString(),
          maxChars: 200,
        ),
        'date': (mail['date'] ?? '').toString(),
        'category': cls.category,
        'priority_score': cls.priorityScore,
      };
      if (cls.category == 'promo') {
        promoCount++;
        if (promoSenders.length < 4 && !promoSenders.contains(cls.senderDisplay)) {
          promoSenders.add(cls.senderDisplay);
        }
      } else if (cls.category == 'primary') {
        important.add(compact);
      } else {
        automated.add(compact);
      }
    }

    important.sort((a, b) =>
        (b['priority_score'] as int).compareTo(a['priority_score'] as int));
    automated.sort((a, b) =>
        (b['priority_score'] as int).compareTo(a['priority_score'] as int));

    final merged = <Map<String, dynamic>>[
      ...important.take(maxReturned),
      if (important.length < maxReturned)
        ...automated.take(maxReturned - important.length),
    ];

    return {
      'total_unread_scanned': rawEmails.length,
      'important_count': important.length,
      'automated_count': automated.length,
      'filtered_promo_count': promoCount,
      'filtered_promo_senders': promoSenders,
      'emails': merged,
    };
  }

  /// Drops cached email headers and closes any pooled IMAP connection cleanly.
  Future<void> invalidateCacheAndClosePool() async {
    _unreadHeaderCache = null;
    _unreadHeaderCacheAt = null;
    lastReadUsedCache = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_prefHeaderCacheKey);
    } catch (_) {}
    await _closePooledImap();
  }

  Future<void> _loadPersistedHeaderCache() async {
    if (_unreadHeaderCache != null || _imapSearchOverride != null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefHeaderCacheKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      final tsMs = (decoded['ts'] as num?)?.toInt() ?? 0;
      final list = decoded['items'] as List<dynamic>? ?? [];
      if (tsMs <= 0 || list.isEmpty) return;
      final cachedAt = DateTime.fromMillisecondsSinceEpoch(tsMs);
      if (DateTime.now().difference(cachedAt) > const Duration(minutes: 10)) {
        return;
      }
      _unreadHeaderCache = list
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      _unreadHeaderCacheAt = cachedAt;
    } catch (_) {}
  }

  Future<void> _persistHeaderCache(List<Map<String, dynamic>> items) async {
    if (_imapSearchOverride != null) return;
    try {
      // Security guarantee: store metadata headers ONLY — never email bodies at rest.
      final slim = items.take(15).map((m) {
        return {
          'id': (m['id'] ?? '').toString(),
          'sender': (m['sender'] ?? '').toString(),
          'subject': (m['subject'] ?? '').toString(),
          'date': (m['date'] ?? '').toString(),
        };
      }).toList();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _prefHeaderCacheKey,
        jsonEncode({
          'ts': DateTime.now().millisecondsSinceEpoch,
          'items': slim,
        }),
      );
    } catch (_) {}
  }

  Future<void> _closePooledImap() async {
    final c = _pooledImapClient;
    _pooledImapClient = null;
    _pooledImapKey = null;
    if (c != null) {
      try {
        await c.logout().timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
  }

  Future<T> _runImapQueued<T>(Future<T> Function() op) {
    final next = _imapQueue.then((_) => op());
    _imapQueue = next.then((_) {}, onError: (_) {});
    return next;
  }

  Future<ImapClient> _ensureImapConnected() async {
    final addr = _secrets.gmailAddress;
    final pwd = _secrets.gmailAppPassword;
    final host = _secrets.imapHost;
    final port = _secrets.imapPort;
    final ssl = _secrets.imapUseSsl;
    final key = '$addr|$host|$port|$ssl';

    if (_pooledImapClient != null && _pooledImapKey == key) {
      try {
        if (_pooledImapClient!.isLoggedIn) {
          await _pooledImapClient!.noop().timeout(const Duration(seconds: 4));
          return _pooledImapClient!;
        }
      } catch (_) {
        await _closePooledImap();
      }
    } else if (_pooledImapClient != null) {
      await _closePooledImap();
    }

    final client = ImapClient(isLogEnabled: false);
    await client
        .connectToServer(host, port, isSecure: ssl)
        .timeout(const Duration(seconds: 12));
    await client.login(addr, pwd).timeout(const Duration(seconds: 10));
    await client.selectInbox().timeout(const Duration(seconds: 10));
    _pooledImapClient = client;
    _pooledImapKey = key;
    return client;
  }

  void _scheduleUnreadRefresh(int maxResults) {
    if (_unreadRefreshInFlight) return;
    _unreadRefreshInFlight = true;
    unawaited(
      readUnreadEmails(
        maxResults: maxResults,
        forceRefresh: true,
        includeBody: false,
      ).catchError((_) => <Map<String, dynamic>>[]).whenComplete(() {
        _unreadRefreshInFlight = false;
      }),
    );
  }

  bool get hasFreshUnreadCache =>
      _unreadHeaderCache != null &&
      _unreadHeaderCacheAt != null &&
      DateTime.now().difference(_unreadHeaderCacheAt!) <= _unreadCacheTtl;

  Future<List<Map<String, dynamic>>> readUnreadEmails({
    int maxResults = 5,
    bool forceRefresh = false,
    bool includeBody = false,
  }) async {
    lastReadUsedCache = false;
    if (!isConfigured) return [];
    if (!forceRefresh && !includeBody) {
      await _loadPersistedHeaderCache();
      final cached = _unreadHeaderCache;
      final cachedAt = _unreadHeaderCacheAt;
      if (cached != null && cachedAt != null) {
        final age = DateTime.now().difference(cachedAt);
        if (age <= _unreadCacheTtl) {
          lastReadUsedCache = true;
          if (age >= _unreadStaleRefreshAfter) {
            _scheduleUnreadRefresh(maxResults < 8 ? 8 : maxResults);
          }
          return cached.take(maxResults).toList();
        }
      }
    }

    final List<Map<String, dynamic>> fresh = _secrets.hasGoogleAuth
        ? await _restListMessages(query: 'is:unread', maxResults: maxResults)
        : await _searchImap(
            'UNSEEN',
            maxResults: maxResults,
            includeBody: includeBody,
          );
    _unreadHeaderCache = fresh;
    _unreadHeaderCacheAt = DateTime.now();
    await _persistHeaderCache(fresh);
    return fresh;
  }

  /// Searches the FULL mailbox (read, unread, promotions, updates, archived, and spam)
  /// across sender, display name, domain, and subject. Never short-circuits on the
  /// unread header cache, deduplicates matches, and returns results newest-first.
  Future<List<Map<String, dynamic>>> searchEmails(
    String query, {
    int maxResults = 25,
    bool includeBody = true,
  }) async {
    if (!isConfigured) return [];
    final raw = query.replaceAll('"', '').trim();
    final safeMax = maxResults.clamp(1, 50);

    // Build flexible query terms (e.g. "Epic Games" -> matches "Epic Games" and "epicgames").
    final compactAlias = raw.toLowerCase().replaceAll(RegExp(r'\s+'), '');
    final words = raw
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((w) => w.length >= 2)
        .toList();

    List<Map<String, dynamic>> rawMatches;
    if (_secrets.hasGoogleAuth) {
      final restQuery = raw.isEmpty
          ? ''
          : (words.length >= 2 && compactAlias != raw.toLowerCase()
              ? '($raw OR $compactAlias)'
              : raw);
      rawMatches = await _restListMessages(
        query: restQuery,
        maxResults: safeMax,
        includeSpamTrash: true,
      );
    } else if (_imapSearchOverride != null) {
      rawMatches = await _imapSearchOverride!(
        raw.isEmpty ? 'ALL' : 'TEXT "$raw"',
        safeMax,
        includeBody,
      );
    } else {
      rawMatches = await _searchImapAllFolders(
        raw,
        words: words,
        compactAlias: compactAlias,
        maxResults: safeMax,
        includeBody: includeBody,
      );
    }

    // Deduplicate by message id (or sender+subject+date fallback) and filter strictly
    // when override/search returned extra items, then sort newest first.
    final seen = <String>{};
    final filtered = <Map<String, dynamic>>[];
    for (final m in rawMatches) {
      final id = (m['id'] ?? '').toString().trim();
      final sender = (m['sender'] ?? '').toString();
      final subject = (m['subject'] ?? '').toString();
      final date = (m['date'] ?? '').toString();
      final dedupeKey = id.isNotEmpty
          ? id
          : '${sender.toLowerCase()}|${subject.toLowerCase()}|$date';
      if (!seen.add(dedupeKey)) continue;

      if (raw.isNotEmpty && _imapSearchOverride != null) {
        final hay =
            '$sender $subject ${(m['snippet'] ?? '')}'.toLowerCase();
        final hayCompact = hay.replaceAll(RegExp(r'[^a-z0-9]'), '');
        final matchDirect = hay.contains(raw.toLowerCase()) ||
            (compactAlias.length >= 3 && hayCompact.contains(compactAlias)) ||
            (words.isNotEmpty && words.every((w) => hay.contains(w)));
        if (!matchDirect) continue;
      }

      filtered.add({
        ...m,
        'friendly_date': TimeFormatter.formatFriendlyDateTime(date),
      });
    }

    filtered.sort((a, b) {
      final da = TimeFormatter.parseFlexibleDate((a['date'] ?? '').toString());
      final db = TimeFormatter.parseFlexibleDate((b['date'] ?? '').toString());
      if (da == null && db == null) return 0;
      if (da == null) return 1;
      if (db == null) return -1;
      return db.compareTo(da); // newest first
    });
    return filtered.take(safeMax).toList();
  }

  Future<List<Map<String, dynamic>>> _searchImapAllFolders(
    String rawQuery, {
    required List<String> words,
    required String compactAlias,
    required int maxResults,
    required bool includeBody,
  }) async {
    return _runImapQueued(() async {
      ImapClient client = await _ensureImapConnected();
      final candidateBoxes = <Mailbox>[];
      try {
        final boxes = await client
            .listMailboxes()
            .timeout(const Duration(seconds: 8));
        final seenPaths = <String>{};
        void addIfMatch(bool Function(Mailbox b) pred) {
          for (final b in boxes) {
            if (seenPaths.contains(b.path)) continue;
            if (pred(b)) {
              seenPaths.add(b.path);
              candidateBoxes.add(b);
            }
          }
        }
        // Prefer Gmail [Gmail]/All Mail + Spam (covers read, promos, updates, archived, spam).
        addIfMatch((b) =>
            b.isArchive ||
            b.path.toLowerCase().contains('all mail') ||
            b.path.toLowerCase() == 'archive');
        addIfMatch((b) => b.isInbox || b.path.toLowerCase() == 'inbox');
        addIfMatch((b) =>
            b.isJunk ||
            b.path.toLowerCase().contains('spam') ||
            b.path.toLowerCase().contains('junk'));
        // If no All Mail folder exists, also check Promotions/Updates/Social folders.
        if (!candidateBoxes.any((b) =>
            b.isArchive || b.path.toLowerCase().contains('all mail'))) {
          addIfMatch((b) {
            final p = b.path.toLowerCase();
            return p.contains('promotion') ||
                p.contains('update') ||
                p.contains('social') ||
                p.contains('newsletter');
          });
        }
      } catch (_) {}

      final criteria = _buildImapSearchCriteria(
        rawQuery,
        words: words,
        compactAlias: compactAlias,
      );

      final collected = <Map<String, dynamic>>[];
      final seenIds = <String>{};
      final boxesToSearch = candidateBoxes.isNotEmpty
          ? candidateBoxes.take(5).toList()
          : <Mailbox>[];

      if (boxesToSearch.isEmpty) {
        final rows = await _executeImapFetch(
          client,
          criteria: criteria,
          maxResults: maxResults,
          includeBody: includeBody,
        );
        return rows;
      }

      for (final box in boxesToSearch) {
        try {
          await client.selectMailbox(box).timeout(const Duration(seconds: 8));
          final rows = await _executeImapFetch(
            client,
            criteria: criteria,
            maxResults: maxResults,
            includeBody: includeBody,
          );
          for (final r in rows) {
            final id = (r['id'] ?? '').toString();
            if (id.isEmpty || seenIds.add(id)) {
              collected.add({...r, 'folder': box.name});
            }
          }
        } catch (_) {
          // Continue searching remaining folders (never drop everything for one box).
        }
      }
      // Restore INBOX selection for pooled reuse.
      try {
        await client.selectInbox().timeout(const Duration(seconds: 5));
      } catch (_) {}
      return collected;
    });
  }

  static String _buildImapSearchCriteria(
    String raw, {
    required List<String> words,
    required String compactAlias,
  }) {
    final clean = raw.replaceAll('"', '').trim();
    if (clean.isEmpty) return 'ALL';
    final clauses = <String>[
      'FROM "$clean"',
      'SUBJECT "$clean"',
      'TEXT "$clean"',
    ];
    if (words.length >= 2 && compactAlias.length >= 3) {
      clauses.add('FROM "$compactAlias"');
      clauses.add('SUBJECT "$compactAlias"');
    }
    var expr = clauses.first;
    for (int i = 1; i < clauses.length; i++) {
      expr = 'OR ($expr) (${clauses[i]})';
    }
    return expr;
  }

  Future<List<Map<String, dynamic>>> _restListMessages({
    required String query,
    required int maxResults,
    bool includeSpamTrash = false,
  }) async {
    final qParam = query.isEmpty ? '' : '&q=${Uri.encodeQueryComponent(query)}';
    final spamParam = includeSpamTrash ? '&includeSpamTrash=true' : '';
    final listResp =
        await _gmailGet('/messages?maxResults=$maxResults$qParam$spamParam');
    if (listResp.statusCode != 200) {
      DiagnosticLogService.instance.log(
        'Email',
        'Gmail REST list returned HTTP ${listResp.statusCode}',
      );
      throw Exception('Gmail HTTP ${listResp.statusCode}');
    }
    final data = jsonDecode(listResp.body) as Map<String, dynamic>;
    final rawMsgs = (data['messages'] as List<dynamic>? ?? []);
    if (rawMsgs.isEmpty) return [];

    // Fetch metadata for all messages in parallel rather than sequentially.
    final ids = rawMsgs
        .take(maxResults)
        .map((item) => (item['id'] ?? '').toString())
        .where((id) => id.isNotEmpty)
        .toList();
    final fetched = await Future.wait(ids.map((id) async {
      final detailResp = await _gmailGet('/messages/$id?format=metadata'
          '&metadataHeaders=Subject&metadataHeaders=From&metadataHeaders=Date'
          '&metadataHeaders=List-Unsubscribe&metadataHeaders=Auto-Submitted'
          '&metadataHeaders=Precedence');
      if (detailResp.statusCode != 200) return null;
      final d = jsonDecode(detailResp.body) as Map<String, dynamic>;
      final payload = d['payload'] as Map<String, dynamic>? ?? {};
      final headers = (payload['headers'] as List<dynamic>? ?? []);
      String headerVal(String name) {
        for (final h in headers) {
          if ((h['name'] ?? '').toString().toLowerCase() == name.toLowerCase()) {
            return (h['value'] ?? '').toString();
          }
        }
        return '';
      }

      final cleanSnippet = cleanHtmlSnippet((d['snippet'] ?? '').toString());
      final unsub = headerVal('List-Unsubscribe');
      return <String, dynamic>{
        'id': id,
        'sender': headerVal('From').isNotEmpty ? headerVal('From') : 'Unknown sender',
        'subject': headerVal('Subject').isNotEmpty ? headerVal('Subject') : '(No subject)',
        'snippet': cleanSnippet,
        'date': headerVal('Date'),
        'label_ids': (d['labelIds'] as List<dynamic>? ?? [])
            .map((e) => e.toString())
            .toList(),
        'has_list_unsubscribe': unsub.trim().isNotEmpty,
        'auto_submitted': headerVal('Auto-Submitted'),
        'precedence': headerVal('Precedence'),
        'body': cleanSnippet,
      };
    }));
    return fetched.whereType<Map<String, dynamic>>().toList();
  }

  Future<List<Map<String, dynamic>>> _searchImap(
    String criteria, {
    required int maxResults,
    bool includeBody = false,
  }) async {
    if (_imapSearchOverride != null) {
      return _imapSearchOverride!(criteria, maxResults, includeBody);
    }
    return _runImapQueued(() async {
      ImapClient client = await _ensureImapConnected();
      try {
        return await _executeImapFetch(
          client,
          criteria: criteria,
          maxResults: maxResults,
          includeBody: includeBody,
        );
      } catch (_) {
        // Reconnect once if pooled socket went stale.
        await _closePooledImap();
        client = await _ensureImapConnected();
        return await _executeImapFetch(
          client,
          criteria: criteria,
          maxResults: maxResults,
          includeBody: includeBody,
        );
      }
    });
  }

  Future<List<Map<String, dynamic>>> _executeImapFetch(
    ImapClient client, {
    required String criteria,
    required int maxResults,
    required bool includeBody,
  }) async {
    final searchRes = await client
        .uidSearchMessages(searchCriteria: criteria)
        .timeout(const Duration(seconds: 12));
    final seq = searchRes.matchingSequence;
    if (seq == null || seq.isEmpty) return [];

    final allIds = seq.toList();
    final recentIds = allIds.reversed.take(maxResults).toList();
    final fetchSeq = MessageSequence.fromIds(recentIds, isUid: true);

    final fetchCriterion = includeBody ? 'BODY.PEEK[]' : 'BODY.PEEK[HEADER]';
    final fetchRes = await client
        .uidFetchMessages(fetchSeq, fetchCriterion)
        .timeout(const Duration(seconds: 15));

    final results = <Map<String, dynamic>>[];
    for (final msg in fetchRes.messages.reversed) {
      final msgId = (msg.getHeaderValue('message-id') ?? '').trim();
      final sender = msg.fromEmail ?? msg.decodeSender().join(', ');
      final subject = msg.decodeSubject() ?? '(No subject)';
      final dt = msg.decodeDate()?.toLocal().toString() ?? '';
      final listUnsub = (msg.getHeaderValue('list-unsubscribe') ?? '').trim();
      final autoSub = (msg.getHeaderValue('auto-submitted') ?? '').trim();
      final precedence = (msg.getHeaderValue('precedence') ?? '').trim();
      String cleanBody = '';
      String snippet = '';
      if (includeBody) {
        var body = msg.decodeTextPlainPart() ?? '';
        if (body.trim().isEmpty) {
          body = msg.decodeTextHtmlPart() ?? '';
        }
        snippet = cleanHtmlSnippet(body, maxChars: 220);
        cleanBody = snippet;
      }

      results.add({
        'id': msgId.isNotEmpty ? msgId : 'imap_uid_${msg.uid ?? msg.sequenceId}',
        'uid': msg.uid,
        'sender': sender.isNotEmpty ? sender : 'Unknown sender',
        'subject': subject,
        'snippet': snippet,
        'date': dt,
        'has_list_unsubscribe': listUnsub.isNotEmpty,
        'auto_submitted': autoSub,
        'precedence': precedence,
        if (cleanBody.isNotEmpty) 'body': cleanBody,
      });
    }
    return results;
  }

  String _encodeRawMime({
    required String from,
    required String to,
    required String subject,
    required String body,
  }) {
    final mime = 'From: $from\r\n'
        'To: $to\r\n'
        'Subject: $subject\r\n'
        'Content-Type: text/plain; charset="utf-8"\r\n\r\n'
        '$body';
    return base64UrlEncode(utf8.encode(mime)).replaceAll('=', '');
  }

  Future<Map<String, dynamic>> draftEmail({
    required String to,
    required String subject,
    required String body,
  }) async {
    if (!isConfigured) {
      return {
        'ok': false,
        'id': null,
        'reason': 'Email is not connected yet.',
        'status': 'not_configured',
        'message': 'Connect your email account in Settings first.',
      };
    }

    if (to.trim().isEmpty) {
      return {
        'ok': false,
        'id': null,
        'reason': 'Recipient email address is required.',
        'status': 'error',
        'message': 'Please specify a recipient email address.',
      };
    }

    if (_secrets.hasGoogleAuth) {
      try {
        final raw = _encodeRawMime(
          from: _secrets.googleEmail,
          to: to,
          subject: subject,
          body: body,
        );
        final resp = await _gmailPost('/drafts', {
          'message': {'raw': raw},
        });
        if (resp.statusCode == 200 || resp.statusCode == 201) {
          String? draftId;
          try {
            final parsed = jsonDecode(resp.body) as Map<String, dynamic>;
            draftId = parsed['id']?.toString();
          } catch (_) {}
          return {
            'ok': true,
            'id': draftId ?? 'draft_${DateTime.now().millisecondsSinceEpoch}',
            'reason': 'Draft saved in Gmail.',
            'status': 'drafted',
            'to': to,
            'subject': subject,
            'message': 'Draft saved in Gmail for $to.',
          };
        }
        DiagnosticLogService.instance.log(
          'Email',
          'Gmail REST draft HTTP ${resp.statusCode}',
        );
        return {
          'ok': false,
          'id': null,
          'reason': 'Gmail returned HTTP ${resp.statusCode} when saving draft.',
          'status': 'error',
          'message': 'Could not save draft right now (HTTP ${resp.statusCode}).',
        };
      } catch (e) {
        DiagnosticLogService.instance.log('Email', 'REST draft error: ${e.runtimeType}');
        return {
          'ok': false,
          'id': null,
          'reason': 'Network error while saving Gmail draft (${e.runtimeType}).',
          'status': 'error',
          'message': 'Could not reach Gmail to save draft right now.',
        };
      }
    }

    final addr = _secrets.gmailAddress;
    final pwd = _secrets.gmailAppPassword;
    final host = _secrets.imapHost;
    final port = _secrets.imapPort;
    final ssl = _secrets.imapUseSsl;
    final builder = MessageBuilder.prepareMultipartAlternativeMessage()
      ..from = [MailAddress(null, addr)]
      ..to = [MailAddress(null, to)]
      ..subject = subject
      ..addTextPlain(body);
    final mimeMsg = builder.buildMimeMessage();

    final client = ImapClient(isLogEnabled: false);
    try {
      await client
          .connectToServer(host, port, isSecure: ssl)
          .timeout(const Duration(seconds: 15));
      await client.login(addr, pwd).timeout(const Duration(seconds: 10));
      final mailboxes = await client.listMailboxes();
      Mailbox? drafts;
      for (final mb in mailboxes) {
        if (mb.isDrafts || mb.name.toLowerCase().contains('draft')) {
          drafts = mb;
          break;
        }
      }
      if (drafts != null) {
        await client.selectMailbox(drafts);
      }
      await client.appendMessage(
        mimeMsg,
        targetMailbox: drafts,
        flags: [MessageFlags.draft],
      );
      return {
        'ok': true,
        'id': 'imap_draft_${DateTime.now().millisecondsSinceEpoch}',
        'reason': 'Draft saved in Drafts folder.',
        'status': 'drafted',
        'to': to,
        'subject': subject,
        'message': 'Draft saved in Drafts for $to.',
      };
    } catch (e) {
      DiagnosticLogService.instance.log('Email', 'IMAP draft error: ${e.runtimeType}');
      return {
        'ok': false,
        'id': null,
        'reason': classifyImapError(e, isGmail: host == imapHost).message,
        'status': 'error',
        'message': 'Could not save draft right now.',
      };
    } finally {
      try {
        await client.logout().timeout(const Duration(seconds: 3));
      } catch (_) {}
    }
  }

  Future<Map<String, dynamic>> sendEmailDirect({
    required String to,
    required String subject,
    required String body,
  }) async {
    if (!isConfigured) {
      return {
        'ok': false,
        'id': null,
        'reason': 'Email is not connected yet.',
        'status': 'not_configured',
        'message': 'Connect your email in Settings first.',
      };
    }

    if (to.trim().isEmpty) {
      return {
        'ok': false,
        'id': null,
        'reason': 'Recipient email address is missing.',
        'status': 'error',
        'message': 'Recipient email address is required.',
      };
    }

    if (_secrets.hasGoogleAuth) {
      try {
        final raw = _encodeRawMime(
          from: _secrets.googleEmail,
          to: to,
          subject: subject,
          body: body,
        );
        final resp = await _gmailPost('/messages/send', {'raw': raw});
        if (resp.statusCode == 200 || resp.statusCode == 201) {
          String? msgId;
          try {
            final parsed = jsonDecode(resp.body) as Map<String, dynamic>;
            msgId = parsed['id']?.toString();
          } catch (_) {}
          return {
            'ok': true,
            'id': msgId ?? 'sent_${DateTime.now().millisecondsSinceEpoch}',
            'reason': 'Email sent via Gmail.',
            'status': 'sent',
            'to': to,
            'subject': subject,
            'message': 'Email sent to $to.',
          };
        }
        DiagnosticLogService.instance.log(
          'Email',
          'Gmail REST send HTTP ${resp.statusCode}',
        );
        return {
          'ok': false,
          'id': null,
          'reason': 'Gmail returned HTTP ${resp.statusCode} when sending.',
          'status': 'error',
          'message': 'Could not send email (HTTP ${resp.statusCode}).',
        };
      } catch (e) {
        DiagnosticLogService.instance.log('Email', 'REST send error: ${e.runtimeType}');
        return {
          'ok': false,
          'id': null,
          'reason': 'Network error while sending email (${e.runtimeType}).',
          'status': 'error',
          'message': 'Could not reach Gmail to send right now.',
        };
      }
    }

    final addr = _secrets.gmailAddress;
    final pwd = _secrets.gmailAppPassword;
    final sHost = _secrets.smtpHost;
    final sPort = _secrets.smtpPort;
    final builder = MessageBuilder.prepareMultipartAlternativeMessage()
      ..from = [MailAddress(null, addr)]
      ..to = [MailAddress(null, to)]
      ..subject = subject
      ..addTextPlain(body);
    final mimeMsg = builder.buildMimeMessage();

    final smtp = SmtpClient('iky', isLogEnabled: false);
    try {
      await smtp
          .connectToServer(sHost, sPort, isSecure: sPort == 465)
          .timeout(const Duration(seconds: 15));
      await smtp.ehlo();
      if (sPort != 465) {
        await smtp.startTls();
      }
      await smtp.authenticate(addr, pwd, AuthMechanism.login);
      final sendRes = await smtp.sendMessage(mimeMsg);
      if (sendRes.isFailedStatus) {
        return {
          'ok': false,
          'id': null,
          'reason': 'Mail server rejected the message.',
          'status': 'error',
          'message': 'Could not send email — server rejected it.',
        };
      }
      return {
        'ok': true,
        'id': 'smtp_${DateTime.now().millisecondsSinceEpoch}',
        'reason': 'Email sent via SMTP.',
        'status': 'sent',
        'to': to,
        'subject': subject,
        'message': 'Email sent to $to.',
      };
    } catch (e) {
      DiagnosticLogService.instance.log('Email', 'SMTP send error: ${e.runtimeType}');
      return {
        'ok': false,
        'id': null,
        'reason': classifyImapError(e, isGmail: _secrets.imapHost == imapHost).message,
        'status': 'error',
        'message': 'Could not send email right now.',
      };
    } finally {
      try {
        await smtp.quit();
      } catch (_) {}
    }
  }

  /// Maps IMAP login errors to plain-language guidance without leaking technical text.
  static EmailVerifyResult classifyImapError(
    Object error, {
    bool isGmail = true,
  }) {
    final low = error.toString().toLowerCase();
    if (low.contains('imap') &&
        (low.contains('disabled') ||
            low.contains('not enabled') ||
            low.contains('enable imap'))) {
      return const EmailVerifyResult(
        ok: false,
        kind: 'imap_disabled',
        showGmailImapHelp: true,
        message:
            'IMAP is turned off in Gmail. Enable IMAP in Gmail Forwarding and POP/IMAP settings, then try again.',
      );
    }
    if (low.contains('application-specific') ||
        low.contains('2-step') ||
        low.contains('two-step') ||
        low.contains('web login') ||
        low.contains('log in via your web browser')) {
      return const EmailVerifyResult(
        ok: false,
        kind: 'two_step_off',
        message:
            '2-Step Verification is turned off on that Google account. Turn it on in Step 1, create an App Password, and try again.',
      );
    }
    if (low.contains('workspace') ||
        low.contains('enterprise') ||
        low.contains('admin') ||
        low.contains('policy') ||
        low.contains('organization') ||
        low.contains('not allowed') ||
        low.contains('blocked')) {
      return const EmailVerifyResult(
        ok: false,
        kind: 'account_blocked',
        message:
            'This account type blocks App Passwords. Try another Gmail account, use Other email provider, or skip for now.',
      );
    }
    if (low.contains('auth') ||
        low.contains('invalid') ||
        low.contains('credentials') ||
        low.contains('authenticationfailed') ||
        low.contains('login failed') ||
        low.contains('bad password')) {
      return EmailVerifyResult(
        ok: false,
        kind: 'wrong_password',
        message: isGmail
            ? 'Wrong email or App Password. Create a 16-letter App Password in Step 2 (not your normal Google password).'
            : 'Wrong username or password. Double-check your login details and try again.',
      );
    }
    if (low.contains('timeout') ||
        low.contains('socket') ||
        low.contains('host') ||
        low.contains('connection') ||
        low.contains('failed host lookup')) {
      return const EmailVerifyResult(
        ok: false,
        kind: 'network',
        message:
            'Could not reach the mail server. Check your internet connection or server settings.',
      );
    }
    return EmailVerifyResult(
      ok: false,
      kind: 'other',
      message: isGmail
          ? 'Could not sign in with that App Password. Double-check it and try again.'
          : 'Could not connect to that mail server. Double-check host, port, SSL, and password.',
    );
  }

  /// Verifies pasted Gmail + 16-letter App Password OR custom IMAP server credentials.
  Future<Map<String, dynamic>> verifyCredentials({
    required String address,
    required String appPassword,
    String? host,
    int? port,
    bool? useSsl,
  }) async {
    final cleanAddr = address.trim();
    final effectiveHost =
        (host != null && host.trim().isNotEmpty) ? host.trim() : imapHost;
    final effectivePort = port ?? ((useSsl ?? true) ? imapPort : 143);
    final effectiveSsl = useSsl ?? true;
    final isGmail = effectiveHost.toLowerCase() == imapHost;
    final cleanPwd =
        isGmail ? appPassword.replaceAll(RegExp(r'\s+'), '') : appPassword.trim();

    if (cleanAddr.isEmpty || (isGmail && !cleanAddr.contains('@'))) {
      return EmailVerifyResult(
        ok: false,
        kind: 'validation',
        message: isGmail
            ? 'Enter a valid Gmail address.'
            : 'Enter your email username.',
      ).toMap();
    }
    if (isGmail && cleanPwd.length < 16) {
      return const EmailVerifyResult(
        ok: false,
        kind: 'validation',
        message: 'Enter your 16-letter Google App Password (spaces are fine).',
      ).toMap();
    }
    if (!isGmail && cleanPwd.isEmpty) {
      return const EmailVerifyResult(
        ok: false,
        kind: 'validation',
        message: 'Enter your email password.',
      ).toMap();
    }

    if (_imapProbeOverride != null) {
      try {
        final count = await _imapProbeOverride!(
          host: effectiveHost,
          port: effectivePort,
          useSsl: effectiveSsl,
          username: cleanAddr,
          password: cleanPwd,
        );
        return EmailVerifyResult(
          ok: true,
          kind: 'ok',
          message: 'Email connected ($count messages in inbox).',
        ).toMap();
      } catch (e) {
        return classifyImapError(e, isGmail: isGmail).toMap();
      }
    }

    final client = ImapClient(isLogEnabled: false);
    try {
      await client
          .connectToServer(effectiveHost, effectivePort, isSecure: effectiveSsl)
          .timeout(const Duration(seconds: 12));
      await client
          .login(cleanAddr, cleanPwd)
          .timeout(const Duration(seconds: 10));
      final inbox =
          await client.selectInbox().timeout(const Duration(seconds: 10));
      return EmailVerifyResult(
        ok: true,
        kind: 'ok',
        message:
            'Email connected (${inbox.messagesExists} messages in inbox).',
      ).toMap();
    } catch (e) {
      DiagnosticLogService.instance
          .log('Email', 'IMAP verify error: ${e.runtimeType}');
      return classifyImapError(e, isGmail: isGmail).toMap();
    } finally {
      try {
        await client.logout().timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
  }

  Future<Map<String, dynamic>> testConnection() async {
    if (!isConfigured) {
      return {'ok': false, 'message': 'Email not connected yet.'};
    }
    try {
      final unread = await readUnreadEmails(maxResults: 2);
      return {
        'ok': true,
        'message': unread.isEmpty
            ? 'Connected (${_secrets.activeEmailAddress}) — inbox is clear.'
            : 'Connected (${_secrets.activeEmailAddress}) — ${unread.length} unread.',
      };
    } catch (e) {
      DiagnosticLogService.instance.log('Email', 'Test connection failed: ${e.runtimeType}');
      return {
        'ok': false,
        'message': 'Could not reach inbox — please reconnect in Settings.',
      };
    }
  }
}
