import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iky_bot/services/briefing_service.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/voice_service.dart';
import 'package:iky_bot/theme/app_colors.dart';
import 'package:shared_preferences/shared_preferences.dart';

double _relativeLuminance(Color c) {
  double chan(double v) =>
      v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * chan(c.r) + 0.7152 * chan(c.g) + 0.0722 * chan(c.b);
}

double _contrastRatio(Color a, Color b) {
  final l1 = _relativeLuminance(a);
  final l2 = _relativeLuminance(b);
  return (math.max(l1, l2) + 0.05) / (math.min(l1, l2) + 0.05);
}

class _FakeEmailService extends EmailService {
  _FakeEmailService(super.secrets);

  @override
  bool get isConfigured => true;

  @override
  Future<List<Map<String, dynamic>>> readUnreadEmails({
    int maxResults = 5,
    bool forceRefresh = false,
    bool includeBody = false,
  }) async =>
      [
        {
          'subject': 'Weekly newsletter digest & sale offer',
          'sender': 'promo@example.com',
          'snippet': 'Unsubscribe anytime',
          'date': 'Today',
        },
        {
          'subject': 'Action required: Project invoice deadline',
          'sender': 'billing@example.com',
          'snippet': 'Payment due today',
          'date': 'Today',
        },
      ];
}

class _FakeCalendarService extends CalendarService {
  _FakeCalendarService(super.secrets) : super(skipPlatformInit: true);

  @override
  bool get isConfigured => true;

  @override
  Future<List<Map<String, dynamic>>> getTodayAgenda() async => [
        {
          'title': 'Early standup',
          'start_time': '09:00 AM',
        },
        {
          'title': 'Design review',
          'start_time': '03:30 PM',
        },
      ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('Dark tertiary text meets WCAG AA 4.5:1 contrast against darkCard', () {
    final ratio =
        _contrastRatio(AppColors.darkTextTertiary, AppColors.darkCard);
    expect(ratio, greaterThanOrEqualTo(4.5));
  });

  test('BriefingService prioritizes overdue to-dos, urgent mail, and upcoming events', () async {
    final secrets = SecretStoreService(skipPlatformInit: true);
    final db = LocalDbService(secrets: secrets, inMemoryOnly: true);
    await db.initialize();
    await db.createTodo(title: 'Submit tax form', dueDate: '2026-12-24');
    await db.createTodo(title: 'Buy coffee', dueDate: '2026-12-26', dueTime: '16:00');

    final briefing = await BriefingService(
      db,
      _FakeEmailService(secrets),
      _FakeCalendarService(secrets),
    ).buildTodayBriefing(
      userName: 'Alex',
      nowOverride: DateTime(2026, 12, 26, 11, 30),
    );

    // Overdue item comes first as urgent; urgent email beats newsletter; past 9 AM standup skipped.
    expect(briefing.items.first.title, 'Submit tax form');
    expect(briefing.items.first.priority, 'urgent');
    expect(briefing.speechText, contains('overdue'));
    expect(briefing.speechText, contains('Design review'));
    expect(briefing.speechText, isNot(contains('Early standup')));
    expect(briefing.speechText, contains('Action required: Project invoice deadline'));
    expect(briefing.speechText, isNot(contains('Over to you.')));
    await db.close();
  });

  test('Memory retrieval uses stem + category boosting and preserves honest recency', () async {
    final secrets = SecretStoreService(skipPlatformInit: true);
    final db = LocalDbService(secrets: secrets, inMemoryOnly: true);
    await db.initialize();
    await db.upsertMemory(
      text: 'Has morning gym workouts on weekdays',
      category: 'routine',
      source: 'explicit',
    );
    await db.upsertMemory(
      text: 'Preparing for linear algebra exam next month',
      category: 'goal',
      source: 'explicit',
    );
    await db.upsertMemory(
      text: 'Keeps desk lamp on warm white',
      category: 'fact',
      source: 'explicit',
    );

    final allBefore = await db.listMemoryItems();
    final unrelatedBefore =
        allBefore.firstWhere((m) => m.text.contains('desk lamp')).lastUsedAt;

    await Future<void>.delayed(const Duration(milliseconds: 20));
    final ranked = await db.retrieveRelevantMemories('exams morning routine');
    expect(ranked.first.category, anyOf('routine', 'goal'));
    expect(ranked[1].category, anyOf('routine', 'goal'));

    final allAfter = await db.listMemoryItems();
    final unrelatedAfter =
        allAfter.firstWhere((m) => m.text.contains('desk lamp')).lastUsedAt;
    expect(unrelatedAfter, unrelatedBefore);
    await db.close();
  });

  test('VoiceService cleans symbols, code blocks, and abbreviations naturally', () {
    final cleaned = VoiceService.prepareForSpeech(
      'Check Tasks > To-do & Notes.\n```dart\nprint(1);\n```\nMeet Dr. Rao at 07:00.',
    );
    expect(cleaned, contains('Tasks, then To-do and Notes'));
    expect(cleaned, contains('Code is on screen.'));
    expect(cleaned, contains('seven a.m.'));

    final parts = VoiceService.splitSentences(
      'Meet Dr. Rao at 7 p.m. Release 2.2 is live! Ready?',
    );
    expect(parts.length, 3);
    expect(parts[0], 'Meet Dr. Rao at 7 p.m.');
    expect(parts[1], 'Release 2.2 is live!');
    expect(parts[2], 'Ready?');
  });
}
