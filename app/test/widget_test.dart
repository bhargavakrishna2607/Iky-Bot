import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:device_calendar/device_calendar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';

import 'package:iky_bot/models/chat_message.dart';
import 'package:iky_bot/models/memory_item.dart';
import 'package:iky_bot/models/scheduled_task.dart';
import 'package:iky_bot/providers/chat_provider.dart';
import 'package:iky_bot/providers/settings_provider.dart';
import 'package:iky_bot/providers/task_provider.dart';
import 'package:iky_bot/screens/chat_history_screen.dart';
import 'package:iky_bot/screens/chat_screen.dart';
import 'package:iky_bot/screens/home_screen.dart';
import 'package:iky_bot/screens/main_navigation.dart';
import 'package:iky_bot/screens/memory_screen.dart';
import 'package:iky_bot/screens/onboarding_screen.dart';
import 'package:iky_bot/screens/settings_screen.dart';
import 'package:iky_bot/screens/settings_sub_screens.dart';
import 'package:iky_bot/screens/tasks_screen.dart';
import 'package:iky_bot/services/alarm_audio_service.dart';
import 'package:iky_bot/services/app_updater_service.dart';
import 'package:iky_bot/services/briefing_service.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/diagnostic_log_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/google_auth_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/local_notification_service.dart';
import 'package:iky_bot/services/memory_service.dart';
import 'package:iky_bot/services/safe_logger.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/voice_service.dart';
import 'package:iky_bot/main.dart' show IkyBotApp;
import 'package:iky_bot/theme/app_theme.dart';
import 'package:iky_bot/utils/startup_trace.dart';
import 'package:iky_bot/utils/time_formatter.dart';
import 'package:iky_bot/widgets/chat_bubble.dart';
import 'package:iky_bot/widgets/email_setup_card.dart';
import 'package:iky_bot/widgets/iky_intro_overlay.dart';
import 'package:iky_bot/widgets/pressable.dart';
import 'package:iky_bot/widgets/task_card.dart';
import 'package:iky_bot/widgets/voice_orb_widget.dart';
import 'package:iky_bot/widgets/whats_new_sheet.dart';

class _TestHarness {
  late final SecretStoreService secrets;
  late final LocalDbService db;
  late final GoogleAuthService googleAuth;
  late final EmailService email;
  late final CalendarService calendar;
  late final BriefingService briefing;
  late final VoiceService voice;
  late final LocalNotificationService notifications;
  late final MemoryService memory;
  late final GeminiAgentService agent;
  late final AppUpdaterService updater;
  late final SettingsProvider settings;
  late final TaskProvider tasks;
  late final ChatProvider chat;

  _TestHarness({
    http.Client? httpClient,
    Future<bool> Function(Uri uri)? launchUrlOverride,
    LocalDbService? dbOverride,
  }) {
    TimeFormatter.defaultUse24Hour = false;
    secrets = SecretStoreService(skipPlatformInit: true);
    db = dbOverride ?? LocalDbService(inMemoryOnly: true);
    googleAuth = GoogleAuthService(secrets, skipPlatformInit: true);
    email = EmailService(
      secrets,
      googleAuth: googleAuth,
      httpClient: httpClient,
    );
    calendar = CalendarService(
      secrets,
      httpClient: httpClient,
      skipPlatformInit: true,
    );
    briefing = BriefingService(db, email, calendar);
    voice = VoiceService(
      secrets,
      skipPlatformInit: true,
      httpClient: httpClient,
    );
    notifications = LocalNotificationService(skipPlatformInit: true);
    memory = MemoryService(
      db: db,
      secrets: secrets,
      httpClient: httpClient,
    );
    updater = AppUpdaterService(
      skipPlatformInit: true,
      versionOverride: '2.0.4',
      buildNumberOverride: 208,
      httpClient: httpClient,
      launchUrlOverride: launchUrlOverride,
    );
    agent = GeminiAgentService(
      secrets: secrets,
      db: db,
      email: email,
      calendar: calendar,
      notifications: notifications,
      voice: voice,
      briefing: briefing,
      httpClient: httpClient,
    );
    settings = SettingsProvider(
      secrets: secrets,
      db: db,
      email: email,
      googleAuth: googleAuth,
      calendar: calendar,
      voice: voice,
      notifications: notifications,
      skipPlatformInit: true,
    );
    memory.isLearnEnabled = () => settings.learnFromChats;
    agent.getUserName = () => settings.userName;
    agent.getSpokenName = () => settings.spokenName;
    tasks = TaskProvider(
      db: db,
      localNotifications: notifications,
      briefingService: briefing,
      emailService: email,
      voiceService: voice,
      calendarService: calendar,
      getUserName: () => settings.userName,
      getSpokenName: () => settings.spokenName,
      skipAutoLoad: true,
    );
    chat = ChatProvider(
      db: db,
      agent: agent,
      voiceService: voice,
      taskProvider: tasks,
      memoryService: memory,
      getUserName: () => settings.userName,
      skipPlatformInit: true,
    );
    settings.onProfileNameChanged = chat.refreshGreetingIfApplicable;
  }

  Widget wrap(Widget child,
      {ThemeMode themeMode = ThemeMode.light, double textScale = 1.0}) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: secrets),
        ChangeNotifierProvider.value(value: updater),
        Provider.value(value: agent),
        Provider.value(value: db),
        Provider.value(value: email),
        Provider.value(value: calendar),
        Provider.value(value: briefing),
        Provider.value(value: memory),
        ChangeNotifierProvider.value(value: voice),
        ChangeNotifierProvider.value(value: notifications),
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: tasks),
        ChangeNotifierProvider.value(value: chat),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: themeMode,
        builder: (context, inner) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
          ),
          child: inner ?? const SizedBox.shrink(),
        ),
        home: child,
      ),
    );
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('v2.0.4 Core Services & Bugfixes', () {
    test('SecretStoreService defaults to Alice & strips pasted App Password spaces', () async {
      final store = SecretStoreService(skipPlatformInit: true);
      expect(store.geminiModel, 'gemini-3.1-flash-lite');
      expect(store.defaultVoiceId, SecretStoreService.aliceElevenLabsVoiceId);

      await store.saveLinkedAccounts(
        gmailAddress: 'alex@example.com',
        gmailAppPassword: 'abcd efgh ijkl mnop',
      );
      expect(store.hasGmail, isTrue);
      expect(store.gmailAppPassword, 'abcdefghijklmnop');
      await store.clearGmail();
      expect(store.hasGmail, isFalse);
    });

    test('VoiceService keeps only Alice, Lily, Sarah and defaults to Alice', () async {
      expect(
        VoiceService.curatedVoices.map((v) => v.name).toList(),
        ['Alice', 'Lily', 'Sarah'],
      );

      final cleaned = VoiceService.prepareForSpeech(
        '### Good morning!\n• Revise **DBMS** at 07:00 and meet at 14:30 😊 https://example.com',
      );
      expect(cleaned, isNot(contains('###')));
      expect(cleaned, isNot(contains('**')));
      expect(cleaned, isNot(contains('https://')));
      expect(cleaned, contains('seven a.m.'));
      expect(cleaned, contains('two thirty p.m.'));

      final calledVoices = <String>[];
      final client = MockClient((req) async {
        final segs = req.url.pathSegments;
        calledVoices.add(segs.isNotEmpty ? segs.last : '');
        return http.Response.bytes(List<int>.filled(256, 1), 200);
      });

      final h = _TestHarness(httpClient: client);
      h.secrets.setTestOverrides(elevenLabsKey: 'sk_test');

      expect(h.voice.selectedVoiceId, SecretStoreService.aliceElevenLabsVoiceId);
      await h.voice.speak('Hello Alex. Ready now.', isPreview: true);
      await Future.delayed(const Duration(milliseconds: 80));

      expect(calledVoices.first, SecretStoreService.aliceElevenLabsVoiceId);
    });

    test('Tasks start empty, never re-seed on delete+restart, and purge legacy defaults cleanly', () async {
      final h = _TestHarness();
      await h.db.initialize();
      await h.tasks.loadTasks();

      // Fresh install has ZERO seeded tasks or reminders
      expect(h.tasks.tasks, isEmpty);
      expect(h.tasks.reminders, isEmpty);

      final emptyChat =
          await h.agent.processMessage(userMessage: 'what are my tasks?');
      expect(emptyChat.reply, contains('completely clear'));

      // Add one user task -> shows ONLY it with AM/PM formatting
      final created = await h.tasks.addTask({
        'title': 'Revise DBMS',
        'schedule_type': 'daily',
        'time_of_day': '07:00',
      });
      expect(created, isNotNull);
      expect(h.tasks.tasks.length, 1);
      expect(h.tasks.tasks.first.title, 'Revise DBMS');

      final oneTaskChat =
          await h.agent.processMessage(userMessage: 'what are my tasks?');
      expect(oneTaskChat.reply, contains('Revise DBMS'));
      expect(oneTaskChat.reply, contains('7:00 AM'));
      expect(oneTaskChat.reply, isNot(contains('Drink Water')));

      // Delete all -> simulate restart (initialize twice + reload) -> STAYS empty
      await h.tasks.deleteTask(created!.id);
      await h.db.initialize();
      await h.db.initialize();
      await h.tasks.loadTasks();
      expect(h.tasks.tasks, isEmpty);

      final afterDeleteChat =
          await h.agent.processMessage(userMessage: 'what are my tasks?');
      expect(afterDeleteChat.reply, contains('completely clear'));
      expect(afterDeleteChat.reply, isNot(contains('Revise DBMS')));

      // Verify legacy defaults purge removes old seeded rows without touching user tasks
      final hUpgrade = _TestHarness();
      await hUpgrade.db.createTask(
        title: 'Daily Morning Briefing',
        timeOfDay: '08:30',
      );
      await hUpgrade.db.createTask(
        title: 'User Custom Task',
        timeOfDay: '19:30',
      );
      hUpgrade.db.runLegacyPurgeInMemoryForTest(force: true);
      final remaining = await hUpgrade.db.listTasks();
      expect(remaining.length, 1);
      expect(remaining.first.title, 'User Custom Task');
    });

    test('TimeFormatter formats 12h AM/PM by default and supports 24h toggle', () {
      TimeFormatter.defaultUse24Hour = false;
      expect(TimeFormatter.formatHhMm('08:30'), '8:30 AM');
      expect(TimeFormatter.formatHhMm('14:05'), '2:05 PM');
      expect(TimeFormatter.formatHhMm('00:00'), '12:00 AM');
      expect(TimeFormatter.formatHhMm('14:05', use24Hour: true), '14:05');
    });

    test('GeminiAgentService uses ListModels, separates errors cleanly, and streams SSE', () async {
      await DiagnosticLogService.instance.clear();

      // 1. Offline socket exception produces honest offline message + log
      final offlineClient = MockClient(
        (_) async => throw const SocketException('No route to host'),
      );
      final hOffline = _TestHarness(httpClient: offlineClient);
      hOffline.secrets.setTestOverrides(geminiKey: 'AIzaTestKey');
      final offRes = await hOffline.agent.processMessage(
        userMessage: 'Tell me a quick productivity quote',
      );
      expect(hOffline.agent.lastErrorKind, 'no_internet');
      expect(offRes.reply.toLowerCase(), contains('offline'));
      expect(DiagnosticLogService.instance.entries, isNotEmpty);

      // 2. HTTP 429 error produces rate-limit message (NOT "offline or timed out")
      final rateLimitClient = MockClient((req) async {
        if (req.url.path.endsWith('/models')) {
          return http.Response(
            jsonEncode({
              'models': [
                {
                  'name': 'models/gemini-3.5-flash-lite',
                  'supportedGenerationMethods': ['generateContent'],
                }
              ]
            }),
            200,
          );
        }
        return http.Response('{"error":{"message":"quota"}}', 429);
      });
      final hRate = _TestHarness(httpClient: rateLimitClient);
      hRate.secrets.setTestOverrides(geminiKey: 'AIzaTestKey');
      final rateRes = await hRate.agent.processMessage(
        userMessage: 'Explain indexing briefly',
      );
      expect(hRate.agent.discoveredModel, 'gemini-3.5-flash-lite');
      expect(hRate.agent.lastErrorKind, 'http_429');
      expect(rateRes.reply, contains('free limit is used up'));
      expect(rateRes.reply.toLowerCase(), isNot(contains('timed out')));

      // 3. Streaming SSE preserves thoughtSignature & auto-omits thinkingConfig on gemini-3.5
      String? capturedBody;
      final sseClient = MockClient.streaming((req, bodyStream) async {
        if (req.url.path.endsWith('/models')) {
          final bytes = utf8.encode(jsonEncode({
            'models': [
              {
                'name': 'models/gemini-3.5-flash-lite',
                'supportedGenerationMethods': ['generateContent'],
              }
            ]
          }));
          return http.StreamedResponse(Stream.value(bytes), 200);
        }
        capturedBody = await bodyStream.bytesToString();
        final sse = 'data: ${jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {'text': 'All good, '}
                    ]
                  }
                }
              ]
            })}\n\n'
            'data: ${jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {'text': 'ready.'}
                    ]
                  }
                }
              ]
            })}\n\n';
        return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
      });

      final hStream = _TestHarness(httpClient: sseClient);
      hStream.secrets.setTestOverrides(geminiKey: 'AIzaMockKey');
      final tokens = <String>[];
      await for (final ev in hStream.agent.streamMessage(
        userMessage: 'Say hello to Alex',
        history: [
          ChatMessage(
            id: 'old1',
            text: '**Scheduled**\n- **Drink Water & Desk Stretch**',
            isUser: false,
            timestamp: DateTime.now(),
          ),
        ],
      )) {
        if (ev.tokenDelta != null) tokens.add(ev.tokenDelta!);
      }
      expect(tokens.join(), 'All good, ready.');
      expect(capturedBody, isNotNull);
      expect(capturedBody!, isNot(contains('Drink Water & Desk Stretch')));
      final decoded = jsonDecode(capturedBody!) as Map<String, dynamic>;
      expect(decoded['generationConfig']?['thinkingConfig'], isNull);
    });
  });

  group('v2.0.2 UI, AM/PM, Google Sign-In & Hidden Log', () {
    testWidgets('HomeScreen shows single clean Quick Actions block and optional briefing prompt',
        (tester) async {
      final h = _TestHarness();
      await tester.pumpWidget(h.wrap(const HomeScreen(), themeMode: ThemeMode.dark));
      await tester.pump(const Duration(milliseconds: 450));

      expect(find.text('Quick Actions'), findsOneWidget);
      expect(find.text('Check emails'), findsOneWidget);
      expect(find.text("Today's plan"), findsOneWidget);
      expect(find.text('New task'), findsOneWidget);
      expect(find.text('My routines'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Add a daily briefing'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Add a daily briefing'), findsOneWidget);
      expect(find.textContaining('SQLite'), findsNothing);
    });

    testWidgets('TasksScreen empty state offers Add a daily briefing and TaskCard displays AM/PM',
        (tester) async {
      final h = _TestHarness();
      await tester.pumpWidget(h.wrap(const TasksScreen()));
      await tester.pump(const Duration(milliseconds: 450));

      expect(find.text('No to-dos yet'), findsOneWidget);
      await tester.tap(find.text('Routines'));
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('Nothing queued here'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Add a daily briefing'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Add a daily briefing'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));

      await tester.pumpWidget(h.wrap(
        Scaffold(
          body: TaskCard(
            task: ScheduledTask(
              id: 't1',
              title: 'Evening Gym',
              description: 'Leg day',
              triggerType: 'time',
              scheduleType: 'daily',
              timeOfDay: '19:30',
              isActive: true,
            ),
          ),
        ),
      ));
      await tester.pump();
      expect(find.text('Daily • 7:30 PM'), findsOneWidget);
    });

    testWidgets('Onboarding name guard & Google Sign-In flow & Settings 7-tap hidden diagnostic log',
        (tester) async {
      final h = _TestHarness();
      await tester.pumpWidget(h.wrap(const OnboardingScreen()));
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.text('Meet Iky'), findsOneWidget);

      // Step 2: Name starts EMPTY, Skip hidden, Continue disabled until valid name entered
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('What should I call you?'), findsOneWidget);
      expect(find.text('Skip'), findsNothing);
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('What should I call you?'), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'Alex');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Connect your AI'), findsOneWidget);
      expect(find.text('Open Google AI Studio'), findsOneWidget);

      // Open Settings hub & verify Voice, Appearance, Updates & About + 7-tap hidden log
      DiagnosticLogService.instance.log('Chat', 'Sample hidden diagnostic');
      await tester.pumpWidget(h.wrap(const SettingsScreen()));
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tap(find.text('Voice & speech'));
      await tester.pumpAndSettle();
      expect(find.text('Alice'), findsOneWidget);
      expect(find.text('Lily'), findsOneWidget);
      expect(find.text('Sarah'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Appearance'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Appearance'));
      await tester.pumpAndSettle();
      expect(find.text('24-hour time'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Updates & About'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Updates & About'));
      await tester.pumpAndSettle();

      expect(find.text('v2.0.4 (208)'), findsOneWidget);
      expect(find.text('Check for updates'), findsOneWidget);
      expect(find.text('Diagnostic & Task Audit'), findsNothing);

      await tester.scrollUntilVisible(
        find.text('v2.0.4 (208)'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      for (int i = 0; i < 7; i++) {
        await tester.tap(find.text('v2.0.4 (208)'));
      }
      await tester.pumpAndSettle();
      expect(find.text('Diagnostic & Task Audit'), findsOneWidget);
      expect(find.text('Clear log'), findsOneWidget);
      expect(find.text('Task History'), findsOneWidget);
    });

    testWidgets('ChatScreen, ChatBubble, Pressable & VoiceOrbWidget render cleanly',
        (tester) async {
      final h = _TestHarness();
      await tester.pumpWidget(h.wrap(
        Scaffold(
          body: ChatBubble(
            message: ChatMessage(
              id: 'm1',
              text: '### Today\n- **Focus** block',
              isUser: false,
              timestamp: DateTime(2026, 12, 6, 14, 15),
              toolCalls: const ['list_tasks'],
            ),
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(MarkdownBody), findsOneWidget);
      expect(find.text('2:15 PM'), findsOneWidget);
      expect(find.text('list_tasks'), findsNothing);

      await tester.pumpWidget(h.wrap(const ChatScreen()));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Iky'), findsOneWidget);
      expect(find.text('Online'), findsOneWidget);

      bool tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                Pressable(
                  onTap: () => tapped = true,
                  child: const Padding(
                    padding: EdgeInsets.all(14),
                    child: Text('Tap Target'),
                  ),
                ),
                const VoiceOrbWidget(isListening: false, isSpeaking: true),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Tap Target'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(tapped, isTrue);
      expect(find.text('Iky is speaking...'), findsOneWidget);
    });
  });

  group('v2.0.3 Name Editor, Email HTTP 400 Fix, Audit & Updater', () {
    test('Name validation enforces 1..24 Unicode letters/spaces/hyphens/apostrophes', () {
      expect(SettingsProvider.validateName(''), isNotNull);
      expect(SettingsProvider.validateName('   '), isNotNull);
      expect(SettingsProvider.validateName('Sakuta12'), isNotNull);
      expect(SettingsProvider.validateName('Alex!'), isNotNull);
      expect(SettingsProvider.validateName('A' * 25), isNotNull);

      expect(SettingsProvider.validateName('Sakuta'), isNull);
      expect(SettingsProvider.validateName('Jean-Luc'), isNull);
      expect(SettingsProvider.validateName("O'Connor"), isNull);
      expect(SettingsProvider.validateName('さくら'), isNull);
    });

    test('Profile rename & pronunciation invalidates TTS cache and updates speech/chat live', () async {
      final spokenTexts = <String>[];
      final ttsClient = MockClient((req) async {
        if (req.url.path.contains('/text-to-speech/')) {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          spokenTexts.add((body['text'] ?? '').toString());
          return http.Response.bytes(List<int>.filled(128, 2), 200);
        }
        return http.Response('{}', 200);
      });

      final h = _TestHarness(httpClient: ttsClient);
      h.secrets.setTestOverrides(elevenLabsKey: 'sk_test');
      await h.settings.setProfileName(name: 'OldName');
      expect(h.settings.userName, 'OldName');

      await h.settings.setProfileName(
        name: 'Sakuta',
        pronunciation: 'Sah-koo-tah',
      );
      expect(h.settings.userName, 'Sakuta');
      expect(h.settings.spokenName, 'Sah-koo-tah');
      expect(h.chat.messages.first.text, contains('Sakuta'));
      expect(h.chat.messages.first.text, isNot(contains('OldName')));

      final b = await h.briefing.buildTodayBriefing(
        userName: h.settings.userName,
        spokenName: h.settings.spokenName,
      );
      expect(b.speechText, contains('Sah-koo-tah'));
      expect(b.speechText, isNot(contains('OldName')));

      await h.voice.speak(
        "Hello ${h.settings.spokenName}, I'm Iky.",
        isPreview: true,
      );
      await Future.delayed(const Duration(milliseconds: 80));
      expect(spokenTexts, isNotEmpty);
      expect(spokenTexts.last, contains('Sah-koo-tah'));
      expect(h.voice.lastSynthesizedText, contains('Sah-koo-tah'));
    });

    test('GeminiAgentService preserves thoughtSignature & functionCall.id on email tool calls (HTTP 400 fix)', () async {
      int stepCall = 0;
      Map<String, dynamic>? secondStepPayload;
      final client = MockClient.streaming((req, bodyStream) async {
        if (req.url.path.endsWith('/models')) {
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({
              'models': [
                {
                  'name': 'models/gemini-2.5-flash',
                  'supportedGenerationMethods': ['generateContent'],
                }
              ]
            }))),
            200,
          );
        }
        stepCall++;
        final bodyStr = await bodyStream.bytesToString();
        if (stepCall == 1) {
          final sse = 'data: ${jsonEncode({
                'candidates': [
                  {
                    'content': {
                      'parts': [
                        {
                          'functionCall': {
                            'id': 'call_email_1',
                            'name': 'read_unread_emails',
                            'args': {'max_results': 5}
                          },
                          'thoughtSignature': 'sig_abc_123'
                        }
                      ]
                    }
                  }
                ]
              })}\n\n';
          return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
        }
        secondStepPayload = jsonDecode(bodyStr) as Map<String, dynamic>;
        // Simulate real Gemini rejecting if thoughtSignature was stripped
        final contents = secondStepPayload!['contents'] as List;
        final modelTurn = contents[contents.length - 2] as Map<String, dynamic>;
        final modelPart = (modelTurn['parts'] as List).first as Map<String, dynamic>;
        if (modelPart['thoughtSignature'] != 'sig_abc_123') {
          return http.StreamedResponse(
            Stream.value(utf8.encode('{"error":"missing thought_signature"}')),
            400,
          );
        }
        final sse = 'data: ${jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {'text': 'Your inbox is clear.'}
                    ]
                  }
                }
              ]
            })}\n\n';
        return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
      });

      final h = _TestHarness(httpClient: client);
      h.secrets.setTestOverrides(geminiKey: 'AIzaTestKey');
      await h.secrets.saveGoogleAccount(
        email: 'test@example.com',
        accessToken: 'tok',
      );
      final res = await h.agent.processMessage(
        userMessage: 'Summarize my unread emails',
      );
      expect(res.reply, contains('inbox is clear'));
      expect(secondStepPayload, isNotNull);
    });

    test('One-time tasks move to Completed instead of disappearing & task audit logs every mutation', () async {
      final h = _TestHarness();
      await h.db.initialize();
      final t = await h.db.createTask(
        title: 'Call dentist',
        scheduleType: 'one_off',
        timeOfDay: '15:00',
        caller: 'test.create',
      );
      await h.db.markTaskCompleted(
        t.id,
        caller: 'test.fire',
        reason: 'One-time reminder fired',
      );

      await h.tasks.loadTasks();
      expect(h.tasks.tasks.where((x) => x.id == t.id).length, 1);
      expect(h.tasks.tasks.first.isCompleted, isTrue);

      h.tasks.setFilter('completed');
      expect(h.tasks.tasks.map((x) => x.title), contains('Call dentist'));

      h.tasks.setFilter('active');
      expect(h.tasks.tasks, isEmpty);

      final logs = await h.db.listTaskAuditLogs();
      expect(logs.any((l) => l['action'] == 'create' && l['caller'] == 'test.create'), isTrue);
      expect(logs.any((l) => l['action'] == 'complete' && l['caller'] == 'test.fire'), isTrue);
    });

    test('AppUpdaterService opens GitHub releases page cleanly', () async {
      expect(AppUpdaterService.normalizeVersion('v2.0.4+204'), '2.0.4');
      expect(
        AppUpdaterService.releasesPageUrl,
        'https://github.com/bhargavakrishna2607/Iky-Bot/releases/latest',
      );

      Uri? launched;
      final h = _TestHarness(
        launchUrlOverride: (uri) async {
          launched = uri;
          return true;
        },
      );
      final ok = await h.updater.openReleasesPage();
      expect(ok, isTrue);
      expect(
        launched.toString(),
        'https://github.com/bhargavakrishna2607/Iky-Bot/releases/latest',
      );
    });

    testWidgets('Settings Profile Edit sheet validates 1..24 chars & saves name with confirmation',
        (tester) async {
      final h = _TestHarness();
      await tester.pumpWidget(h.wrap(const SettingsScreen()));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Profile'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      expect(find.text('Edit Profile'), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'Sakuta12');
      await tester.pumpAndSettle();
      expect(find.textContaining('letters, spaces'), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'Sakuta');
      await tester.enterText(find.byType(TextField).last, 'Sah-koo-tah');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(h.settings.userName, 'Sakuta');
      expect(h.settings.userPronunciation, 'Sah-koo-tah');
      expect(find.text("Done - I'll call you Sakuta"), findsOneWidget);
    });

    testWidgets('Reminder message format, chat line, actions, and About releases button', (tester) async {
      expect(
        buildReminderNotificationBody(
          taskTitle: 'Math',
          note: 'WORK DONE ??',
          userName: 'Sakuta',
        ),
        "WORK DONE ?? — it's time, Sakuta.",
      );
      expect(
        buildReminderChatLine(taskTitle: 'Math', note: 'WORK DONE ??'),
        'Reminder: Math - WORK DONE ??',
      );
      expect(
        reminderNotificationActions().map((a) => a.title).toList(),
        ['Done', 'Snooze 10 min'],
      );

      Uri? openedUri;
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/releases/latest')) {
          return http.Response(
            jsonEncode({
              'tag_name': 'v2.0.4',
              'body': 'Initial public release',
              'html_url':
                  'https://github.com/bhargavakrishna2607/Iky-Bot/releases/latest',
              'assets': [],
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });
      final h = _TestHarness(
        httpClient: client,
        launchUrlOverride: (uri) async {
          openedUri = uri;
          return true;
        },
      );
      await tester.pumpWidget(h.wrap(const SettingsScreen()));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Updates & About'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Updates & About'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Check for updates'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Check for updates'));
      await tester.pumpAndSettle();
      expect(
        find.text("You're on the latest version (v2.0.4)."),
        findsOneWidget,
      );
      expect(openedUri, isNull);

      final convId = await h.db.appendSystemChatMessage(
        text: 'Reminder: Math - WORK DONE ??',
      );
      final msgs = await h.db.getConversationMessages(convId);
      expect(msgs.any((m) => m.text == 'Reminder: Math - WORK DONE ??'), isTrue);
    });

    testWidgets('Screens render cleanly without overflow at 1.35x accessibility text scale',
        (tester) async {
      final h = _TestHarness();
      await tester.pumpWidget(h.wrap(const HomeScreen(), textScale: 1.35));
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.text('Quick Actions'), findsOneWidget);

      await tester.pumpWidget(h.wrap(const TasksScreen(), textScale: 1.35));
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.text('Tasks & Routines'), findsOneWidget);

      await tester.pumpWidget(h.wrap(const SettingsScreen(), textScale: 1.35));
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.text('Settings'), findsWidgets);
    });
  });

  group('v2.0.5 Security Hardening', () {
    test('SafeLogger redacts API keys, tokens, passwords, and emails cleanly', () {
      const fakeGemini = 'AIzaSyFakeTest' '1234567890GhIjKlMnOpQrStUv';
      const fakeEleven = 'sk_1234567890abcdef' '1234567890abcdef';
      const sample =
          'key=$fakeGemini '
          'tts=$fakeEleven '
          'auth=Bearer ya29.testtokenvalue1234 '
          'mail=user.test@gmail.com password=supersecret';
      final redacted = SafeLogger.redact(sample);
      expect(redacted.contains('AIza'), isFalse);
      expect(redacted.contains('sk_1234'), isFalse);
      expect(redacted.contains('ya29.'), isFalse);
      expect(redacted.contains('user.test@gmail.com'), isFalse);
      expect(redacted.contains('supersecret'), isFalse);
      expect(redacted, contains('[REDACTED_KEY]'));
      expect(redacted, contains('[REDACTED_TOKEN]'));
      expect(redacted, contains('[REDACTED_EMAIL]'));
    });

    test('App Lock locks only after 30s in background and Delete all my data resets state',
        () async {
      final h = _TestHarness();
      await h.settings.completeOnboarding(name: 'Sakuta');
      await h.settings.toggleAppLock(true);
      expect(h.settings.hideRecentsPreview, isTrue);

      final t0 = DateTime(2026, 12, 8, 12, 0, 0);
      h.settings.markAppBackgrounded(nowOverride: t0);
      h.settings.onAppResumed(nowOverride: t0.add(const Duration(seconds: 15)));
      expect(h.settings.isAppLocked, isFalse);

      h.settings.markAppBackgrounded(nowOverride: t0);
      h.settings.onAppResumed(nowOverride: t0.add(const Duration(seconds: 31)));
      expect(h.settings.isAppLocked, isTrue);

      await h.db.createTask(
        title: 'Water plants',
        description: 'Daily',
        triggerType: 'time',
        scheduleType: 'daily',
      );
      await h.db.markEmailProcessed('msg_1', sender: 'a@b.com', subject: 'Hi');
      expect(await h.db.isEmailProcessed('msg_1'), isTrue);

      await h.settings.deleteAllUserData(onAfterReset: h.chat.resetAfterDataWipe);
      expect(h.settings.onboardingDone, isFalse);
      expect(h.settings.userName, isEmpty);
      expect(h.settings.appLockEnabled, isFalse);
      expect(h.settings.hideRecentsPreview, isFalse);
      expect(await h.db.listTasks(), isEmpty);
      expect(await h.db.isEmailProcessed('msg_1'), isFalse);
    });

    testWidgets('Settings Privacy shows Hide Recents, What Iky shares, and Delete all my data',
        (tester) async {
      final h = _TestHarness();
      await tester.pumpWidget(h.wrap(const SettingsScreen()));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Privacy & Data'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Privacy & Data'));
      await tester.pumpAndSettle();

      expect(find.text('Hide content in recent apps'), findsOneWidget);
      expect(find.text('What Iky shares'), findsOneWidget);
      expect(find.text('Delete all my data'), findsOneWidget);

      await tester.ensureVisible(find.text('What Iky shares'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('What Iky shares'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Google Gemini'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Feedback reports are sent only when you tap Send'),
        findsOneWidget,
      );
      expect(
        find.textContaining('No analytics, and no ads.'),
        findsOneWidget,
      );
    });

    test('Direct mode sends X-Android-Package & X-Android-Cert headers on Gemini calls',
        () async {
      final seenHeaders = <Map<String, String>>[];
      final client = MockClient((req) async {
        seenHeaders.add(Map<String, String>.from(req.headers));
        if (req.url.path.endsWith('/models')) {
          return http.Response(
            jsonEncode({
              'models': [
                {
                  'name': 'models/gemini-3.1-flash-lite',
                  'supportedGenerationMethods': ['generateContent'],
                }
              ],
            }),
            200,
          );
        }
        return http.Response(
          'data: ${jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': 'Direct OK'}
                  ]
                }
              }
            ]
          })}\n\ndata: [DONE]\n',
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      });

      final h = _TestHarness(httpClient: client);
      h.secrets.setTestOverrides(geminiKey: 'TEST_GEMINI_DIRECT');
      final res = await h.agent.processMessage(userMessage: 'Hello');
      expect(res.reply, 'Direct OK');
      expect(seenHeaders.length, greaterThanOrEqualTo(2));
      for (final hdr in seenHeaders) {
        expect(hdr['x-goog-api-key'], 'TEST_GEMINI_DIRECT');
        expect(hdr['X-Android-Package'], 'com.bhargava.iky');
        expect(
          hdr['X-Android-Cert'],
          '548E395509EC2D1AD68969038AEBE66DF53FFF5D',
        );
      }
    });

    test('Proxy mode calls PROXY_URL with Bearer token and requires no vendor keys',
        () async {
      final seenRequests = <http.BaseRequest>[];
      final client = MockClient((req) async {
        seenRequests.add(req);
        if (req.url.path == '/gemini/models') {
          expect(req.headers['Authorization'], 'Bearer test-proxy-tok');
          expect(req.headers.containsKey('x-goog-api-key'), isFalse);
          return http.Response(
            jsonEncode({
              'models': [
                {
                  'name': 'models/gemini-3.1-flash-lite',
                  'supportedGenerationMethods': ['generateContent'],
                }
              ],
            }),
            200,
          );
        }
        if (req.url.path == '/gemini') {
          expect(req.headers['Authorization'], 'Bearer test-proxy-tok');
          expect(req.headers.containsKey('x-goog-api-key'), isFalse);
          return http.Response(
            'data: ${jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {'text': 'Proxy stream OK'}
                    ]
                  }
                }
              ]
            })}\n\ndata: [DONE]\n',
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }
        if (req.url.path == '/tts') {
          expect(req.headers['Authorization'], 'Bearer test-proxy-tok');
          expect(req.headers.containsKey('xi-api-key'), isFalse);
          return http.Response.bytes(List<int>.filled(256, 7), 200);
        }
        return http.Response('not found', 404);
      });

      final h = _TestHarness(httpClient: client);
      h.secrets.setTestOverrides(
        geminiKey: '',
        elevenLabsKey: '',
        proxyUrl: 'https://iky-proxy.example.workers.dev',
        proxyToken: 'test-proxy-tok',
      );
      expect(h.secrets.hasProxy, isTrue);
      expect(h.secrets.hasGemini, isTrue);
      expect(h.secrets.hasElevenLabs, isTrue);

      final chatRes = await h.agent.processMessage(userMessage: 'Hi');
      expect(chatRes.reply, 'Proxy stream OK');

      await h.voice.precacheAudio('Hello there');
      expect(h.voice.lastHttpStatus, 200);
      expect(
        seenRequests.map((r) => r.url.toString()),
        containsAll([
          'https://iky-proxy.example.workers.dev/gemini/models',
          'https://iky-proxy.example.workers.dev/gemini',
          'https://iky-proxy.example.workers.dev/tts',
        ]),
      );
    });
  });

  group('Phase 1 - Keys Out of the Build', () {
    testWidgets('Public build compiles with zero key defines and reads keys from secure storage across isolates',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final store = SecretStoreService();
      await store.initialize();
      expect(store.hasCompiledKeyDefines, isFalse);
      expect(store.hasGoogleClientIdDefine, isFalse);
      expect(await store.readSecret(SecretKeyType.geminiApiKey), isEmpty);
      expect(await store.readSecret(SecretKeyType.elevenLabsApiKey), isEmpty);

      await store.saveGeminiApiKey('  "AIzaTestKey1234567890" \n');
      await store.saveElevenLabsApiKey(" 'sk_testKey1234567890' ");
      expect(store.maskedGeminiKey, 'AIza••••7890');
      expect(store.maskedElevenLabsKey, 'sk_t••••7890');

      // Fresh isolate instance (like Alarm / WorkManager) reads stored keys async
      final alarmIsolateStore = SecretStoreService();
      expect(
        await AlarmAudioService.readKeyInAlarmIsolate(
          SecretKeyType.geminiApiKey,
          secrets: alarmIsolateStore,
        ),
        'AIzaTestKey1234567890',
      );
      expect(
        await AlarmAudioService.readKeyInAlarmIsolate(
          SecretKeyType.elevenLabsApiKey,
          secrets: alarmIsolateStore,
        ),
        'sk_testKey1234567890',
      );
    });
  });

  group('Phase 2 - Onboarding: Connect Gemini', () {
    testWidgets('verifyAndSaveApiKey maps all error states and saves trimmed key via header only',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});

      String mode = '200';
      Uri? seenUri;
      Map<String, String>? seenHeaders;
      final client = MockClient((req) async {
        seenUri = req.url;
        seenHeaders = req.headers;
        if (mode == '200') {
          return http.Response(
            jsonEncode({
              'models': [
                {
                  'name': 'models/gemini-3.5-flash-lite',
                  'supportedGenerationMethods': ['generateContent'],
                }
              ],
            }),
            200,
          );
        }
        if (mode == '401') return http.Response('{"error":"API_KEY_INVALID"}', 401);
        if (mode == '403') return http.Response('{"error":"PERMISSION_DENIED"}', 403);
        if (mode == '429') return http.Response('{"error":"RESOURCE_EXHAUSTED"}', 429);
        if (mode == 'offline') throw const SocketException('No route');
        if (mode == 'timeout') throw TimeoutException('Timed out');
        return http.Response('error', 500);
      });

      final h = _TestHarness(httpClient: client);
      await h.secrets.initialize();

      mode = '401';
      var res = await h.agent.verifyAndSaveApiKey('AIzaBadKey');
      expect(res.ok, isFalse);
      expect(res.kind, 'invalid');

      mode = '403';
      res = await h.agent.verifyAndSaveApiKey('AQ.PermDenied');
      expect(res.ok, isFalse);
      expect(res.kind, 'permission');

      mode = '429';
      res = await h.agent.verifyAndSaveApiKey('AIzaQuota');
      expect(res.ok, isFalse);
      expect(res.kind, 'quota');

      mode = 'offline';
      res = await h.agent.verifyAndSaveApiKey('AIzaOffline');
      expect(res.ok, isFalse);
      expect(res.kind, 'offline');

      mode = 'timeout';
      res = await h.agent.verifyAndSaveApiKey('AIzaTimeout');
      expect(res.ok, isFalse);
      expect(res.kind, 'timeout');

      mode = '200';
      res = await h.agent.verifyAndSaveApiKey('  "AQ.ValidGeminiKey12345" \n');
      expect(res.ok, isTrue);
      expect(res.message, 'Connected');
      expect(res.model, 'gemini-3.5-flash-lite');
      expect(seenUri?.queryParameters.containsKey('key'), isFalse);
      expect(seenHeaders?['x-goog-api-key'], 'AQ.ValidGeminiKey12345');
      expect(await h.secrets.readSecret(SecretKeyType.geminiApiKey), 'AQ.ValidGeminiKey12345');
      expect(h.secrets.geminiModel, 'gemini-3.5-flash-lite');
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('Onboarding Connect AI blocks Continue until Verify succeeds and warns softly on unusual prefix',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/models')) {
          return http.Response(
            jsonEncode({
              'models': [
                {
                  'name': 'models/gemini-3.1-flash-lite',
                  'supportedGenerationMethods': ['generateContent'],
                }
              ],
            }),
            200,
          );
        }
        return http.Response('{}', 200);
      });

      final h = _TestHarness(httpClient: client);
      await h.secrets.initialize();
      await tester.pumpWidget(h.wrap(const OnboardingScreen()));
      await tester.pump(const Duration(milliseconds: 450));

      // Step 0 -> Step 1
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'Alex');
      await tester.pumpAndSettle();

      // Step 1 -> Step 2 (Connect your AI)
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Connect your AI'), findsOneWidget);
      expect(find.text('Skip'), findsNothing);
      expect(
        find.text(
          'Your key stays on this phone. Requests go straight from your phone to Google.',
        ),
        findsOneWidget,
      );

      // Tapping Continue before verifying stays on Connect your AI
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Connect your AI'), findsOneWidget);

      // Enter unusual format -> gentle warning shown, Verify still allowed
      await tester.enterText(find.byType(TextField).first, 'custom_prefix_key_999');
      await tester.pumpAndSettle();
      expect(find.textContaining('usually start with AIza or AQ.'), findsOneWidget);

      // Verify succeeds -> unlocks Continue -> advances to Calendar
      await tester.tap(find.text('Verify'));
      await tester.pumpAndSettle();
      expect(find.text('Connected'), findsOneWidget);

      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('See your day at a glance'), findsOneWidget);
    });
  });

  group('Phase 3 - Optional ElevenLabs Voice Key', () {
    testWidgets('VoiceService.verifyAndSaveApiKey maps 401/402/403/429/offline/timeout and unlocks Alice/Lily/Sarah on 200',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});

      String mode = '200';
      int requestCount = 0;
      Uri? seenUri;
      Map<String, dynamic>? seenBody;
      final client = MockClient((req) async {
        requestCount++;
        seenUri = req.url;
        seenBody = jsonDecode(req.body) as Map<String, dynamic>;
        if (mode == '200') {
          return http.Response.bytes(List<int>.filled(64, 1), 200);
        }
        if (mode == '401') return http.Response('unauthorized', 401);
        if (mode == '402') return http.Response('payment', 402);
        if (mode == '403') return http.Response('forbidden', 403);
        if (mode == '429') return http.Response('quota', 429);
        if (mode == 'offline') throw const SocketException('No route');
        if (mode == 'timeout') throw TimeoutException('Timed out');
        return http.Response('error', 500);
      });

      final h = _TestHarness(httpClient: client);
      await h.secrets.initialize();
      expect(h.voice.hasVoiceKey, isFalse);

      // Without a key, regular speak returns quietly with zero network traffic
      await h.voice.speak('Text only check');
      expect(requestCount, 0);

      for (final entry in {
        '401': 'invalid',
        '402': 'payment',
        '403': 'permission',
        '429': 'quota',
        'offline': 'offline',
        'timeout': 'timeout',
      }.entries) {
        mode = entry.key;
        final res = await h.voice.verifyAndSaveApiKey('sk_bad_key');
        expect(res.ok, isFalse);
        expect(res.kind, entry.value);
      }

      mode = '200';
      final okRes = await h.voice.verifyAndSaveApiKey('  "sk_good_key_123456"  ');
      expect(okRes.ok, isTrue);
      expect(h.voice.hasVoiceKey, isTrue);
      expect(seenUri?.toString(),
          contains('output_format=mp3_22050_32'));
      expect(seenUri?.toString(),
          contains(VoiceService.aliceVoiceId));
      expect(seenBody?['text'], 'Hi');
      expect(await h.secrets.readSecret(SecretKeyType.elevenLabsApiKey),
          'sk_good_key_123456');

      await tester.pumpWidget(h.wrap(const SettingsScreen()));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Voice & speech'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.lock_outline_rounded), findsNothing);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('Settings keeps Alice/Lily/Sarah unlocked with Needs key chip and opens inline setup sheet when tapped',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final List<String> spokeUris = [];
      final client = MockClient((req) async {
        spokeUris.add(req.url.toString());
        return http.Response.bytes([1, 2, 3, 4], 200);
      });
      final h = _TestHarness(httpClient: client);
      await h.secrets.initialize();
      await h.settings.setUserName('Alex');
      expect(h.voice.hasVoiceKey, isFalse);

      await tester.pumpWidget(h.wrap(const SettingsScreen()));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('Voice & speech'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.lock_outline_rounded), findsNothing);
      expect(find.text('Add a voice key to hear Iky'), findsNothing);

      await tester.scrollUntilVisible(find.text('Sarah'), 200);
      await tester.pumpAndSettle();
      expect(find.text('Needs key'), findsOneWidget);
      expect(find.text('Alice'), findsOneWidget);
      expect(find.text('Lily'), findsOneWidget);
      expect(find.text('Sarah'), findsOneWidget);

      await tester.ensureVisible(find.text('Lily'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Lily'));
      await tester.pumpAndSettle();
      expect(h.voice.selectedVoiceId, VoiceService.lilyVoiceId);
      expect(find.text('To hear Iky, add your free ElevenLabs key'), findsOneWidget);

      await tester.ensureVisible(find.text('Skip (text-only mode)'));
      await tester.tap(find.text('Skip (text-only mode)'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Sarah'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sarah'));
      await tester.pumpAndSettle();
      expect(h.voice.selectedVoiceId, VoiceService.sarahVoiceId);
      expect(find.text('To hear Iky, add your free ElevenLabs key'), findsOneWidget);

      // Entering & verifying key inside inline sheet unlocks & plays immediately
      await tester.enterText(
        find.widgetWithText(TextField, 'ElevenLabs API key'),
        'sk_inline_verify_9999',
      );
      await tester.ensureVisible(find.text('Verify'));
      await tester.tap(find.text('Verify'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 300));
      expect(h.voice.hasVoiceKey, isTrue);
      expect(spokeUris.any((u) => u.contains(VoiceService.sarahVoiceId)), isTrue);
      await tester.pump(const Duration(seconds: 1));
    });
  });

  group('Phase 4 - Email Without Google Sign-In', () {
    testWidgets('EmailService maps all IMAP verification errors and supports custom host/port/SSL',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final secrets = SecretStoreService();
      await secrets.initialize();

      String? failWith;
      String? seenHost;
      int? seenPort;
      bool? seenSsl;
      String? seenPwd;
      final email = EmailService(
        secrets,
        imapProbeOverride: ({
          required host,
          required port,
          required useSsl,
          required username,
          required password,
        }) async {
          seenHost = host;
          seenPort = port;
          seenSsl = useSsl;
          seenPwd = password;
          if (failWith != null) throw Exception(failWith);
          return 12;
        },
      );

      failWith = 'AuthenticationFailedException: Invalid credentials';
      var r = await email.verifyCredentials(
        address: 'user@gmail.com',
        appPassword: 'abcd efgh ijkl mnop',
      );
      expect(r['ok'], isFalse);
      expect(r['kind'], 'wrong_password');

      failWith = 'Application-specific password required';
      r = await email.verifyCredentials(
        address: 'user@gmail.com',
        appPassword: 'abcd efgh ijkl mnop',
      );
      expect(r['kind'], 'two_step_off');

      failWith = 'IMAP access is disabled for your account';
      r = await email.verifyCredentials(
        address: 'user@gmail.com',
        appPassword: 'abcd efgh ijkl mnop',
      );
      expect(r['kind'], 'imap_disabled');
      expect(r['showGmailImapHelp'], isTrue);

      failWith = 'Workspace admin policy blocked app passwords';
      r = await email.verifyCredentials(
        address: 'user@gmail.com',
        appPassword: 'abcd efgh ijkl mnop',
      );
      expect(r['kind'], 'account_blocked');

      failWith = null;
      r = await email.verifyCredentials(
        address: 'alex@fastmail.com',
        appPassword: 'custom-secret',
        host: 'imap.fastmail.com',
        port: 993,
        useSsl: true,
      );
      expect(r['ok'], isTrue);
      expect(seenHost, 'imap.fastmail.com');
      expect(seenPort, 993);
      expect(seenSsl, isTrue);
      expect(seenPwd, 'custom-secret');
    });

    testWidgets('Public build hides Google Sign-In/Calendar buttons and Chat offers Connect Email when unlinked',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final h = _TestHarness();
      await h.secrets.initialize();
      h.secrets.setTestOverrides(geminiKey: 'AIzaTestKey');

      final emailAsk =
          await h.agent.processMessage(userMessage: 'Check my unread emails');
      expect(emailAsk.reply, contains("Email isn't connected yet"));
      expect(emailAsk.actionType, 'open_email_setup');
      expect(emailAsk.actionLabel, 'Connect Email');

      await tester.pumpWidget(h.wrap(
        const Scaffold(
          body: SingleChildScrollView(
            padding: EdgeInsets.all(16),
            child: EmailSetupCard(),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Continue with Google'), findsNothing);
      expect(find.text('Turn on 2-Step Verification'), findsOneWidget);
      expect(find.text('Create an App Password'), findsOneWidget);
      expect(find.text('Other email provider'), findsOneWidget);

      await tester.pumpWidget(h.wrap(const SettingsScreen()));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('Connections'));
      await tester.pumpAndSettle();
      expect(find.text('Use my Google Calendar'), findsNothing);
    });

    test('Sending email keeps confirmation card when email is connected',
        () async {
      final client = MockClient.streaming((req, bodyStream) async {
        if (req.url.path.endsWith('/models')) {
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({
              'models': [
                {
                  'name': 'models/gemini-3.1-flash-lite',
                  'supportedGenerationMethods': ['generateContent'],
                }
              ],
            }))),
            200,
          );
        }
        final sse = 'data: ${jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {
                        'functionCall': {
                          'id': 'call_send_1',
                          'name': 'send_email',
                          'args': {
                            'to': 'friend@example.com',
                            'subject': 'Hello',
                            'body': 'Hi there!'
                          }
                        }
                      }
                    ]
                  }
                }
              ]
            })}\n\n';
        return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
      });

      final h = _TestHarness(httpClient: client);
      await h.secrets.initialize();
      h.secrets.setTestOverrides(geminiKey: 'AIzaTestKey');
      await h.secrets.saveLinkedAccounts(
        gmailAddress: 'alex@gmail.com',
        gmailAppPassword: 'abcdefghijklmnop',
      );
      final res = await h.agent.processMessage(
        userMessage: 'Email friend@example.com saying Hello',
      );
      expect(res.confirmation, isNotNull);
      expect(res.confirmation!.actionType, 'send_email');
    });
  });

  group('Phase 5 - Settings Connections, Masking & Key Recovery', () {
    testWidgets('Settings Connections renders AI, Voice, Email, Calendar with masked keys and allows key removal',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final h = _TestHarness();
      await h.secrets.initialize();
      await h.secrets.saveGeminiApiKey('AQ.MySecretGeminiKey9876');
      await h.secrets.saveElevenLabsApiKey('sk_MySecretElevenKey5432');

      await tester.pumpWidget(h.wrap(const SettingsScreen()));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('Connections'));
      await tester.pumpAndSettle();

      expect(find.text('AI (Gemini)'), findsOneWidget);
      expect(find.text('Voice (ElevenLabs)'), findsOneWidget);
      expect(find.textContaining('AQ.M••••9876'), findsOneWidget);
      expect(find.textContaining('sk_M••••5432'), findsOneWidget);
      // Full keys must never appear in widget tree
      expect(find.textContaining('AQ.MySecretGeminiKey9876'), findsNothing);
      expect(find.textContaining('sk_MySecretElevenKey5432'), findsNothing);

      // Overflow menu -> Remove key -> Cancel keeps key
      await tester.ensureVisible(find.byTooltip('AI (Gemini) options'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('AI (Gemini) options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove key'));
      await tester.pumpAndSettle();
      expect(find.text('Remove your Gemini key?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(h.secrets.hasGemini, isTrue);

      // Overflow menu -> Remove key -> Confirm deletes key and logs reason
      await tester.tap(find.byTooltip('AI (Gemini) options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove key'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(h.secrets.hasGemini, isFalse);
      expect(find.text('Not connected'), findsWidgets);
      expect(
        DiagnosticLogService.instance.entries
            .any((e) => e.message.contains('Removed Gemini API key')),
        isTrue,
      );
    });

    test('Simulated Keystore read failure never erases keys and Replay Welcome Guide preserves all keys',
        () async {
      SharedPreferences.setMockInitialValues({});
      final flakyStorage = _ThrowingReadSecureStorage(
        initial: {
          SecretStoreService.kGeminiApiKey: 'AIzaPersistentTest1234',
          SecretStoreService.kElevenLabsApiKey: 'sk_PersistentVoice5678',
        },
        transientFailuresRemaining: 1,
      );
      final secrets = SecretStoreService(storageOverride: flakyStorage);
      await secrets.initialize();
      expect(secrets.hasGemini, isTrue);
      expect(secrets.hasElevenLabs, isTrue);

      // Now simulate sustained Keystore failure on refresh read: cached key stays intact
      flakyStorage.throwOnRead = true;
      final refreshedGemini =
          await secrets.readSecret(SecretKeyType.geminiApiKey, forceRefresh: true);
      expect(refreshedGemini, 'AIzaPersistentTest1234');
      expect(secrets.hasGemini, isTrue);
      expect(flakyStorage.backing[SecretStoreService.kGeminiApiKey],
          'AIzaPersistentTest1234');

      // Replay Welcome Guide preserves keys
      final h = _TestHarness();
      await h.secrets.initialize();
      await h.secrets.saveGeminiApiKey('AIzaReplayStay1234');
      await h.secrets.saveElevenLabsApiKey('sk_ReplayStay5678');
      await h.settings.completeOnboarding(name: 'Alex');
      await h.settings.replayOnboarding();
      expect(h.secrets.hasGemini, isTrue);
      expect(h.secrets.hasElevenLabs, isTrue);
      await h.settings.completeOnboarding(name: 'Alex');
      expect(h.secrets.hasGemini, isTrue);
      expect(h.secrets.hasElevenLabs, isTrue);
    });

    test('Mid-use missing or invalid Gemini key in Chat produces friendly recovery action',
        () async {
      final client = MockClient.streaming((req, bodyStream) async {
        if (req.url.path.endsWith('/models')) {
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({
              'models': [
                {
                  'name': 'models/gemini-3.1-flash-lite',
                  'supportedGenerationMethods': ['generateContent'],
                }
              ],
            }))),
            200,
          );
        }
        return http.StreamedResponse(
          Stream.value(utf8.encode('{"error":"API_KEY_INVALID"}')),
          401,
        );
      });

      final h = _TestHarness(httpClient: client);
      // Case 1: Key removed mid-use
      final missingRes = await h.agent.processMessage(userMessage: 'Tell me a joke');
      expect(missingRes.actionType, 'open_ai_setup');
      expect(missingRes.actionLabel, 'Fix AI Key');

      // Case 2: Invalid/revoked key returns HTTP 401/403
      h.secrets.setTestOverrides(geminiKey: 'AIzaRevokedKey12345');
      final badRes = await h.agent.processMessage(userMessage: 'Tell me a joke');
      expect(badRes.actionType, 'open_ai_setup');
      expect(badRes.actionLabel, 'Fix AI Key');
    });

    test('Delete all my data wipes stored Gemini/ElevenLabs keys cleanly',
        () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final h = _TestHarness();
      await h.secrets.initialize();
      await h.secrets.saveGeminiApiKey('AIzaDeleteMe123456');
      await h.secrets.saveElevenLabsApiKey('sk_DeleteMe123456');
      await h.settings.completeOnboarding(name: 'Alex');
      expect(h.secrets.hasGemini, isTrue);
      expect(h.secrets.hasElevenLabs, isTrue);

      await h.settings.deleteAllUserData();
      expect(await h.secrets.readSecret(SecretKeyType.geminiApiKey), isEmpty);
      expect(await h.secrets.readSecret(SecretKeyType.elevenLabsApiKey), isEmpty);
      expect(h.settings.onboardingDone, isFalse);
      expect(h.settings.userName, isEmpty);
    });
  });

  group('Phase 6 - GitHub Releases Updater & ABI Selection', () {
    test('Semantic version comparison and ABI APK asset selection handle all cases',
        () {
      expect(AppUpdaterService.normalizeVersion('v2.0.4+205'), '2.0.4');
      expect(AppUpdaterService.normalizeVersion('V2.1.0-rc1+99'), '2.1.0');
      expect(AppUpdaterService.compareSemver('2.0.4', '2.0.4'), 0);
      expect(AppUpdaterService.compareSemver('2.0.4', 'v2.1.0-beta'), lessThan(0));
      expect(AppUpdaterService.compareSemver('2.1.0', '2.0.9'), greaterThan(0));
      expect(AppUpdaterService.compareSemver('2.0.4', 'nightly'), isNull);

      const assets = [
        ReleaseAsset(
          name: 'IkyBot-2.1.0-armeabi-v7a.apk',
          downloadUrl: 'https://example.com/v7a.apk',
        ),
        ReleaseAsset(
          name: 'IkyBot-2.1.0-arm64-v8a.apk',
          downloadUrl: 'https://example.com/arm64.apk',
        ),
        ReleaseAsset(
          name: 'SHA256SUMS.txt',
          downloadUrl: 'https://example.com/SHA256SUMS.txt',
        ),
      ];
      expect(
        AppUpdaterService.selectApkAsset(assets, ['arm64-v8a', 'armeabi-v7a'])?.name,
        'IkyBot-2.1.0-arm64-v8a.apk',
      );
      expect(
        AppUpdaterService.selectApkAsset(assets, ['armeabi-v7a'])?.name,
        'IkyBot-2.1.0-armeabi-v7a.apk',
      );
      expect(
        AppUpdaterService.selectApkAsset([
          const ReleaseAsset(
            name: 'IkyBot-universal.apk',
            downloadUrl: 'https://example.com/uni.apk',
          ),
        ], ['x86_64'])?.name,
        'IkyBot-universal.apk',
      );
      expect(
        AppUpdaterService.selectApkAsset(assets, ['x86_64']),
        isNull,
      );
    });

    test('Mocked GitHub API covers all 7 update states, headers, 6h cache & 24h auto-check, and Home banner dismissal',
        () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});

      String mode = 'upToDate';
      int apiCalls = 0;
      Map<String, String>? seenHeaders;
      Uri? launchedUri;
      DateTime fakeNow = DateTime(2026, 12, 8, 10, 0);

      final client = MockClient((req) async {
        if (req.url.toString() == AppUpdaterService.latestReleaseApiUrl) {
          apiCalls++;
          seenHeaders = req.headers;
          if (mode == 'upToDate') {
            return http.Response(
              jsonEncode({'tag_name': 'v2.0.4', 'body': '', 'assets': []}),
              200,
            );
          }
          if (mode == 'update') {
            return http.Response(
              jsonEncode({
                'tag_name': 'v2.1.0',
                'body': '## Highlights\n- Faster replies\n- Security polish',
                'html_url':
                    'https://github.com/bhargavakrishna2607/Iky-Bot/releases/tag/v2.1.0',
                'assets': [
                  {
                    'name': 'IkyBot-2.1.0-arm64-v8a.apk',
                    'browser_download_url':
                        'https://github.com/bhargavakrishna2607/Iky-Bot/releases/download/v2.1.0/IkyBot-2.1.0-arm64-v8a.apk',
                  },
                  {
                    'name': 'SHA256SUMS.txt',
                    'browser_download_url':
                        'https://github.com/bhargavakrishna2607/Iky-Bot/releases/download/v2.1.0/SHA256SUMS.txt',
                  },
                ],
              }),
              200,
            );
          }
          if (mode == 'ahead') {
            return http.Response(
              jsonEncode({'tag_name': 'v2.0.3', 'body': '', 'assets': []}),
              200,
            );
          }
          if (mode == '404') return http.Response('Not Found', 404);
          if (mode == '403') return http.Response('Rate limited', 403);
          if (mode == '429') return http.Response('Too many requests', 429);
          if (mode == 'unknown') {
            return http.Response(jsonEncode({'tag_name': 'dev-snapshot'}), 200);
          }
          if (mode == 'offline') throw const SocketException('Offline');
          if (mode == 'timeout') throw TimeoutException('Timeout');
        }
        if (req.url.toString().endsWith('SHA256SUMS.txt')) {
          return http.Response('deadbeef1234  IkyBot-2.1.0-arm64-v8a.apk', 200);
        }
        return http.Response('', 404);
      });

      final u = AppUpdaterService(
        versionOverride: '2.0.4',
        apiUrlOverride: AppUpdaterService.latestReleaseApiUrl,
        httpClient: client,
        supportedAbisOverride: const ['arm64-v8a'],
        nowOverride: () => fakeNow,
        launchUrlOverride: (uri) async {
          launchedUri = uri;
          return true;
        },
      );
      await u.initialize();

      // Test silent 24h startup check hits once, respects 24h throttle
      mode = 'upToDate';
      await u.silentAutoCheckOnStartup();
      expect(apiCalls, 1);
      expect(seenHeaders?['Accept'], 'application/vnd.github+json');
      expect(seenHeaders?['User-Agent'], contains('IkyBot'));
      expect(seenHeaders?.containsKey('Authorization'), isFalse);
      expect(u.status, UpdateCheckStatus.upToDate);
      expect(u.statusMessage, "You're on the latest version (v2.0.4).");

      // Within 6h cache window, non-forced check returns cached without HTTP call
      await u.checkForUpdates();
      expect(apiCalls, 1);

      // Ahead, 404, 403, 429, offline, timeout, unknown with forceRefresh: true
      mode = 'ahead';
      expect(await u.checkForUpdates(forceRefresh: true),
          UpdateCheckStatus.aheadOfLatest);
      expect(u.statusMessage,
          "You're on a newer build than the latest release.");

      mode = '404';
      expect(await u.checkForUpdates(forceRefresh: true),
          UpdateCheckStatus.noReleases);
      expect(u.statusMessage, 'Release not found yet.');

      mode = '403';
      expect(await u.checkForUpdates(forceRefresh: true),
          UpdateCheckStatus.rateLimited);
      expect(u.statusMessage,
          'GitHub rate limit reached. Open the release page or try again shortly.');

      mode = '429';
      expect(await u.checkForUpdates(forceRefresh: true),
          UpdateCheckStatus.rateLimited);

      mode = 'offline';
      expect(await u.checkForUpdates(forceRefresh: true),
          UpdateCheckStatus.offline);
      expect(u.statusMessage,
          "You're offline or GitHub couldn't be reached. Check your connection.");

      mode = 'timeout';
      expect(await u.checkForUpdates(forceRefresh: true),
          UpdateCheckStatus.offline);

      mode = 'unknown';
      expect(await u.checkForUpdates(forceRefresh: true),
          UpdateCheckStatus.unknown);

      // Update available -> Banner + Download + Checksum + Dismiss persistence
      mode = 'update';
      fakeNow = fakeNow.add(const Duration(hours: 7));
      expect(await u.checkForUpdates(), UpdateCheckStatus.updateAvailable);
      expect(u.statusMessage, 'Version 2.1.0 is available (you have 2.0.4)');
      expect(u.hasAvailableUpdate, isTrue);
      expect(u.showHomeBanner, isTrue);
      expect(await u.downloadUpdate(), isTrue);
      expect(launchedUri.toString(), contains('IkyBot-2.1.0-arm64-v8a.apk'));
      expect(u.downloadHint, AppUpdaterService.downloadInstallHint);
      expect(await u.fetchChecksumText(), contains('deadbeef1234'));

      await u.dismissHomeBanner();
      expect(u.showHomeBanner, isFalse);
      expect(u.hasAvailableUpdate, isTrue);
    });

    testWidgets('HomeScreen banner & Settings tab dot render when update is available and dismiss cleans banner',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final client = MockClient((req) async {
        return http.Response(
          jsonEncode({
            'tag_name': 'v2.9.0',
            'body': 'New version!',
            'html_url':
                'https://github.com/bhargavakrishna2607/Iky-Bot/releases/tag/v2.9.0',
            'assets': [
              {
                'name': 'IkyBot-2.9.0-arm64-v8a.apk',
                'browser_download_url':
                    'https://github.com/bhargavakrishna2607/Iky-Bot/releases/download/v2.9.0/IkyBot-2.9.0-arm64-v8a.apk',
              },
            ],
          }),
          200,
        );
      });

      final h = _TestHarness(httpClient: client);
      await h.updater.checkForUpdates(forceRefresh: true);
      expect(h.updater.showHomeBanner, isTrue);

      await tester.pumpWidget(h.wrap(const HomeScreen()));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Iky 2.9.0 is available'), findsOneWidget);

      await tester.tap(find.byTooltip('Dismiss'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Iky 2.9.0 is available'), findsNothing);
      expect(h.updater.hasAvailableUpdate, isTrue);
    });
  });

  group('v2.0.5 Phase 1 - Verified Tool Results', () {
    test('Failed DB read-back sends ok=false to Gemini and reply reports failure honestly',
        () async {
      final failingDb = _FailingWriteDbService();
      Map<String, dynamic>? seenToolResult;
      int callCount = 0;

      final mockClient = MockClient.streaming((request, bodyStream) async {
        if (request.url.path.endsWith('/models')) {
          return http.StreamedResponse(
            Stream.fromIterable([
              utf8.encode(jsonEncode({
                'models': [
                  {
                    'name': 'models/gemini-2.5-flash',
                    'supportedGenerationMethods': ['generateContent'],
                  },
                ],
              })),
            ]),
            200,
          );
        }

        final bodyBytes = await bodyStream.toBytes();
        final bodyText = utf8.decode(bodyBytes);
        callCount++;

        if (callCount == 1) {
          final sse =
              'data: ${jsonEncode({'candidates': [{'content': {'parts': [{'functionCall': {'id': 'fc_1', 'name': 'create_task', 'args': {'title': 'Pay rent', 'time_of_day': '09:00'}}}]}}]})}\n\n';
          return http.StreamedResponse(
            Stream.fromIterable([utf8.encode(sse)]),
            200,
          );
        }

        final reqJson = jsonDecode(bodyText) as Map<String, dynamic>;
        final contents = reqJson['contents'] as List<dynamic>;
        final lastUser = contents.last as Map<String, dynamic>;
        final parts = lastUser['parts'] as List<dynamic>;
        final fnResp = parts.first['functionResponse'] as Map<String, dynamic>;
        seenToolResult =
            Map<String, dynamic>.from(fnResp['response']['result'] as Map);

        final okVal = seenToolResult?['ok'] == true;
        final reasonVal = (seenToolResult?['reason'] ?? '').toString();
        final modelReply = okVal
            ? 'Done! Added Pay rent.'
            : "I couldn't add it because $reasonVal";

        final sse2 =
            'data: ${jsonEncode({'candidates': [{'content': {'parts': [{'text': modelReply}]}}]})}\n\n';
        return http.StreamedResponse(
          Stream.fromIterable([utf8.encode(sse2)]),
          200,
        );
      });

      final h = _TestHarness(httpClient: mockClient, dbOverride: failingDb);
      h.secrets.setTestOverrides(geminiKey: 'AIzaTestKey123456');

      final res = await h.agent.processMessage(
        userMessage: 'Remind me daily at 9 am to pay rent',
      );

      expect(seenToolResult?['ok'], isFalse);
      expect((seenToolResult?['reason'] ?? '').toString(), isNotEmpty);
      expect(res.tasksModified, isFalse);
      expect(res.reply, contains("I couldn't add it because"));
      expect(res.reply.toLowerCase().contains('done!'), isFalse);
    });

    test('resolveConfirmation accurately propagates email send failures as ok=false',
        () async {
      final h = _TestHarness();
      final pending = await h.db.createPendingAction(
        actionType: 'send_email',
        title: 'Send Email',
        summary: 'Test',
        payload: {'to': 'someone@example.com', 'subject': 'Hi', 'body': 'Test'},
      );
      final res = await h.agent.resolveConfirmation(
        actionId: pending.actionId,
        confirm: true,
      );
      expect(res['ok'], isFalse);
      expect(res['reason'], isNotEmpty);
    });
  });

  group('v2.0.5 Phase 2 - Device Calendar Writing & UI', () {
    test('Writable calendar selection skips Holidays/ReadOnly and prefers primary Google calendar',
        () async {
      final h = _TestHarness();
      h.calendar.retrieveCalendarsOverride = () async => [
            Calendar(
              id: 'hol_1',
              name: 'Holidays in India',
              accountName: 'en.indian#holiday@group.v.calendar.google.com',
              accountType: 'com.google',
              isReadOnly: false,
            ),
            Calendar(
              id: 'local_1',
              name: 'Phone Local',
              accountName: 'local@device',
              accountType: 'LOCAL',
              isReadOnly: false,
            ),
            Calendar(
              id: 'google_primary',
              name: 'user@example.com',
              accountName: 'user@example.com',
              accountType: 'com.google',
              isReadOnly: false,
              isDefault: true,
            ),
            Calendar(
              id: 'ro_1',
              name: 'Team Shared',
              accountName: 'team@example.com',
              accountType: 'com.google',
              isReadOnly: true,
            ),
          ];

      final writable = await h.calendar.listWritableCalendars();
      expect(writable.map((c) => c.id), ['local_1', 'google_primary']);
      expect(h.calendar.selectedWritableCalendar?.id, 'google_primary');
    });

    test('create_calendar_event writes, reads back, tracks event, exposes Open/Undo, and Undo deletes',
        () async {
      final storedEvents = <String, Event>{};
      int nextId = 100;
      int callCount = 0;

      final mockClient = MockClient.streaming((request, bodyStream) async {
        if (request.url.path.endsWith('/models')) {
          return http.StreamedResponse(
            Stream.fromIterable([
              utf8.encode(jsonEncode({
                'models': [
                  {
                    'name': 'models/gemini-2.5-flash',
                    'supportedGenerationMethods': ['generateContent'],
                  },
                ],
              })),
            ]),
            200,
          );
        }
        callCount++;
        if (callCount == 1) {
          final sse =
              'data: ${jsonEncode({'candidates': [{'content': {'parts': [{'functionCall': {'id': 'cal_1', 'name': 'create_calendar_event', 'args': {'title': 'Dentist', 'date': '2026-12-10', 'start_time': '17:00', 'reminder_minutes': 10}}}]}}]})}\n\n';
          return http.StreamedResponse(
            Stream.fromIterable([utf8.encode(sse)]),
            200,
          );
        }
        final bodyText = utf8.decode(await bodyStream.toBytes());
        final reqJson = jsonDecode(bodyText) as Map<String, dynamic>;
        final fnResp = (((reqJson['contents'] as List).last)['parts'] as List)
            .first['functionResponse']['response']['result'] as Map<String, dynamic>;
        final reply = fnResp['ok'] == true
            ? 'Added to your calendar: ${fnResp['title']}, ${fnResp['date_label']}, ${fnResp['time_label']}'
            : "I couldn't add it because ${fnResp['reason']}";
        final sse2 =
            'data: ${jsonEncode({'candidates': [{'content': {'parts': [{'text': reply}]}}]})}\n\n';
        return http.StreamedResponse(
          Stream.fromIterable([utf8.encode(sse2)]),
          200,
        );
      });

      final h = _TestHarness(httpClient: mockClient);
      h.secrets.setTestOverrides(geminiKey: 'AIzaTestKey123456');
      h.calendar.retrieveCalendarsOverride = () async => [
            Calendar(
              id: 'cal_primary',
              name: 'Personal',
              accountName: 'alex@example.com',
              accountType: 'com.google',
              isReadOnly: false,
              isDefault: true,
            ),
          ];
      h.calendar.createOrUpdateEventOverride = (ev) async {
        final id = ev.eventId ?? 'ev_${++nextId}';
        ev.eventId = id;
        storedEvents[id] = ev;
        return id;
      };
      h.calendar.retrieveEventsOverride = (calId, params) async {
        if (params.eventIds != null && params.eventIds!.isNotEmpty) {
          return params.eventIds!
              .map((id) => storedEvents[id])
              .whereType<Event>()
              .toList();
        }
        return storedEvents.values.toList();
      };
      h.calendar.deleteEventOverride = (calId, id) async {
        return storedEvents.remove(id) != null;
      };

      await h.chat.sendMessage('add dentist tomorrow 5 pm to my calendar');

      expect(storedEvents.length, 1);
      final saved = storedEvents.values.first;
      expect(saved.title, 'Dentist');
      expect(saved.reminders?.first.minutes, 10);
      expect((await h.db.listTrackedCalendarEvents()).length, 1);

      final botMsg = h.chat.messages.last;
      expect(botMsg.text, contains('Added to your calendar: Dentist'));
      expect(botMsg.text, contains('5:00 PM'));
      expect(botMsg.actionType, 'open_calendar');
      expect(botMsg.secondaryActionType, 'undo_calendar_event');

      // Undo removes from Android Calendar and tracked DB
      final undoRes = await h.chat.undoCalendarEvent(botMsg.id);
      expect(undoRes['ok'], isTrue);
      expect(storedEvents, isEmpty);
      expect(await h.db.listTrackedCalendarEvents(), isEmpty);
    });

    test('Read-only-only calendars return friendly error & all-day events show All day',
        () async {
      final h = _TestHarness();
      h.calendar.retrieveCalendarsOverride = () async => [
            Calendar(
              id: 'ro_only',
              name: 'Holidays',
              accountName: 'holidays@group',
              accountType: 'com.google',
              isReadOnly: true,
            ),
          ];
      final failRes = await h.calendar.createEvent(
        title: 'Exam',
        start: DateTime(2026, 12, 20),
        allDay: true,
      );
      expect(failRes['ok'], isFalse);
      expect((failRes['reason'] ?? '').toString(), contains('No writable calendar'));

      // Now switch to writable calendar and create an All Day exam
      Event? createdEv;
      h.calendar.retrieveCalendarsOverride = () async => [
            Calendar(
              id: 'cal_w',
              name: 'Personal',
              accountName: 'local@device',
              accountType: 'LOCAL',
              isReadOnly: false,
            ),
          ];
      h.calendar.createOrUpdateEventOverride = (ev) async {
        ev.eventId = 'ev_allday_1';
        createdEv = ev;
        return ev.eventId;
      };
      h.calendar.retrieveEventsOverride = (calId, params) async =>
          createdEv != null ? [createdEv!] : [];

      final okRes = await h.calendar.createEvent(
        title: 'Exam',
        start: DateTime(2026, 12, 20),
        allDay: true,
      );
      expect(okRes['ok'], isTrue);
      expect(okRes['all_day'], isTrue);
      expect(okRes['time_label'], 'All day');
    });

    testWidgets('TasksScreen Calendar filter renders tracked Iky calendar events',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final h = _TestHarness();
      await h.db.saveTrackedCalendarEvent({
        'event_id': 'ev_ui_1',
        'calendar_id': 'cal_primary',
        'calendar_name': 'Personal',
        'title': 'Dentist Appointment',
        'start_iso': '2026-12-10T17:00:00.000',
        'end_iso': '2026-12-10T18:00:00.000',
        'all_day': false,
      });
      await h.tasks.loadTasks();

      await tester.pumpWidget(h.wrap(const TasksScreen()));
      await tester.pump(const Duration(milliseconds: 250));

      await tester.tap(find.text('Routines'));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Calendar'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Dentist Appointment'), findsOneWidget);
      expect(find.textContaining('5:00 PM'), findsOneWidget);
    });
  });

  group('v2.0.5 Phase 3 - Task Persistence, Keystore Safety & Legacy Migration', () {
    test('Keystore read failure never overwrites or rotates the DB key when encrypted DB exists',
        () async {
      final failingStorage = _ThrowingReadSecureStorage(
        initial: {SecretStoreService.kDbEncryptionKey: 'existing_hex_key_123'},
        throwOnRead: true,
      );
      final store = SecretStoreService(storageOverride: failingStorage);
      await expectLater(
        () => store.getOrCreateDatabaseKey(dbFileExists: true),
        throwsStateError,
      );
      expect(
        failingStorage.backing[SecretStoreService.kDbEncryptionKey],
        'existing_hex_key_123',
      );
    });

    test('create task -> background isolate opens DB -> kill -> reopen -> task persists with audit log',
        () async {
      final backing = <String, _FakeSqlDbFile>{};
      final deletedPaths = <String>[];
      final secureMem = _ThrowingReadSecureStorage();
      const dbDir = '/data/user/0/com.bhargava.iky/databases';

      LocalDbService makeInstance(SecretStoreService s) {
        final svc = LocalDbService(secrets: s);
        svc.dbDirOverride = () async => dbDir;
        svc.fileExistsOverride = (path) async => backing.containsKey(path);
        svc.deleteDatabaseOverride = (path) async {
          deletedPaths.add(path);
          backing.remove(path);
        };
        svc.openDatabaseOverride = (
          path, {
          password,
          version,
          readOnly = false,
          onConfigure,
          onCreate,
          onUpgrade,
          onOpen,
        }) async {
          final isNew = !backing.containsKey(path);
          final file = backing.putIfAbsent(path, () => _FakeSqlDbFile(password));
          if (!readOnly && file.password != password) {
            throw StateError('SQLCipher wrong password');
          }
          final db = _FakeSqlDatabase(file);
          if (onConfigure != null) await onConfigure(db);
          if (isNew && onCreate != null) {
            await onCreate(db, version ?? 1);
          } else if (!isNew &&
              version != null &&
              file.version < version &&
              onUpgrade != null) {
            await onUpgrade(db, file.version, version);
          }
          file.version = version ?? file.version;
          if (onOpen != null) await onOpen(db);
          return db;
        };
        return svc;
      }

      // 1. Main app creates a task + triggers concurrent initialize() calls
      final mainSecrets = SecretStoreService(storageOverride: secureMem);
      await mainSecrets.initialize();
      final mainDb = makeInstance(mainSecrets);
      await Future.wait([mainDb.initialize(), mainDb.initialize()]);
      final created = await mainDb.createTask(
        title: 'Take evening medicine',
        timeOfDay: '20:00',
        caller: 'TasksScreen.NewRoutine',
      );

      // 2. Background isolate opens a fresh SecretStoreService + LocalDbService instance
      final bgSecrets = SecretStoreService(storageOverride: secureMem);
      final bgDb = makeInstance(bgSecrets);
      await bgDb.initialize();
      final bgTasks = await bgDb.listTasks();
      expect(bgTasks.map((t) => t.id), contains(created.id));
      await bgDb.markTaskRan(created.id, caller: 'BackgroundWorker.test');
      await bgDb.close();

      // 3. Simulate app kill & cold reopen
      await mainDb.close();
      final reopenedSecrets = SecretStoreService(storageOverride: secureMem);
      await reopenedSecrets.initialize();
      final reopenedDb = makeInstance(reopenedSecrets);
      await reopenedDb.initialize();
      final finalTasks = await reopenedDb.listTasks();
      expect(finalTasks.map((t) => t.title), contains('Take evening medicine'));

      final audit = await reopenedDb.listTaskAuditLogs();
      expect(audit.any((r) => r['action'] == 'create' && r['caller'] == 'TasksScreen.NewRoutine'), isTrue);
      expect(audit.any((r) => r['action'] == 'run' && r['caller'] == 'BackgroundWorker.test'), isTrue);
    });

    test('Migrates unencrypted v-previous fixture DB to encrypted DB without losing tasks, reminders, memories, or chat history',
        () async {
      const dbDir = '/data/user/0/com.bhargava.iky/databases';
      const legacyPath = '$dbDir\\iky_bot_standalone.db';
      const legacyPathSlash = '$dbDir/iky_bot_standalone.db';

      // Build unencrypted legacy fixture DB with 1 user task, 1 reminder, 1 memory, 1 conv + 2 msgs
      final legacyFile = _FakeSqlDbFile(null, version: 3);
      legacyFile.tables['tasks'] = [
        {
          'id': 'task_user1234',
          'title': 'Daily Morning Briefing',
          'description': 'User opted into briefing',
          'trigger_type': 'time',
          'schedule_type': 'daily',
          'time_of_day': '07:30',
          'is_active': 1,
          'is_completed': 0,
          'task_type': 'briefing',
          'created_at': '2026-12-01T07:30:00.000',
        },
        {
          'id': 'task_hydration',
          'title': 'Drink Water & Desk Stretch',
          'description': 'Old seeded default',
          'trigger_type': 'time',
          'schedule_type': 'daily',
          'time_of_day': '11:00',
          'is_active': 1,
          'is_completed': 0,
          'task_type': 'automation',
          'created_at': '2026-12-01T07:30:00.000',
        },
      ];
      legacyFile.tables['reminders'] = [
        {
          'id': 'rem_legacy1',
          'title': 'Renew passport',
          'due_date': 'Friday',
          'is_completed': 0,
          'created_at': '2026-12-01T08:00:00.000',
        },
      ];
      legacyFile.tables['memories'] = [
        {
          'key': 'gym_days',
          'value': 'Mon/Wed/Fri at 6 PM',
          'category': 'routine',
          'updated_at': '2026-12-01T09:00:00.000',
        },
      ];
      legacyFile.tables['conversations'] = [
        {
          'id': 'conv_legacy1',
          'title': 'Gym chat',
          'last_message': 'Got it!',
          'message_count': 2,
          'created_at': '2026-12-01T09:00:00.000',
          'updated_at': '2026-12-01T09:01:00.000',
        },
      ];
      legacyFile.tables['messages'] = [
        {
          'id': 'm_1',
          'conversation_id': 'conv_legacy1',
          'is_user': 1,
          'content': 'Remember gym days Mon/Wed/Fri',
          'is_voice': 0,
          'timestamp': '2026-12-01T09:00:00.000',
        },
        {
          'id': 'm_2',
          'conversation_id': 'conv_legacy1',
          'is_user': 0,
          'content': 'Got it!',
          'is_voice': 0,
          'timestamp': '2026-12-01T09:01:00.000',
        },
      ];

      final backing = <String, _FakeSqlDbFile>{
        legacyPath: legacyFile,
        legacyPathSlash: legacyFile,
      };
      final secureMem = _ThrowingReadSecureStorage();
      final secrets = SecretStoreService(storageOverride: secureMem);
      final db = LocalDbService(secrets: secrets);
      db.dbDirOverride = () async => dbDir;
      db.fileExistsOverride = (path) async => backing.containsKey(path);
      db.deleteDatabaseOverride = (path) async {
        backing.remove(path);
      };
      db.openDatabaseOverride = (
        path, {
        password,
        version,
        readOnly = false,
        onConfigure,
        onCreate,
        onUpgrade,
        onOpen,
      }) async {
        final isNew = !backing.containsKey(path);
        final file = backing.putIfAbsent(path, () => _FakeSqlDbFile(password));
        final fake = _FakeSqlDatabase(file);
        if (onConfigure != null) await onConfigure(fake);
        if (isNew && onCreate != null) await onCreate(fake, version ?? 1);
        if (onOpen != null) await onOpen(fake);
        return fake;
      };

      await db.initialize();

      // Legacy DB copied & deleted cleanly; encrypted DB holds user task, reminder, memory & chat
      final tasks = await db.listTasks();
      expect(tasks.map((t) => t.id), ['task_user1234', 'task_hydration']);
      final rems = await db.listReminders();
      expect(rems.map((r) => r['title']), ['Renew passport']);
      final mems = await db.getAllMemories();
      expect(mems.first['value'], 'Mon/Wed/Fri at 6 PM');
      final msgs = await db.getConversationMessages('conv_legacy1');
      expect(msgs.length, 2);
      expect(backing.containsKey(legacyPath) && backing.containsKey(legacyPathSlash), isFalse);
    });
  });

  group('v2.0.5 Phase 4 - Long-Term Memory, Auto-Extraction, Privacy & UI', () {
    test('Save fact -> clear chat history -> fact survives and is injected to answer later',
        () async {
      String? capturedSysInstruction;
      int chatTurn = 0;

      final mockClient = MockClient.streaming((request, bodyStream) async {
        if (request.url.path.endsWith('/models')) {
          return http.StreamedResponse(
            Stream.fromIterable([
              utf8.encode(jsonEncode({
                'models': [
                  {
                    'name': 'models/gemini-2.5-flash',
                    'supportedGenerationMethods': ['generateContent'],
                  },
                ],
              })),
            ]),
            200,
          );
        }
        final bodyText = utf8.decode(await bodyStream.toBytes());
        if (request.url.path.contains(':generateContent')) {
          // Extraction call during clearAllChats: return 500 or empty so only explicit fact matters
          return http.StreamedResponse(
            Stream.fromIterable([utf8.encode('{"candidates":[]}')]),
            200,
          );
        }

        final reqJson = jsonDecode(bodyText) as Map<String, dynamic>;
        final sysParts =
            (reqJson['systemInstruction']?['parts'] as List<dynamic>?) ?? [];
        capturedSysInstruction =
            sysParts.map((p) => (p['text'] ?? '').toString()).join('\n');

        chatTurn++;
        if (chatTurn == 1) {
          final sse =
              'data: ${jsonEncode({'candidates': [{'content': {'parts': [{'functionCall': {'id': 'mem_1', 'name': 'remember_fact', 'args': {'text': 'Gym days are Mon/Wed/Fri', 'category': 'routine'}}}]}}]})}\n\n';
          return http.StreamedResponse(
            Stream.fromIterable([utf8.encode(sse)]),
            200,
          );
        }
        if (chatTurn == 2) {
          final sse =
              'data: ${jsonEncode({'candidates': [{'content': {'parts': [{'text': "Got it — I'll remember your gym days are Mon/Wed/Fri."}]}}]})}\n\n';
          return http.StreamedResponse(
            Stream.fromIterable([utf8.encode(sse)]),
            200,
          );
        }

        // Turn after chat cleared: should have Gym days injected in systemInstruction!
        final hasGym =
            (capturedSysInstruction ?? '').contains('Gym days are Mon/Wed/Fri');
        final reply = hasGym
            ? 'You go to the gym on Mon/Wed/Fri.'
            : 'I have no gym schedule saved.';
        final sse =
            'data: ${jsonEncode({'candidates': [{'content': {'parts': [{'text': reply}]}}]})}\n\n';
        return http.StreamedResponse(
          Stream.fromIterable([utf8.encode(sse)]),
          200,
        );
      });

      final h = _TestHarness(httpClient: mockClient);
      h.secrets.setTestOverrides(geminiKey: 'AIzaTestKey123456');

      await h.chat.sendMessage(
          'remember that my gym days are Mon/Wed/Fri and I prefer 8 AM reminders');
      expect((await h.db.listMemoryItems()).length, 1);

      // Clear chat history -> messages cleared, memory stays!
      await h.chat.clearAllChats();
      expect(h.chat.messages.length, 1); // welcome message only
      expect((await h.db.listMemoryItems()).length, 1);

      // Instant "what do you remember about me?" reads saved memory
      final memListRes = await h.agent.processMessage(
        userMessage: 'what do you remember about me?',
      );
      expect(memListRes.reply, contains('Gym days are Mon/Wed/Fri'));

      // Ask question needing saved fact -> answered from retrieved memory context
      await h.chat.sendMessage('when do I go to the gym?');
      expect(capturedSysInstruction, contains('Gym days are Mon/Wed/Fri'));
      expect(h.chat.messages.last.text, contains('Mon/Wed/Fri'));

      // "forget gym" stages confirmation & deletes on Confirm
      final forgetRes = await h.agent.processMessage(userMessage: 'forget gym');
      expect(forgetRes.confirmation?.actionType, 'forget_memory');
      final confirmed = await h.agent.resolveConfirmation(
        actionId: forgetRes.confirmation!.actionId,
        confirm: true,
      );
      expect(confirmed['ok'], isTrue);
      expect(await h.db.listMemoryItems(), isEmpty);
    });

    test('Learn from my chats OFF stops auto-save, sensitive facts not auto-saved, extraction failure never blocks chat, Delete all data wipes memory',
        () async {
      int extractionCalls = 0;
      final mockClient = MockClient((req) async {
        extractionCalls++;
        if (req.url.path.contains(':generateContent')) {
          return http.Response(
            jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {
                        'text': jsonEncode({
                          'rolling_summary': 'Discussed preferences and sensitive details.',
                          'memories': [
                            {
                              'update_id': null,
                              'text': 'Prefers 8 AM reminders',
                              'category': 'preference',
                              'sensitive': false,
                            },
                            {
                              'update_id': null,
                              'text': 'Credit card number ends 1234 cvv 999',
                              'category': 'fact',
                              'sensitive': false,
                            },
                            {
                              'update_id': null,
                              'text': 'Home address is 42 Oak Street Apt 5',
                              'category': 'fact',
                              'sensitive': false,
                            },
                          ],
                        }),
                      }
                    ],
                  },
                }
              ],
            }),
            200,
          );
        }
        return http.Response('error', 500);
      });

      final h = _TestHarness(httpClient: mockClient);
      h.secrets.setTestOverrides(geminiKey: 'AIzaTestKey123456');

      // 1. Toggle OFF stops extraction completely (0 HTTP calls)
      await h.settings.setLearnFromChats(false);
      await h.memory.extractAndSummarize(
        conversationId: 'conv_1',
        messages: [
          ChatMessage(
            id: 'u1',
            text: 'I prefer 8 AM reminders',
            isUser: true,
            timestamp: DateTime.now(),
          ),
        ],
      );
      expect(extractionCalls, 0);
      expect(await h.db.listMemoryItems(), isEmpty);

      // 2. Toggle ON extracts durable preference & blocks sensitive items even if sensitive=false from LLM
      await h.settings.setLearnFromChats(true);
      await h.memory.extractAndSummarize(
        conversationId: 'conv_1',
        messages: [
          ChatMessage(
            id: 'u1',
            text: 'Remind me at 8 AM please',
            isUser: true,
            timestamp: DateTime.now(),
          ),
        ],
      );
      expect(extractionCalls, 1);
      final saved = await h.db.listMemoryItems();
      expect(saved.map((m) => m.text), ['Prefers 8 AM reminders']);

      // 3. Extraction network/server failure never throws or blocks
      final brokenMem = MemoryService(
        db: h.db,
        secrets: h.secrets,
        httpClient: MockClient((_) async => throw const SocketException('offline')),
      );
      await brokenMem.extractAndSummarize(
        conversationId: 'conv_1',
        messages: [
          ChatMessage(
            id: 'u2',
            text: 'Test resilience',
            isUser: true,
            timestamp: DateTime.now(),
          ),
        ],
      );

      // 4. Sensitive explicit save prompts confirmation first
      expect(SensitiveMemoryGuard.isSensitive('My diabetes medication is X'), isTrue);
      expect(SensitiveMemoryGuard.isSensitive('I prefer morning coffee'), isFalse);

      // 5. Delete all my data wipes memory as well
      await h.settings.deleteAllUserData();
      expect(await h.db.listMemoryItems(), isEmpty);
    });

    testWidgets('MemoryScreen & Settings Memory + Clear Chat wording render cleanly',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final h = _TestHarness();
      await h.db.upsertMemory(
        text: 'Prefers 8 AM reminders',
        category: MemoryCategory.preference,
        source: 'explicit',
      );
      await h.db.upsertMemory(
        text: 'Gym on Mon/Wed/Fri',
        category: MemoryCategory.routine,
        source: 'auto',
        pinned: true,
      );

      await tester.pumpWidget(h.wrap(const MemoryScreen()));
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('What Iky remembers'), findsOneWidget);
      expect(find.text('Learn from my chats'), findsOneWidget);
      expect(find.text('Prefers 8 AM reminders'), findsOneWidget);
      expect(find.text('Gym on Mon/Wed/Fri'), findsOneWidget);

      // Search filters down cleanly
      await tester.enterText(find.byType(TextField), 'gym');
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.text('Gym on Mon/Wed/Fri'), findsOneWidget);
      expect(find.text('Prefers 8 AM reminders'), findsNothing);

      // Clear search and test Settings screen Memory + Clear Chat confirmation text
      await tester.pumpWidget(h.wrap(const SettingsScreen()));
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('Memory'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Privacy & Data'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Privacy & Data'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Clear chat history'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(
        find.text(
          'Your messages will be deleted. Iky will still remember your saved facts (manage in Settings -> Memory).',
        ),
        findsOneWidget,
      );
    });
  });

  group('v2.0.5 Addendum Phase A & B - Real To-dos & Truthful Agent Replay', () {
    testWidgets('To-do CRUD, grouping, checkbox complete, swipe delete, and TasksScreen To-do | Routines UI',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final h = _TestHarness();
      final now = DateTime.now();
      final todayYmd = DateFormat('yyyy-MM-dd').format(now);
      final tomYmd =
          DateFormat('yyyy-MM-dd').format(now.add(const Duration(days: 1)));

      // Title alone must save -> No date bucket
      final r1 = await h.tasks.addTodo(title: 'Call plumber');
      expect(r1['ok'], isTrue);
      // Today
      await h.tasks.addTodo(title: 'Submit report', dueDate: todayYmd);
      // Tomorrow 5 PM
      await h.tasks.addTodo(
        title: 'Dentist',
        dueDate: tomYmd,
        dueTime: '17:00',
        reminderEnabled: true,
      );

      expect(h.tasks.noDateTodos.map((t) => t.title), ['Call plumber']);
      expect(h.tasks.todayTodos.map((t) => t.title), ['Submit report']);
      expect(h.tasks.upcomingTodos.map((t) => t.title), ['Dentist']);

      await tester.pumpWidget(h.wrap(const TasksScreen()));
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.textContaining('To-do (3)'), findsOneWidget);
      expect(find.text('Routines'), findsOneWidget);
      expect(find.text('Today'), findsWidgets);
      expect(find.text('Upcoming'), findsOneWidget);
      expect(find.text('No date'), findsOneWidget);
      expect(find.text('Call plumber'), findsOneWidget);
      expect(find.text('Submit report'), findsOneWidget);
      expect(find.text('Dentist'), findsOneWidget);

      // Tap checkbox row on "Submit report" -> moves to Done
      await tester.tap(find.text('Submit report'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(h.tasks.doneTodos.map((t) => t.title), ['Submit report']);

      // Delete "Call plumber"
      final idToDelete = h.tasks.noDateTodos.first.id;
      expect(await h.tasks.deleteTodoItem(idToDelete), isTrue);
      expect(h.tasks.todos.any((t) => t.id == idToDelete), isFalse);

      // HomeScreen shows unified Today card
      await tester.pumpWidget(h.wrap(const HomeScreen()));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.scrollUntilVisible(
        find.text('Today'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Today'), findsOneWidget);
      expect(find.text('Dentist'), findsOneWidget);
    });

    test('Replays exact conversation with mocked Gemini: (1) skips tool call, (2) failing tool call, (3) normal tool call',
        () async {
      // Case 1: Mocked Gemini skips calling add_todo and hallucinates "I've added..."
      final mockSkipTool = MockClient.streaming((req, bodyStream) async {
        if (req.url.path.endsWith('/models')) return _streamModelsJson();
        final body = jsonDecode(await bodyStream.bytesToString()) as Map<String, dynamic>;
        final lastUser = ((body['contents'] as List).last['parts'] as List)
            .map((p) => p['text'] ?? '')
            .join(' ')
            .toLowerCase();
        String reply = "I've added 'Have an exam' to your tasks for tomorrow.";
        if (lastUser == 'add a new task') {
          reply = 'What task should I add?';
        }
        return _streamSseText(reply);
      });
      final h1 = _TestHarness(httpClient: mockSkipTool);
      h1.secrets.setTestOverrides(geminiKey: 'AIzaTestKey123456');

      final t1 = await h1.agent.processMessage(userMessage: 'add a new task');
      expect(t1.reply, contains('What task should I add'));
      expect(await h1.db.listTodos(), isEmpty);

      final t2 = await h1.agent.processMessage(
        userMessage: 'I have an exam tomorrow, add it',
        history: [
          ChatMessage(id: 'u1', text: 'add a new task', isUser: true, timestamp: DateTime.now()),
          ChatMessage(id: 'b1', text: t1.reply, isUser: false, timestamp: DateTime.now()),
        ],
      );
      // Fallback saved it & read back from DB!
      final todos1 = await h1.db.listTodos();
      expect(todos1.length, 1);
      expect(todos1.first.title.toLowerCase(), contains('exam'));
      expect(todos1.first.dueDate, isNotNull);
      expect(t2.actionType, 'open_tasks');
      expect(t2.actionLabel, 'View in Tasks');
      expect(t2.secondaryActionType, 'undo_todo');

      final t3 = await h1.agent.processMessage(
        userMessage: 'where can I see that you have added',
      );
      expect(t3.reply, contains('Tasks > To-do'));
      expect(t3.reply.toLowerCase(), contains('exam'));

      // Case 2: Mocked Gemini calls add_todo but DB fails; model tries to say "Added!"
      int callCount2 = 0;
      final mockFailTool = MockClient.streaming((req, bodyStream) async {
        if (req.url.path.endsWith('/models')) return _streamModelsJson();
        await bodyStream.drain();
        callCount2++;
        if (callCount2 == 1) {
          return _streamSseFnCall('add_todo', {
            'title': 'Have an exam',
            'due_date': 'tomorrow',
          });
        }
        return _streamSseText("I've added 'Have an exam' to your tasks.");
      });
      final h2 = _TestHarness(httpClient: mockFailTool);
      h2.secrets.setTestOverrides(geminiKey: 'AIzaTestKey123456');
      h2.db.failNextTodoWriteForTest = true;

      final f2 = await h2.agent.processMessage(
        userMessage: 'I have an exam tomorrow, add it',
      );
      expect(await h2.db.listTodos(), isEmpty);
      expect(f2.reply.toLowerCase(), contains("couldn't save"));
      final checkEmpty = await h2.agent.processMessage(userMessage: 'did you add it?');
      expect(checkEmpty.reply.toLowerCase(), contains('nothing is saved'));

      // Case 3: Mocked Gemini calls add_todo properly & succeeds + Undo works
      int callCount3 = 0;
      final mockNormal = MockClient.streaming((req, bodyStream) async {
        if (req.url.path.endsWith('/models')) return _streamModelsJson();
        await bodyStream.drain();
        callCount3++;
        if (callCount3 == 1) {
          return _streamSseFnCall('add_todo', {
            'title': 'Have an exam',
            'due_date': 'tomorrow',
          });
        }
        return _streamSseText('Added **Have an exam** for tomorrow under Tasks > To-do.');
      });
      final h3 = _TestHarness(httpClient: mockNormal);
      h3.secrets.setTestOverrides(geminiKey: 'AIzaTestKey123456');

      final f3 = await h3.agent.processMessage(
        userMessage: 'I have an exam tomorrow, add it',
      );
      final saved3 = await h3.db.listTodos();
      expect(saved3.length, 1);
      expect(f3.actionType, 'open_tasks');
      expect(f3.secondaryActionType, 'undo_todo');
      expect(await h3.agent.undoCreatedTodo(saved3.first.id), isTrue);
      expect(await h3.db.listTodos(), isEmpty);
    });
  });

  group('v2.0.5 Addendum Phase C - UI Fixes', () {
    testWidgets('Replay Welcome Guide prefills name & pronunciation and 1.3x scale shows Pronunciation (optional) without clipping',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final h = _TestHarness();
      h.secrets.setTestOverrides(geminiKey: 'AIzaTestKey123456');
      await h.settings.completeOnboarding(
        name: 'Sakuta',
        pronunciation: 'Sah-koo-tah',
      );
      await h.settings.replayOnboarding();

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: h.wrap(const OnboardingScreen()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      // Page 1 -> Continue
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      // Page 2 -> Prefilled name & pronunciation, full label rendered
      expect(find.text('Sakuta'), findsOneWidget);
      expect(find.text('Sah-koo-tah'), findsOneWidget);
      expect(find.text('Pronunciation (optional)'), findsOneWidget);
      // Verify Google Calendar / Sign-In remain hidden without client id
      expect(find.text('Use my Google Calendar'), findsNothing);
      expect(find.text('Continue with Google'), findsNothing);
    });

    testWidgets('HomeScreen Recent Activity strips markdown cleanly and opens chat on tap',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final h = _TestHarness();
      final conv = await h.db.createConversation();
      await h.db.addMessage(
        conversationId: conv.id,
        message: ChatMessage(
          id: 'u1',
          text: 'I have an exam tomorrow',
          isUser: true,
          timestamp: DateTime.now(),
        ),
      );
      await h.db.addMessage(
        conversationId: conv.id,
        message: ChatMessage(
          id: 'b1',
          text: '### Added\n- **Have an exam** — Tomorrow',
          isUser: false,
          timestamp: DateTime.now(),
        ),
      );
      await h.chat.refreshConversations();

      int? tappedTab;
      await tester.pumpWidget(
        h.wrap(HomeScreen(onNavigateTab: (i, {bool openCreateTask = false}) {
          tappedTab = i;
        })),
      );
      await tester.pump(const Duration(milliseconds: 250));

      await tester.scrollUntilVisible(
        find.text('I have an exam tomorrow'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Recent Activity'), findsOneWidget);
      expect(find.text('Added Have an exam — Tomorrow'), findsOneWidget);
      expect(find.textContaining('###'), findsNothing);
      expect(find.textContaining('**'), findsNothing);
      await tester.ensureVisible(find.text('I have an exam tomorrow'));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.tap(find.text('I have an exam tomorrow'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(tappedTab, 1);
    });

    testWidgets('SettingsScreen Default To-do Reminder and Pronunciation label render cleanly at 1.3x',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final h = _TestHarness();
      await h.settings.completeOnboarding(name: 'Alex', pronunciation: 'Al-ex');

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: h.wrap(const SettingsScreen()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.text('Profile'));
      await tester.pumpAndSettle();
      expect(find.text('Default To-do Reminder'), findsOneWidget);
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      expect(find.text('Pronunciation (optional)'), findsOneWidget);
    });
  });

  group('v2.0.6 Phase 4 - Connections 1.4x, Replay Guide, Name Casing & Merged Today Card', () {
    test('normalizeDisplayName tidies ALL-CAPS and all-lowercase names while preserving mixed case',
        () {
      expect(SettingsProvider.normalizeDisplayName('  JORDAN  '), 'Jordan');
      expect(SettingsProvider.normalizeDisplayName('jordan'), 'Jordan');
      expect(SettingsProvider.normalizeDisplayName('McDonald'), 'McDonald');
      expect(SettingsProvider.normalizeDisplayName('DeShawn'), 'DeShawn');
      expect(SettingsProvider.normalizeDisplayName('alex   DeShawn'), 'Alex DeShawn');
      expect(SettingsProvider.normalizeDisplayName('SAKUTA'), 'Sakuta');
    });

    testWidgets('SettingsScreen renders Connections & About without overflow at 1.4x text scale in light and dark mode',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final h = _TestHarness();
      await h.secrets.initialize();
      await h.secrets.saveGeminiApiKey('AIzaScaleTestKey1234');
      await h.secrets.saveElevenLabsApiKey('sk_ScaleVoiceKey5678');
      await h.secrets.saveLinkedAccounts(
        gmailAddress: 'alex.long.address@gmail.com',
        gmailAppPassword: 'abcdabcdabcdabcd',
      );
      await h.settings.completeOnboarding(name: 'JORDAN');
      expect(h.settings.userName, 'Jordan');

      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        await h.settings.setThemeMode(mode);
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.4)),
            child: h.wrap(SettingsScreen(key: ValueKey(mode))),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);

        await tester.scrollUntilVisible(
          find.text('Connections'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Connections'));
        await tester.pumpAndSettle();
        expect(find.text('AI (Gemini)'), findsOneWidget);
        expect(find.text('AIza••••1234'), findsOneWidget);
        expect(find.text('sk_S••••5678'), findsOneWidget);
        expect(find.text('Connected'), findsWidgets);
        await tester.scrollUntilVisible(
          find.text('alex.long.address@gmail.com'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('alex.long.address@gmail.com'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pageBack();
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.text('Updates & About'),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(find.text('Updates & About'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Updates & About'));
        await tester.pumpAndSettle();
        expect(find.text('Check for updates'), findsOneWidget);
        expect(find.byTooltip('More options'), findsOneWidget);
        await tester.tap(find.byTooltip('More options'));
        await tester.pumpAndSettle();
        expect(find.text('Replay Welcome Guide'), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.pageBack();
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }
    });

    testWidgets('Replay Welcome Guide shows Connected with Change option and keeps Continue enabled for AI and Voice',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final h = _TestHarness();
      await h.secrets.initialize();
      await h.secrets.saveGeminiApiKey('AIzaReplayConnected99');
      await h.secrets.saveElevenLabsApiKey('sk_ReplayTest88');
      await h.settings.completeOnboarding(name: 'Alex');
      await h.settings.replayOnboarding();

      await tester.pumpWidget(h.wrap(const OnboardingScreen()));
      await tester.pump(const Duration(milliseconds: 300));

      // Page 1 (Welcome) -> Page 2 (Name) -> Page 3 (AI)
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(find.text('Connect your AI'), findsOneWidget);
      expect(find.text('Connected'), findsOneWidget);
      expect(find.text('Change'), findsOneWidget);
      // Continue stays enabled without re-entering key -> Page 4 (Calendar)
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('See your day at a glance'), findsOneWidget);

      // Page 4 -> Page 5 (Email) -> Page 6 (Voice)
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Give Iky a voice (optional)'), findsOneWidget);
      expect(find.text('Connected'), findsOneWidget);
      expect(find.text('Change'), findsOneWidget);
      expect(find.text('Alice'), findsOneWidget);
      expect(find.text('Lily'), findsOneWidget);
      expect(find.text('Sarah'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('HomeScreen merges Today and Today Routines into a single Today card',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final h = _TestHarness();
      await h.tasks.addTodo(
        title: 'Submit assignment',
        dueDate: DateFormat('yyyy-MM-dd').format(DateTime.now()),
        dueTime: '17:00',
      );
      await h.tasks.addTask({
        'title': 'Evening Walk',
        'schedule_type': 'daily',
        'time_of_day': '18:30',
        'task_type': 'reminder',
      });

      await tester.pumpWidget(h.wrap(const HomeScreen()));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.scrollUntilVisible(
        find.text('Today'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Today'), findsOneWidget);
      expect(find.text("Today's Routines"), findsNothing);
      expect(find.text('Submit assignment'), findsOneWidget);
      expect(find.text('Evening Walk'), findsOneWidget);
    });

    testWidgets('Dev build first-run onboarding skips Gemini and voice key steps while keeping Alice/Lily/Sarah selectable',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final h = _TestHarness();
      h.secrets.setTestOverrides(
        geminiKey: 'AIzaDevBakedKey123456',
        elevenLabsKey: 'sk_DevBakedVoiceKey123',
        devBuildWithKeys: true,
      );
      expect(h.secrets.hasGemini, isTrue);
      expect(h.secrets.hasElevenLabs, isTrue);

      await tester.pumpWidget(h.wrap(const OnboardingScreen()));
      await tester.pump(const Duration(milliseconds: 300));

      // Page 0 Welcome -> Page 1 Name
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'Jordan');
      await tester.pump();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      // Should skip Connect your AI and land on Calendar
      expect(find.text('Connect your AI'), findsNothing);
      expect(find.text('See your day at a glance'), findsOneWidget);

      // Calendar -> Email -> Voice
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(find.text("Choose Iky's voice"), findsOneWidget);
      expect(find.text('Open ElevenLabs'), findsNothing);
      expect(find.text('Needs key'), findsNothing);
      expect(find.text('Alice'), findsOneWidget);
      expect(find.text('Lily'), findsOneWidget);
      expect(find.text('Sarah'), findsOneWidget);
      await tester.tap(find.text('Lily'));
      await tester.pump();
      expect(h.voice.selectedVoiceProfile.name, 'Lily');
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('All primary screens render cleanly without overflow at 1.3x font scale in light and dark themes',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final h = _TestHarness();
      await h.settings.completeOnboarding(
        name: 'Alex',
        pronunciation: 'Al-ex',
      );
      h.secrets.setTestOverrides(
        geminiKey: 'AIzaLayoutScaleKey99',
        elevenLabsKey: 'sk_LayoutScaleVoice99',
      );
      await h.tasks.addTodo(
        title: 'Prepare design review slides',
        dueDate: DateFormat('yyyy-MM-dd').format(DateTime.now()),
        dueTime: '14:30',
      );
      await h.tasks.addTask({
        'title': 'Morning standup reminder',
        'schedule_type': 'daily',
        'time_of_day': '09:00',
        'task_type': 'reminder',
      });
      await h.db.upsertMemory(
        text: 'Prefers brief morning updates',
        category: 'preference',
        source: 'explicit',
      );

      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        tester.view.physicalSize = const Size(1080, 2220);
        tester.view.devicePixelRatio = 3.0; // 360dp x 740dp logical phone

        // 1. MainNavigation + switching to Settings verifies "Settings" tab label fits at 1.3x
        await tester.pumpWidget(
          h.wrap(const MainNavigation(), themeMode: mode, textScale: 1.3),
        );
        await tester.pump(const Duration(milliseconds: 350));
        expect(tester.takeException(), isNull);
        final homeScrollView =
            find.byKey(const PageStorageKey<String>('home_scroll'));
        final homeScrollable = homeScrollView.evaluate().isNotEmpty
            ? find
                .descendant(
                  of: homeScrollView,
                  matching: find.byType(Scrollable),
                )
                .first
            : find.byType(Scrollable).first;
        // Reset Home scroll offset between theme passes (PageStorage persists across
        // h.wrap MaterialApp rebuilds), then scroll down so Quick Actions & Today are
        // verified even during 6-11 AM when the morning nudge card pushes them down.
        tester.state<ScrollableState>(homeScrollable).position.jumpTo(0);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.scrollUntilVisible(
          find.text('Quick Actions'),
          120,
          scrollable: homeScrollable,
        );
        expect(find.text('Quick Actions'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Today'),
          200,
          scrollable: homeScrollable,
        );
        expect(find.text('Today'), findsOneWidget);

        await tester.tap(find.byIcon(Icons.settings_rounded));
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('Settings'), findsWidgets);
        expect(tester.takeException(), isNull);

        // 2. ChatScreen
        await tester.pumpWidget(
          h.wrap(const ChatScreen(), themeMode: mode, textScale: 1.3),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('Iky'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // 3. TasksScreen (To-do & Routines)
        await tester.pumpWidget(
          h.wrap(const TasksScreen(), themeMode: mode, textScale: 1.3),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Routines'));
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);

        // 4. MemoryScreen & ChatHistoryScreen
        await tester.pumpWidget(
          h.wrap(const MemoryScreen(), themeMode: mode, textScale: 1.3),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(
          h.wrap(const ChatHistoryScreen(), themeMode: mode, textScale: 1.3),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);

        // 5. SettingsScreen full scroll
        await tester.pumpWidget(
          h.wrap(const SettingsScreen(), themeMode: mode, textScale: 1.3),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 6. OnboardingScreen Name step
        await tester.pumpWidget(
          h.wrap(const OnboardingScreen(), themeMode: mode, textScale: 1.3),
        );
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();
        expect(find.text('Pronunciation (optional)'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    test('DiagnosticLogService migrates legacy preferences, redacts secrets, and clears cleanly',
        () async {
      final legacyPref = const ['iky', 'hidden', 'diag', 'logs', 'v2'].join('_');
      final sampleToken = ['AIza', 'TEST_Sample12345678901234567890'].join();
      SharedPreferences.setMockInitialValues({
        legacyPref: <String>[
          '2026-12-10T10:00:00.000|Auth|Test key $sampleToken',
        ],
      });
      final diag = DiagnosticLogService.instance;
      diag.resetStateForTest();
      await diag.initialize();

      expect(diag.entries.length, 1);
      expect(diag.entries.first.category, 'Auth');
      expect(diag.entries.first.message, isNot(contains(sampleToken)));

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(legacyPref), isFalse);
      expect(prefs.getStringList('diagnosticLogs.entries.v2'), isNotEmpty);

      diag.log('Network', 'Reached server');
      expect(diag.entries.first.category, 'Network');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(prefs.getStringList('diagnosticLogs.entries.v2')?.length, 2);

      await diag.clear();
      expect(diag.entries, isEmpty);
      expect(prefs.containsKey('diagnosticLogs.entries.v2'), isFalse);
    });
  });

  group('v2.0.7 Phase 4-7 - Updater, SHA-256, Dedupe, Dev Keys, DB v8, Intro & 1.3x Sub-screens', () {
    test('compareVersionAndBuild handles semantic versions and strictly higher build numbers', () {
      expect(AppUpdaterService.compareVersionAndBuild('2.0.7', 208, 'v2.0.8+209'), lessThan(0));
      expect(AppUpdaterService.compareVersionAndBuild('2.0.7', 208, 'v2.0.7+209'), lessThan(0));
      expect(AppUpdaterService.compareVersionAndBuild('2.0.7', 208, 'v2.0.7+208'), 0);
      expect(AppUpdaterService.compareVersionAndBuild('2.0.7', 208, 'v2.0.6+999'), greaterThan(0));
      expect(AppUpdaterService.parseVersionAndBuild('v2.0.8+209').buildNumber, 209);
    });

    test('downloadAndInstallUpdate verifies SHA-256 and refuses install on mismatch', () async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = await Directory.systemTemp.createTemp('iky_upd_test_');
      addTearDown(() => tempDir.delete(recursive: true));
      final payload = utf8.encode('fake-apk-binary-bytes');
      String servedSha = '0' * 64;
      String? installedPath;

      final client = MockClient((req) async {
        if (req.url.path.endsWith('/releases/latest')) {
          return http.Response(
            jsonEncode({
              'tag_name': 'v2.0.8+209',
              'body': 'Update notes',
              'html_url': 'https://github.com/bhargavakrishna2607/Iky-Bot/releases/tag/v2.0.8',
              'assets': [
                {
                  'name': 'IkyBot-2.0.8-arm64-v8a.apk',
                  'browser_download_url': 'https://example.com/IkyBot-2.0.8-arm64-v8a.apk',
                  'size': payload.length,
                },
                {
                  'name': 'SHA256SUMS.txt',
                  'browser_download_url': 'https://example.com/SHA256SUMS.txt',
                  'size': 120,
                },
              ],
            }),
            200,
          );
        }
        if (req.url.path.endsWith('/SHA256SUMS.txt')) {
          return http.Response('$servedSha  IkyBot-2.0.8-arm64-v8a.apk\n', 200);
        }
        if (req.url.path.endsWith('/IkyBot-2.0.8-arm64-v8a.apk')) {
          return http.Response.bytes(payload, 200);
        }
        return http.Response('{}', 404);
      });

      final updater = AppUpdaterService(
        httpClient: client,
        skipPlatformInit: true,
        versionOverride: '2.0.7',
        buildNumberOverride: 208,
        supportedAbisOverride: const ['arm64-v8a'],
        cacheDirOverride: () async => tempDir,
        canInstallOverride: () async => true,
        installApkOverride: (path) async {
          installedPath = path;
          return true;
        },
      );
      await updater.checkForUpdates(forceRefresh: true);
      expect(updater.hasAvailableUpdate, isTrue);

      // 1. Mismatch must refuse install
      final okMismatch = await updater.downloadAndInstallUpdate();
      expect(okMismatch, isFalse);
      expect(updater.downloadStage, ApkDownloadStage.error);
      expect(updater.downloadError, contains('checksum'));
      expect(installedPath, isNull);

      // 2. Real matching checksum must pass and invoke installer
      servedSha = sha256.convert(payload).toString();
      final okMatch = await updater.downloadAndInstallUpdate();
      expect(okMatch, isTrue);
      expect(updater.downloadStage, ApkDownloadStage.readyToInstall);
      expect(installedPath, isNotNull);
      expect(File(installedPath!).existsSync(), isTrue);
    });

    test('maybeNotifyUpdateAvailable sends at most one notification per version', () async {
      SharedPreferences.setMockInitialValues({});
      String activeTag = 'v2.0.8+209';
      final notified = <String>[];
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/releases/latest')) {
          return http.Response(
            jsonEncode({
              'tag_name': activeTag,
              'body': 'New update',
              'html_url': 'https://github.com/bhargavakrishna2607/Iky-Bot/releases/latest',
              'assets': [],
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });
      final updater = AppUpdaterService(
        httpClient: client,
        versionOverride: '2.0.7',
        buildNumberOverride: 208,
        notifyUpdateOverride: (v) async {
          notified.add(v);
          return true;
        },
      );
      await updater.checkForUpdates(forceRefresh: true);
      expect(await updater.maybeNotifyUpdateAvailable(null), isTrue);
      expect(await updater.maybeNotifyUpdateAvailable(null), isFalse);
      expect(notified, ['2.0.8']);

      activeTag = 'v2.0.9+210';
      await updater.checkForUpdates(forceRefresh: true);
      expect(await updater.maybeNotifyUpdateAvailable(null), isTrue);
      expect(notified, ['2.0.8', '2.0.9']);
    });

    test('importBakedDevKeysIfEmpty sets defaults only when empty and preserves user changes or removal', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final secrets = SecretStoreService();
      await secrets.initialize();

      await secrets.importBakedDevKeysIfEmpty(
        bakedGeminiOverride: 'AIzaBakedDefault1234',
        bakedElevenOverride: 'sk_BakedDefault5678',
      );
      expect(secrets.geminiApiKey, 'AIzaBakedDefault1234');
      expect(secrets.elevenlabsApiKey, 'sk_BakedDefault5678');

      // User replaces Gemini key and removes ElevenLabs key -> re-import must NOT overwrite or resurrect
      await secrets.saveGeminiApiKey('AIzaUserCustom9999');
      await secrets.removeElevenLabsApiKey(reason: 'user_removed');
      await secrets.importBakedDevKeysIfEmpty(
        bakedGeminiOverride: 'AIzaBakedDefault1234',
        bakedElevenOverride: 'sk_BakedDefault5678',
      );
      expect(secrets.geminiApiKey, 'AIzaUserCustom9999');
      expect(secrets.elevenlabsApiKey, isEmpty);
    });

    test('DB v7 to v8 migration preserves tasks, todos, memories, conversations and backfills exchange pair', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({
        SecretStoreService.kDbEncryptionKey: 'test-key',
      });
      const dbDir = '/data/user/0/com.bhargava.iky/databases';
      const dbPath = '$dbDir/iky_bot_encrypted.db';
      final v7File = _FakeSqlDbFile('test-key', version: 7);
      v7File.tables['tasks'] = [
        {
          'id': 't1',
          'title': 'Morning Routine',
          'task_type': 'custom',
          'schedule_type': 'daily',
          'time_of_day': '08:00',
          'days_of_week': '1,2,3,4,5',
          'status': 'active',
          'created_at': '2026-12-10T08:00:00.000',
          'is_completed': 0,
        }
      ];
      v7File.tables['todos'] = [
        {
          'id': 'td1',
          'title': 'Survive 208',
          'done': 0,
          'created_at': '2026-12-10T09:00:00.000',
          'reminder_enabled': 0,
        }
      ];
      v7File.tables['memories'] = [
        {
          'key': 'mem1',
          'id': 'mem1',
          'value': 'Desk is walnut',
          'text': 'Desk is walnut',
          'category': 'fact',
          'created_at': '2026-12-10T09:00:00.000',
          'last_used_at': '2026-12-10T09:00:00.000',
          'updated_at': '2026-12-10T09:00:00.000',
          'source': 'explicit',
          'pinned': 0,
        }
      ];
      v7File.tables['conversations'] = [
        {
          'id': 'c1',
          'title': 'Old title',
          'created_at': '2026-12-10T09:00:00.000',
          'updated_at': '2026-12-10T09:05:00.000',
          'last_message': 'Done!',
          'message_count': 2,
        }
      ];
      v7File.tables['messages'] = [
        {
          'id': 'm1',
          'conversation_id': 'c1',
          'text': 'Remember my desk is walnut',
          'is_user': 1,
          'timestamp': '2026-12-10T09:04:00.000',
        },
        {
          'id': 'm2',
          'conversation_id': 'c1',
          'text': 'Done!',
          'is_user': 0,
          'timestamp': '2026-12-10T09:05:00.000',
        },
      ];

      final db = LocalDbService(secrets: SecretStoreService());
      db.dbDirOverride = () async => dbDir;
      db.fileExistsOverride =
          (path) async => path.replaceAll('\\', '/') == dbPath;
      db.openDatabaseOverride = (
        path, {
        password,
        version,
        onConfigure,
        onCreate,
        onUpgrade,
        onOpen,
        bool readOnly = false,
      }) async {
        final handle = _FakeSqlDatabase(v7File);
        if (v7File.version < (version ?? 8) && onUpgrade != null) {
          await onUpgrade(handle, v7File.version, version ?? 8);
          v7File.version = version ?? 8;
        }
        if (onOpen != null) {
          await onOpen(handle);
        }
        return handle;
      };
      await db.initializeAndSeed();

      expect((await db.listTasks()).map((t) => t.title), ['Morning Routine']);
      expect((await db.listTodos()).map((t) => t.title), ['Survive 208']);
      expect((await db.listMemoryItems()).map((m) => m.text), ['Desk is walnut']);
      final convs = await db.listConversations();
      expect(convs.length, 1);
      expect(convs.first.lastUserMessage, 'Remember my desk is walnut');
      expect(convs.first.lastAssistantMessage, 'Done!');

      // Verify new v8 messages cleanly pair lastUserMessage + lastAssistantMessage
      await db.addMessage(
        conversationId: 'c1',
        message: ChatMessage(
          id: 'm3',
          text: 'What color is my desk?',
          isUser: true,
          timestamp: DateTime(2026, 12, 10, 9, 10),
        ),
      );
      await db.addMessage(
        conversationId: 'c1',
        message: ChatMessage(
          id: 'm4',
          text: 'Your desk is **walnut**.',
          isUser: false,
          timestamp: DateTime(2026, 12, 10, 9, 11),
        ),
      );
      final updatedConvs = await db.listConversations();
      expect(updatedConvs.first.lastUserMessage, 'What color is my desk?');
      expect(updatedConvs.first.lastAssistantMessage, 'Your desk is walnut.');
    });

    testWidgets('IkyIntroOverlay supports tap-to-skip and respects disableAnimations', (tester) async {
      bool done = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: IkyIntroOverlay(
              appReady: true,
              onFinished: () => done = true,
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(done, isFalse);
      await tester.pump(const Duration(milliseconds: 350));
      expect(done, isTrue);

      bool skipped = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: IkyIntroOverlay(
            appReady: true,
            onFinished: () => skipped = true,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 120));
      await tester.tap(find.byType(IkyIntroOverlay));
      await tester.pump();
      expect(skipped, isTrue);
    });

    testWidgets('MainNavigation pill labels & Save new events to calendar picker render cleanly at 1.3x',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      SharedPreferences.setMockInitialValues({});
      final h = _TestHarness();
      h.calendar.retrieveCalendarsOverride = () async => [
            Calendar(
              id: 'cal1',
              name: 'Work & Events Schedule',
              accountName: 'alex.very.long.email@example.com',
              accountType: 'com.google',
              isReadOnly: false,
              isDefault: true,
            ),
            Calendar(
              id: 'cal2',
              name: 'Personal',
              accountName: 'alex.other@gmail.com',
              accountType: 'com.google',
              isReadOnly: false,
              isDefault: false,
            ),
          ];
      await h.settings.completeOnboarding(name: 'Alex');

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: h.wrap(const MainNavigation()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Home'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byIcon(Icons.settings_rounded));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Settings'), findsWidgets);
      expect(tester.takeException(), isNull);

      // Verify Connections -> Save new events to sheet renders sectioned single-line rows cleanly at 1.3x
      await tester.pumpWidget(
        h.wrap(const ConnectionsSettingsScreen(), textScale: 1.3),
      );
      await tester.pumpAndSettle();
      expect(find.text('Connections'), findsWidgets);
      await tester.scrollUntilVisible(
        find.text('Save new events to'),
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await Scrollable.ensureVisible(
        tester.element(find.text('Save new events to')),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save new events to'));
      await tester.pumpAndSettle();
      expect(find.text('alex.very.long.email@example.com'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('plainTextSummary cleans empty, auto-generated, and markdown release notes', () {
      expect(
        AppUpdaterService.plainTextSummary(''),
        AppUpdaterService.fallbackReleaseNotes,
      );
      expect(
        AppUpdaterService.plainTextSummary('   \n  \r\n '),
        AppUpdaterService.fallbackReleaseNotes,
      );
      expect(
        AppUpdaterService.plainTextSummary(
          '**Full Changelog**: https://github.com/bhargavakrishna2607/Iky-Bot/compare/v2.0.6...v2.0.7\nhttps://example.com/raw-link',
        ),
        AppUpdaterService.fallbackReleaseNotes,
      );
      const normalMd = '''
### Added
- **In-App Updater**: faster downloads with [SHA256 verification](https://example.com/sha).
* `Bugfix` for **Full Changelog** links? No, Wait:
  **Full Changelog**: https://github.com/org/repo/compare/v1...v2
1. Cleaner **UI** alignment — read more at https://example.com/docs
---
''';
      final cleaned = AppUpdaterService.plainTextSummary(normalMd, maxLines: 10);
      expect(cleaned, contains('Added'));
      expect(cleaned, contains('In-App Updater: faster downloads with SHA256 verification.'));
      expect(cleaned, contains('Cleaner UI alignment — read more at'));
      expect(cleaned.toLowerCase(), isNot(contains('full changelog')));
      expect(cleaned, isNot(contains('https://')));
      expect(cleaned, isNot(contains('**')));
      expect(cleaned, isNot(contains('`')));
      expect(cleaned, isNot(contains('###')));
    });
  });

  group('v2.0.7 build 209 - Cold Start, Durable Profile, DB .bak & Small Bugs', () {
    testWidgets(
      'Prefs read failure/timeout shows Starting Iky retry screen and never resets to onboarding',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final tempDir = Directory.systemTemp.createTempSync('iky_prof_fail_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final h = _TestHarness();
        final sp = SettingsProvider(
          secrets: h.secrets,
          db: h.db,
          email: h.email,
          calendar: h.calendar,
          voice: h.voice,
          skipPlatformInit: false,
          autoInit: false,
        );
        sp.profileDirOverride = () async => tempDir;
        sp.prefsOverride = () async => throw StateError('prefs disk failure');
        await tester.runAsync(() => sp.initialize());

        expect(sp.initError, isNotNull);
        expect(sp.onboardingDone, isFalse);
        expect(sp.prefsLoaded, isFalse);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<SecretStoreService>.value(value: h.secrets),
              ChangeNotifierProvider<AppUpdaterService>.value(value: h.updater),
              Provider<GeminiAgentService>.value(value: h.agent),
              Provider<LocalDbService>.value(value: h.db),
              Provider<GoogleAuthService>.value(value: h.googleAuth),
              Provider<EmailService>.value(value: h.email),
              Provider<CalendarService>.value(value: h.calendar),
              Provider<BriefingService>.value(value: h.briefing),
              Provider<MemoryService>.value(value: h.memory),
              ChangeNotifierProvider<VoiceService>.value(value: h.voice),
              ChangeNotifierProvider<LocalNotificationService>.value(
                  value: h.notifications),
              ChangeNotifierProvider<SettingsProvider>.value(value: sp),
              ChangeNotifierProvider<TaskProvider>.value(value: h.tasks),
              ChangeNotifierProvider<ChatProvider>.value(value: h.chat),
            ],
            child: const IkyBotApp(skipIntro: true),
          ),
        );
        await tester.pump();
        expect(find.text('Starting Iky...'), findsOneWidget);
        expect(find.text('Retry'), findsOneWidget);
        expect(find.text('Meet Iky'), findsNothing);
      },
    );

    test('Profile survives simulated restart, Prefs wipe via atomic JSON, and DB mirror, while fresh install triggers onboarding',
        () async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = await Directory.systemTemp.createTemp('iky_prof_restart_');
      addTearDown(() => tempDir.delete(recursive: true));
      final h = _TestHarness();

      // Clean fresh state with no marker -> onboardingDone == false
      final fresh = SettingsProvider(
        secrets: h.secrets,
        db: h.db,
        email: h.email,
        calendar: h.calendar,
        voice: h.voice,
        skipPlatformInit: false,
        autoInit: false,
      );
      fresh.profileDirOverride = () async => tempDir;
      await fresh.initialize();
      await fresh.syncDbProfileMirror();
      expect(fresh.prefsLoaded, isTrue);
      expect(fresh.initError, isNull);
      expect(fresh.onboardingDone, isFalse);

      // Complete onboarding & simulate process restart with recreated SettingsProvider
      await fresh.completeOnboarding(name: 'SAMANTHA', pronunciation: 'Sah-man-tha');
      expect(fresh.userName, 'Samantha');
      expect(fresh.onboardingDone, isTrue);

      final restarted = SettingsProvider(
        secrets: h.secrets,
        db: h.db,
        email: h.email,
        calendar: h.calendar,
        voice: h.voice,
        skipPlatformInit: false,
        autoInit: false,
      );
      restarted.profileDirOverride = () async => tempDir;
      await restarted.initialize();
      expect(restarted.onboardingDone, isTrue);
      expect(restarted.userName, 'Samantha');
      expect(restarted.userPronunciation, 'Sah-man-tha');

      // Wipe SharedPreferences -> recovers from atomic JSON backup
      SharedPreferences.setMockInitialValues({});
      final fromJson = SettingsProvider(
        secrets: h.secrets,
        db: h.db,
        email: h.email,
        calendar: h.calendar,
        voice: h.voice,
        skipPlatformInit: false,
        autoInit: false,
      );
      fromJson.profileDirOverride = () async => tempDir;
      await fromJson.initialize();
      expect(fromJson.onboardingDone, isTrue);
      expect(fromJson.userName, 'Samantha');

      // Delete JSON + Prefs -> recovers from encrypted DB mirror
      SharedPreferences.setMockInitialValues({});
      final bakFile = File('${tempDir.path}${Platform.pathSeparator}iky_profile_backup.json');
      if (bakFile.existsSync()) bakFile.deleteSync();
      final fromDb = SettingsProvider(
        secrets: h.secrets,
        db: h.db,
        email: h.email,
        calendar: h.calendar,
        voice: h.voice,
        skipPlatformInit: false,
        autoInit: false,
      );
      fromDb.profileDirOverride = () async => tempDir;
      await fromDb.initialize();
      expect(fromDb.onboardingDone, isFalse);
      await fromDb.syncDbProfileMirror();
      expect(fromDb.onboardingDone, isTrue);
      expect(fromDb.userName, 'Samantha');
    });

    test('DB open failure preserves unreadable DB as .corrupt.<ts> and restores from .bak', () async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = await Directory.systemTemp.createTemp('iky_db_bak_');
      addTearDown(() => tempDir.delete(recursive: true));
      final dbPath = '${tempDir.path}${Platform.pathSeparator}iky_bot_encrypted.db';
      final bakPath = '$dbPath.bak';
      await File(dbPath).writeAsString('corrupt-db-bytes');
      await File(bakPath).writeAsString('good-bak-bytes');

      final bakFileData = _FakeSqlDbFile('test-key', version: 8);
      bakFileData.tables['tasks'] = [
        {
          'id': 't_keep',
          'title': 'Persisted From Bak',
          'description': '',
          'trigger_type': 'time',
          'schedule_type': 'daily',
          'time_of_day': '09:00',
          'is_active': 1,
          'is_completed': 0,
          'task_type': 'custom',
          'created_at': '2026-12-10T09:00:00.000',
        }
      ];

      final secrets = SecretStoreService(
        storageOverride: _ThrowingReadSecureStorage(
          initial: {SecretStoreService.kDbEncryptionKey: 'test-key'},
        ),
      );
      await secrets.initialize();
      final db = LocalDbService(secrets: secrets);
      db.dbDirOverride = () async => tempDir.path;
      // Avoid overwriting .bak before open so .bak stays 'good-bak-bytes'
      bool restoredBakCopiedToDb = false;
      db.copyFileOverride = (from, to) async {
        if (from == bakPath && to == dbPath) {
          await File(to).writeAsString(await File(from).readAsString());
          restoredBakCopiedToDb = true;
        }
      };
      db.openDatabaseOverride = (
        path, {
        password,
        version,
        onConfigure,
        onCreate,
        onUpgrade,
        onOpen,
        bool readOnly = false,
      }) async {
        if (!restoredBakCopiedToDb) {
          throw StateError('Simulated SQLCipher corruption');
        }
        return _FakeSqlDatabase(bakFileData);
      };

      await db.initialize();
      final tasks = await db.listTasks();
      expect(tasks.map((t) => t.title), ['Persisted From Bak']);
      final corruptFiles = tempDir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.contains('.corrupt.'))
          .toList();
      expect(corruptFiles.length, 1);
      expect(await corruptFiles.first.readAsString(), 'corrupt-db-bytes');
    });

    test('Double/concurrent ChatProvider initialize creates only one welcome greeting', () async {
      SharedPreferences.setMockInitialValues({});
      final h = _TestHarness();
      final cp = ChatProvider(
        db: h.db,
        agent: h.agent,
        voiceService: h.voice,
        taskProvider: h.tasks,
        skipPlatformInit: false,
        autoInit: false,
      );
      await Future.wait([cp.initialize(), cp.initialize()]);
      await cp.initialize();
      expect(cp.messages.where((m) => m.id == 'welcome_1').length, 1);
      expect(cp.messages.length, 1);
    });

    test('AppUpdaterService normalizes ABI-split builds (2208->208) and rejects armeabi-v7a on arm64', () {
      expect(AppUpdaterService.normalizeBuildNumber(2208), 208);
      expect(AppUpdaterService.normalizeBuildNumber(1209), 209);
      expect(AppUpdaterService.normalizeBuildNumber(209), 209);

      final updater = AppUpdaterService(
        skipPlatformInit: true,
        versionOverride: '2.0.7',
        buildNumberOverride: 2208,
      );
      expect(updater.buildNumber, '208');
      expect(
        AppUpdaterService.compareVersionAndBuild('2.0.7', 2208, 'v2.0.7+208'),
        0,
      );
      expect(
        AppUpdaterService.compareVersionAndBuild('2.0.7', 2208, 'v2.0.7+209'),
        lessThan(0),
      );

      final v7Only = [
        const ReleaseAsset(
          name: 'IkyBot-2.0.8-armeabi-v7a.apk',
          downloadUrl: 'https://example.com/v7.apk',
        ),
      ];
      expect(
        AppUpdaterService.selectApkAsset(v7Only, ['arm64-v8a', 'armeabi-v7a']),
        isNull,
      );
      expect(
        AppUpdaterService.selectApkAsset(v7Only, ['armeabi-v7a']),
        isNotNull,
      );
    });

    testWidgets('IkyIntroOverlay holds visibly until appReady instead of showing a blank screen', (tester) async {
      bool done = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: IkyIntroOverlay(
            appReady: false,
            duration: const Duration(milliseconds: 200),
            onFinished: () => done = true,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(done, isFalse);
      final opacityWidget = tester.widget<Opacity>(find.byType(Opacity).first);
      expect(opacityWidget.opacity, greaterThan(0.95));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: IkyIntroOverlay(
            appReady: true,
            duration: const Duration(milliseconds: 200),
            onFinished: () => done = true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(done, isTrue);
    });

    testWidgets('SettingsScreen renders large Settings title & 2-line subtitles cleanly at 1.3x', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues({});
      StartupTrace.instance.startProcess();
      StartupTrace.instance.mark('first_interactive_frame');

      final h = _TestHarness();
      await tester.pumpWidget(h.wrap(const SettingsScreen(), textScale: 1.3));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Updates & About'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Updates & About'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Unified Spoken Reminder Pipeline (v2.0.7 build 210)', () {
    test('Chat create_reminder routes through scheduleChatReminder and saves reminder in DB', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      int chatTurn = 0;
      final client = MockClient.streaming((req, _) async {
        if (req.url.path.endsWith('/models')) return _streamModelsJson();
        chatTurn++;
        if (chatTurn == 1) {
          return _streamSseFnCall('create_reminder', {
            'title': 'Take vitamins',
            'due_date': '2030-01-15T09:00:00',
          });
        }
        return _streamSseText('Reminder scheduled for 9:00 AM.');
      });

      final spyNotif = _SpyLocalNotificationService();
      final db = LocalDbService(inMemoryOnly: true);
      await db.initialize();
      final secrets = SecretStoreService(skipPlatformInit: true);
      secrets.setTestOverrides(geminiKey: 'AIzaTestKey123456');
      final googleAuth = GoogleAuthService(secrets, skipPlatformInit: true);
      final email = EmailService(secrets, googleAuth: googleAuth, httpClient: client);
      final cal = CalendarService(secrets, httpClient: client, skipPlatformInit: true);
      final voice = VoiceService(secrets, skipPlatformInit: true, httpClient: client);
      final briefing = BriefingService(db, email, cal);
      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        notifications: spyNotif,
        voice: voice,
        briefing: briefing,
        httpClient: client,
      );

      final res = await agent.processMessage(
        userMessage: 'Set up my morning vitamin check',
      );
      expect(res.reply, contains('Reminder scheduled'));
      expect(spyNotif.scheduledChatTitles, contains('Take vitamins'));
      final rems = await db.listReminders();
      expect(rems.any((r) => r['title'] == 'Take vitamins'), isTrue);
    });

    test('precacheAudioWithRetry retries once on transient error and caches clip for TaskProvider voice badge', () async {
      final tmpDir = Directory.systemTemp.createTempSync('iky_voice_retry_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));

      SharedPreferences.setMockInitialValues({});
      int ttsCalls = 0;
      final client = MockClient((req) async {
        ttsCalls++;
        if (ttsCalls == 1) {
          return http.Response('transient', 503);
        }
        return http.Response.bytes(Uint8List.fromList(List<int>.filled(256, 7)), 200);
      });

      final secrets = SecretStoreService(skipPlatformInit: true);
      secrets.setTestOverrides(elevenLabsKey: 'test-elevenlabs-key-for-mock');
      final voice = VoiceService(
        secrets,
        skipPlatformInit: true,
        httpClient: client,
        cacheDirectoryOverride: tmpDir,
      );
      final res = await voice.precacheAudioWithRetry(
        'Reminder: Take vitamins.',
        timeout: const Duration(seconds: 3),
        maxAttempts: 2,
      );

      expect(res.audioPath, isNotNull);
      expect(res.statusCode, 200);
      expect(ttsCalls, 2);
      expect(voice.isClipCachedSync('Reminder: Take vitamins.'), isTrue);

      final db = LocalDbService(inMemoryOnly: true);
      await db.initialize();
      final tp = TaskProvider(db: db, voiceService: voice, skipAutoLoad: true);
      await tp.addTask({
        'title': 'Take vitamins',
        'trigger_type': 'time',
        'schedule_type': 'daily',
        'time_of_day': '09:00',
      });
      expect(tp.isReminderVoiceReady('Take vitamins'), isTrue);
      expect(tp.isReminderVoiceReady('Uncached alert'), isFalse);

      // Verify persistent failure returns plain reason
      final failVoice = VoiceService(
        secrets,
        skipPlatformInit: true,
        httpClient: MockClient((_) async => http.Response('quota', 429)),
      );
      final failRes = await failVoice.precacheAudioWithRetry(
        'Will fail audio',
        timeout: const Duration(seconds: 3),
        maxAttempts: 1,
      );
      expect(failRes.audioPath, isNull);
      expect(failRes.reason, isNotEmpty);
    });

    testWidgets('TaskCard renders Voice ready / Voice missing badge on active time routines', (tester) async {
      final h = _TestHarness();
      final task = ScheduledTask(
        id: 't_voice_1',
        title: 'Stretch break',
        description: 'Move around for 2 minutes',
        triggerType: 'time',
        scheduleType: 'daily',
        timeOfDay: '15:00',
        isActive: true,
      );
      await tester.pumpWidget(
        h.wrap(
          Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: TaskCard(task: task),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Stretch break'), findsOneWidget);
      expect(find.text('Voice missing'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('NotificationsSettingsScreen renders 9-point Reminder voice check, 30s test & Last reminder at 1.3x', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues({});

      const sysChannel = MethodChannel('iky/system');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(sysChannel, (call) async {
        if (call.method == 'getReminderVoiceChecklist') {
          return <String, dynamic>{
            'manufacturer': 'Xiaomi',
            'model': 'TestPhone',
            'sdkInt': 34,
            'ringerMode': 1,
            'alarmVolume': 5,
            'alarmMax': 7,
            'dndFilter': 1,
            'batteryIgnored': false,
            'exactAlarms': true,
            'notificationsEnabled': true,
            'channelImportance': 4,
          };
        }
        if (call.method == 'getLastReminderStatus') {
          return <String, dynamic>{
            'status': 'spoke',
            'reason': 'Spoke aloud via alarm channel',
            'timestamp': 1765670000000,
          };
        }
        return true;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(sysChannel, null);
      });

      final h = _TestHarness();
      await tester.pumpWidget(
        h.wrap(const NotificationsSettingsScreen(), textScale: 1.3),
      );
      await tester.pumpAndSettle();

      expect(find.text('Test now'), findsOneWidget);
      expect(find.textContaining('things to fix'), findsOneWidget);
      await tester.tap(find.textContaining('things to fix'));
      await tester.pumpAndSettle();
      expect(find.text('Ringer mode'), findsOneWidget);
      expect(find.text('Battery optimization'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Last reminder: Spoke aloud'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Last reminder: Spoke aloud'), findsOneWidget);
      expect(find.text('Voice key'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('v2.0.8 Release Updater & Dev-to-Public Key Preservation', () {
    test('Manual Check for updates bypasses 6h cache, handles v2.0.8 JSON across 208/210/211, picks arm64 & enforces SHA256SUMS.txt', () async {
      final tmpDir = Directory.systemTemp.createTempSync('iky_v208_updater_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));

      final fakeArm64Bytes = Uint8List.fromList(List<int>.generate(64, (i) => i + 1));
      final goodSha = sha256.convert(fakeArm64Bytes).toString();
      final badSha = 'f' * 64;
      String activeSums = '$goodSha  IkyBot-2.0.8-arm64-v8a.apk\n${'0' * 64}  IkyBot-2.0.8-armeabi-v7a.apk\n';

      final v208Json = {
        'tag_name': 'v2.0.8',
        'name': 'Iky v2.0.8',
        'html_url': 'https://github.com/bhargavakrishna2607/Iky-Bot/releases/tag/v2.0.8',
        'body': '- Faster app start\n- Setup stays saved\n- Spoken reminders with voice and message together',
        'assets': [
          {
            'name': 'IkyBot-2.0.8-arm64-v8a.apk',
            'browser_download_url': 'https://example.invalid/IkyBot-2.0.8-arm64-v8a.apk',
            'size': fakeArm64Bytes.length,
          },
          {
            'name': 'IkyBot-2.0.8-armeabi-v7a.apk',
            'browser_download_url': 'https://example.invalid/IkyBot-2.0.8-armeabi-v7a.apk',
            'size': 32,
          },
          {
            'name': 'SHA256SUMS.txt',
            'browser_download_url': 'https://example.invalid/SHA256SUMS.txt',
            'size': activeSums.length,
          },
        ],
      };

      // Seed fresh (< 1h old) 2.0.7 cache to prove silent check uses cache while manual Check bypasses it
      final now = DateTime(2026, 12, 14, 18, 0);
      final cached207Json = jsonEncode({
        'tag_name': 'v2.0.7',
        'body': 'Older release',
        'assets': [],
      });
      SharedPreferences.setMockInitialValues({
        'iky_updater_cached_json': cached207Json,
        'iky_updater_cached_status': 200,
        'iky_updater_cached_at_ms':
            now.subtract(const Duration(minutes: 30)).millisecondsSinceEpoch,
      });

      int apiCalls = 0;
      final requestedAssets = <String>[];
      final client = MockClient((req) async {
        final u = req.url.toString();
        if (u.endsWith('/releases/latest')) {
          apiCalls++;
          return http.Response(jsonEncode(v208Json), 200);
        }
        if (u.endsWith('/SHA256SUMS.txt')) {
          return http.Response(activeSums, 200);
        }
        if (u.endsWith('/IkyBot-2.0.8-arm64-v8a.apk')) {
          requestedAssets.add('arm64-v8a');
          return http.Response.bytes(fakeArm64Bytes, 200);
        }
        if (u.endsWith('/IkyBot-2.0.8-armeabi-v7a.apk')) {
          requestedAssets.add('armeabi-v7a');
          return http.Response.bytes([1, 2, 3], 200);
        }
        return http.Response('not found', 404);
      });

      // 1. Installed 2.0.7+208 (raw split 2208) -> silent uses cache (upToDate), manual bypasses cache -> updateAvailable (v2.0.8)
      final u208 = AppUpdaterService(
        versionOverride: '2.0.7',
        buildNumberOverride: 2208,
        apiUrlOverride: AppUpdaterService.latestReleaseApiUrl,
        httpClient: client,
        supportedAbisOverride: const ['arm64-v8a', 'armeabi-v7a'],
        nowOverride: () => now,
      );
      await u208.initialize();
      expect(u208.buildNumber, '208');
      expect(await u208.checkForUpdates(forceRefresh: false), UpdateCheckStatus.upToDate);
      expect(apiCalls, 0);

      expect(await u208.checkForUpdates(forceRefresh: true), UpdateCheckStatus.updateAvailable);
      expect(apiCalls, 1);
      expect(u208.latestRelease?.version, '2.0.8');

      // 2. Installed 2.0.7+210 (dev arm64 build) -> offered v2.0.8 + selects arm64-v8a + validates SHA256SUMS.txt
      final installedPaths = <String>[];
      final u210 = AppUpdaterService(
        skipPlatformInit: true,
        versionOverride: '2.0.7',
        buildNumberOverride: 210,
        httpClient: client,
        supportedAbisOverride: const ['arm64-v8a', 'armeabi-v7a'],
        cacheDirOverride: () async => tmpDir,
        canInstallOverride: () async => true,
        installApkOverride: (path) async {
          installedPaths.add(path);
          return true;
        },
      );
      expect(await u210.checkForUpdates(forceRefresh: true), UpdateCheckStatus.updateAvailable);
      expect(u210.latestRelease?.version, '2.0.8');
      final okDownload = await u210.downloadAndInstallUpdate();
      expect(okDownload, isTrue);
      expect(requestedAssets, ['arm64-v8a']);
      expect(installedPaths.single, endsWith('IkyBot-2.0.8-arm64-v8a.apk'));

      // 3. Mismatch in SHA256SUMS.txt refuses install
      activeSums = '$badSha  IkyBot-2.0.8-arm64-v8a.apk\n';
      installedPaths.clear();
      final uMismatch = AppUpdaterService(
        skipPlatformInit: true,
        versionOverride: '2.0.7',
        buildNumberOverride: 210,
        httpClient: client,
        supportedAbisOverride: const ['arm64-v8a'],
        cacheDirOverride: () async => tmpDir,
        canInstallOverride: () async => true,
        installApkOverride: (path) async {
          installedPaths.add(path);
          return true;
        },
      );
      await uMismatch.checkForUpdates(forceRefresh: true);
      expect(await uMismatch.downloadAndInstallUpdate(), isFalse);
      expect(uMismatch.downloadStage, ApkDownloadStage.error);
      expect(uMismatch.downloadError, contains('checksum'));
      expect(installedPaths, isEmpty);

      // 4. Installed 2.0.8+211 (raw split 2211 arm64 & 1211 armv7) -> normalized 211 & upToDate
      final u211Arm64 = AppUpdaterService(
        skipPlatformInit: true,
        versionOverride: '2.0.8',
        buildNumberOverride: 2211,
        httpClient: client,
      );
      expect(u211Arm64.buildNumber, '211');
      expect(AppUpdaterService.normalizeBuildNumber(1211), 211);
      expect(await u211Arm64.checkForUpdates(forceRefresh: true), UpdateCheckStatus.upToDate);
    });

    test('Dev build imports Gemini and ElevenLabs keys into FlutterSecureStorage so public update preserves both keys', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});

      // Simulate dev build startup writing baked keys into Keystore
      final devStore = SecretStoreService();
      await devStore.initialize();
      await devStore.importBakedDevKeysIfEmpty(
        bakedGeminiOverride: 'AIzaTestKey123456',
        bakedElevenOverride: 'test-eleven-dev-key-1234',
      );
      expect(devStore.hasGemini, isTrue);
      expect(devStore.hasElevenLabs, isTrue);

      // Simulate installing PUBLIC v2.0.8 APK (zero compile-time keys) over the same Keystore & Prefs
      final publicStore = SecretStoreService();
      await publicStore.initialize();
      expect(publicStore.hasGemini, isTrue);
      expect(publicStore.hasElevenLabs, isTrue);
      expect(
        await publicStore.readSecret(SecretKeyType.geminiApiKey),
        'AIzaTestKey123456',
      );
      expect(
        await publicStore.readSecret(SecretKeyType.elevenLabsApiKey),
        'test-eleven-dev-key-1234',
      );
    });
  });

  group('v2.0.9 Part 1 - Safety Net, Upgrade Self-Check & What\'s New', () {
    test('Migrating 2.0.8 (v8) fixture creates max-2 app-private backups, preserves all data, and auto-restores old schema on migration failure', () async {
      final rootDir = Directory.systemTemp.createTempSync('iky_p1_mig_');
      addTearDown(() => rootDir.deleteSync(recursive: true));
      final backupsDir = Directory('${rootDir.path}/backups')..createSync();
      final profileFile = File('${rootDir.path}/iky_profile_backup.json')
        ..writeAsStringSync('{"user_name":"Alex","onboarding_done":true}');

      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({
        SecretStoreService.kDbEncryptionKey: 'test-key',
      });

      final dbDir = '${rootDir.path}/databases';
      Directory(dbDir).createSync(recursive: true);
      final dbPath = '$dbDir/iky_bot_encrypted.db'.replaceAll('\\', '/');

      // Create a 2.0.8 (build 211) v8 fixture DB containing every table type
      final fileMap = <String, _FakeSqlDbFile>{};
      final v8 = _FakeSqlDbFile('test-key', version: 8);
      v8.tables['todos'] = [
        {'id': 'td_208', 'title': 'Buy filters', 'done': 0, 'created_at': '2026-12-14T10:00:00', 'reminder_enabled': 1},
      ];
      v8.tables['tasks'] = [
        {'id': 'tk_208', 'title': 'Standup', 'description': '', 'trigger_type': 'time', 'schedule_type': 'daily', 'time_of_day': '09:30', 'is_active': 1, 'is_completed': 0, 'task_type': 'automation', 'created_at': '2026-12-14T08:00:00'},
      ];
      v8.tables['reminders'] = [
        {'id': 'rem_208', 'title': 'CDA Lab follow-up', 'due_date': '2026-12-15', 'is_completed': 0, 'created_at': '2026-12-14T08:00:00'},
      ];
      v8.tables['memories'] = [
        {'key': 'coffee', 'id': 'coffee', 'value': 'Black coffee', 'text': 'Likes black coffee', 'category': 'preference', 'created_at': '2026-12-14T08:00:00', 'last_used_at': '2026-12-14T08:00:00', 'updated_at': '2026-12-14T08:00:00', 'source': 'explicit', 'pinned': 1},
      ];
      v8.tables['conversations'] = [
        {'id': 'c_208', 'title': 'Morning chat', 'last_message': 'Hi', 'message_count': 2, 'created_at': '2026-12-14T08:00:00', 'updated_at': '2026-12-14T08:01:00'},
      ];
      v8.tables['messages'] = [
        {'id': 'm_1', 'conversation_id': 'c_208', 'is_user': 1, 'text': 'Hi', 'timestamp': '2026-12-14T08:00:00'},
        {'id': 'm_2', 'conversation_id': 'c_208', 'is_user': 0, 'text': 'Hello!', 'timestamp': '2026-12-14T08:01:00'},
      ];
      fileMap[dbPath] = v8;
      File(dbPath).writeAsStringSync('encrypted-v8');

      bool throwOnUpgrade = false;
      final db = LocalDbService(secrets: SecretStoreService());
      db.dbDirOverride = () async => dbDir;
      db.backupDirOverride = () async => backupsDir;
      db.profileBackupFileOverride = () async => profileFile;
      db.dbVersionOverride = 9;
      db.fileExistsOverride = (p) async =>
          p.replaceAll('\\', '/') == dbPath.replaceAll('\\', '/') ||
          File(p).existsSync();
      db.copyFileOverride = (from, to) async {
        final fKey = from.replaceAll('\\', '/');
        final tKey = to.replaceAll('\\', '/');
        if (fileMap.containsKey(fKey)) {
          final src = fileMap[fKey]!;
          final cloned = _FakeSqlDbFile(src.password, version: src.version);
          src.tables.forEach((k, rows) {
            cloned.tables[k] = rows.map((r) => Map<String, dynamic>.from(r)).toList();
          });
          fileMap[tKey] = cloned;
        }
        if (File(from).existsSync()) {
          File(to).parent.createSync(recursive: true);
          File(from).copySync(to);
        }
      };
      db.renameFileOverride = (from, to) async {
        final fKey = from.replaceAll('\\', '/');
        final tKey = to.replaceAll('\\', '/');
        if (fileMap.containsKey(fKey)) {
          fileMap[tKey] = fileMap.remove(fKey)!;
        }
        if (File(from).existsSync()) {
          File(from).renameSync(to);
        }
      };
      db.openDatabaseOverride = (
        path, {
        password,
        version,
        readOnly = false,
        onConfigure,
        onCreate,
        onUpgrade,
        onOpen,
      }) async {
        final norm = path.replaceAll('\\', '/');
        final f = fileMap.putIfAbsent(norm, () => _FakeSqlDbFile(password, version: 8));
        final handle = _FakeSqlDatabase(f);
        if (f.version < (version ?? 8) && onUpgrade != null) {
          await onUpgrade(handle, f.version, version ?? 8);
          if (throwOnUpgrade) {
            throw StateError('Simulated migration failure');
          }
          f.version = version ?? f.version;
        }
        if (onOpen != null) await onOpen(handle);
        return handle;
      };

      // Simulate failing migration first: old file renamed .failed.<ts>, backup restored on v8 with zero data loss!
      throwOnUpgrade = true;
      await db.initialize();
      expect(db.openedOnOldSchema, isTrue);
      expect(db.lastUpgradeCheck?.preserved, isTrue);
      expect(db.lastUpgradeCheck?.summaryLine, 'Upgrade check: all data preserved');
      final countsAfterFallback = await db.readDataSummaryCounts();
      expect(countsAfterFallback.todos, 1);
      expect(countsAfterFallback.routines, 1);
      expect(countsAfterFallback.reminders, 1);
      expect(countsAfterFallback.memories, 1);
      expect(countsAfterFallback.conversations, 1);
      expect(countsAfterFallback.messages, 2);
      expect(
        Directory(dbDir).listSync().any((e) => e.path.contains('.failed.')),
        isTrue,
      );

      // Now run clean upgrade 3 times and verify backups folder retains at most 2 snapshots
      await db.close();
      throwOnUpgrade = false;
      for (int i = 0; i < 3; i++) {
        await Future.delayed(const Duration(milliseconds: 5));
        v8.version = 8;
        fileMap[dbPath.replaceAll('\\', '/')] = v8;
        await db.initialize();
        await db.close();
      }
      final backupFolders = backupsDir.listSync().whereType<Directory>().toList();
      expect(backupFolders.length, lessThanOrEqualTo(2));
      expect(
        File('${backupFolders.first.path}/iky_profile_backup.json').existsSync(),
        isTrue,
      );
    });

    testWidgets('What\'s new in 2.0.9 shows once ONLY after update, supports swipe/Try it/Skip, and reopens from Updates & About', (tester) async {
      // 1. Fresh install must NEVER show What's new
      SharedPreferences.setMockInitialValues({'iky_onboarding_done': false});
      final freshUpdater = AppUpdaterService(versionOverride: '2.0.9', buildNumberOverride: 212);
      await freshUpdater.initialize();
      expect(freshUpdater.shouldShowWhatsNew, isFalse);

      // 2. Update from 2.0.8 -> 2.0.9 triggers What's new once, then remembers it
      SharedPreferences.setMockInitialValues({
        'iky_onboarding_done': true,
        'iky_last_seen_app_version': '2.0.8',
      });
      final upgradedUpdater = AppUpdaterService(versionOverride: '2.0.9', buildNumberOverride: 212);
      await upgradedUpdater.initialize();
      expect(upgradedUpdater.shouldShowWhatsNew, isTrue);
      await upgradedUpdater.markWhatsNewSeen();

      final secondLaunchUpdater = AppUpdaterService(versionOverride: '2.0.9', buildNumberOverride: 212);
      await secondLaunchUpdater.initialize();
      expect(secondLaunchUpdater.shouldShowWhatsNew, isFalse);

      // 3. Swipeable full-screen WhatsNewScreen with Try it + Skip + Got it
      final manifest = WhatsNewManifest.parseJson('''
        {
          "version": "2.0.9",
          "title": "What's new in 2.0.9",
          "highlights": [
            {"id": "live", "icon": "mic", "title": "Iky Live", "description": "Talk hands-free.", "tryItLabel": "Open Iky Live", "tryItAction": "open_live"},
            {"id": "rem", "icon": "notifications", "title": "Reminders that stay deleted", "description": "No ghosts.", "tryItAction": null}
          ]
        }
      ''');
      String? triedAction;
      final h = _TestHarness();
      await tester.pumpWidget(
        h.wrap(
          WhatsNewScreen(
            manifest: manifest,
            onTryItAction: (act) => triedAction = act,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text("What's new in 2.0.9"), findsOneWidget);
      expect(find.text('Iky Live'), findsOneWidget);
      expect(find.text('Skip'), findsOneWidget);
      expect(find.text('Got it'), findsOneWidget);

      await tester.tap(find.text('Open Iky Live'));
      await tester.pumpAndSettle();
      expect(triedAction, 'open_live');

      // 4. Re-openable from Updates & About
      await tester.pumpWidget(h.wrap(const UpdatesAboutScreen()));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text("What's new"),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text("What's new"), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('v2.0.9 Part 2 - Unified Reminders, Tombstones, Orphan Reconcile & Memory Guard', () {
    test('Deleted reminders stay tombstoned, SafetyNet & snoozes purge cleanly, duplicates are suppressed & reconcile cancels orphans', () async {
      SharedPreferences.setMockInitialValues({});
      final db = LocalDbService(inMemoryOnly: true);
      await db.initialize();

      // Create across all 3 reminder types
      final remRes = await db.createReminder(
        title: 'CDA Lab follow-up',
        dueDate: '2026-12-16 09:00',
      );
      final remId = (remRes['reminder'] as Map)['id'].toString();
      final task = await db.createTask(
        title: 'Hydration check',
        triggerType: 'time',
        scheduleType: 'daily',
        timeOfDay: '11:00',
      );
      final todo = await db.createTodo(
        title: 'Pay bill',
        dueDate: '2026-12-16',
        reminderEnabled: true,
        reminderTime: '09:00',
      );

      expect(await db.isReminderAllowedToFire(remId), isTrue);
      expect(await db.isReminderAllowedToFire(task.id), isTrue);
      expect(await db.isReminderAllowedToFire(todo!.id), isTrue);

      // Seed SafetyNet including an orphan and snooze entry
      final prefs = await SharedPreferences.getInstance();
      final futureMs = DateTime.now().add(const Duration(minutes: 30)).millisecondsSinceEpoch;
      await prefs.setString(
        ikySafetyNetRemindersKey,
        jsonEncode({
          remId: {'alarm_id': 300001, 'fire_at_ms': futureMs, 'fired': false, 'params': {'task_id': remId}},
          'stale_orphan_id': {'alarm_id': 399999, 'fire_at_ms': futureMs, 'fired': false, 'params': {'task_id': 'stale_orphan_id'}},
        }),
      );

      // Delete reminder -> tombstone set, SafetyNet purged, allowedToFire false
      expect(await db.deleteReminder(remId), isTrue);
      expect(await db.isTombstoned(remId), isTrue);
      expect(await db.isReminderAllowedToFire(remId), isFalse);
      await AlarmAudioService.cancelAlarm(300001, taskId: remId);

      // Reconcile cancels remaining orphan SafetyNet entries while keeping active task & todo
      final cancelled = await AlarmAudioService.reconcileWithDatabase(
        db,
        skipPlatformChannel: true,
      );
      expect(cancelled, contains('safetynet:stale_orphan_id'));
      final rawAfter = prefs.getString(ikySafetyNetRemindersKey) ?? '{}';
      final decodedAfter = jsonDecode(rawAfter) as Map;
      expect(decodedAfter.containsKey(remId), isFalse);
      expect(decodedAfter.containsKey('stale_orphan_id'), isFalse);

      // Unique occurrence ledger prevents duplicate firing
      expect(
        await db.claimOccurrenceIfUnfired('occ_1', reminderId: task.id, fireAtMs: 1765700000),
        isTrue,
      );
      expect(
        await db.claimOccurrenceIfUnfired('occ_1', reminderId: task.id, fireAtMs: 1765700000),
        isFalse,
      );

      // Delete repeating task & todo -> tombstoned cleanly
      await db.deleteTask(task.id);
      await db.deleteTodo(todo.id);
      expect(await db.isReminderAllowedToFire(task.id), isFalse);
      expect(await db.isReminderAllowedToFire(todo.id), isFalse);
    });

    testWidgets('TasksScreen shows Reminders segment with Edit & Delete and MemoryService blocks inferred reminder habits', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues({});

      final h = _TestHarness();
      await h.tasks.addReminderItem(
        title: 'CDA Lab follow-up',
        dueDate: '2026-12-16 09:00',
      );

      await tester.pumpWidget(h.wrap(const TasksScreen(), textScale: 1.3));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Reminders (1)'));
      await tester.pumpAndSettle();
      expect(find.text('CDA Lab follow-up'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('Delete reminder'));
      await tester.pumpAndSettle();
      expect(find.text('CDA Lab follow-up'), findsNothing);
      expect(await h.db.listReminders(), isEmpty);

      // Memory guard rejects "Prefers to keep all task reminders enabled"
      expect(
        MemoryService.isForbiddenBehavioralInference(
          'Prefers to keep all task reminders enabled',
        ),
        isTrue,
      );
      final client = MockClient((_) async {
        return http.Response(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {
                      'text': jsonEncode({
                        'rolling_summary': 'Discussed lab.',
                        'memories': [
                          {
                            'text': 'Prefers to keep all task reminders enabled',
                            'category': 'preference',
                            'sensitive': false,
                          },
                          {
                            'text': 'Studies at Night Owl Lab',
                            'category': 'fact',
                            'sensitive': false,
                          },
                        ],
                      })
                    }
                  ]
                }
              }
            ]
          }),
          200,
        );
      });
      final secrets = SecretStoreService(skipPlatformInit: true)
        ..setTestOverrides(geminiKey: 'AIzaTestKey123456');
      final memSvc = MemoryService(db: h.db, secrets: secrets, httpClient: client);
      await memSvc.extractAndSummarize(
        conversationId: 'c_guard',
        messages: [
          ChatMessage(
            id: 'u1',
            text: 'Delete my lab reminder',
            isUser: true,
            timestamp: DateTime.now(),
          ),
        ],
      );
      final savedMems = await h.db.listMemoryItems();
      expect(savedMems.any((m) => m.text.contains('keep all task reminders')), isFalse);
      expect(savedMems.any((m) => m.text == 'Studies at Night Owl Lab'), isTrue);
      await tester.pump(const Duration(milliseconds: 50));
    });
  });
}

http.StreamedResponse _streamModelsJson() {
  return http.StreamedResponse(
    Stream.value(utf8.encode(jsonEncode({
      'models': [
        {
          'name': 'models/gemini-2.5-flash',
          'supportedGenerationMethods': ['generateContent'],
        }
      ]
    }))),
    200,
  );
}

http.StreamedResponse _streamSseText(String text) {
  final sse = 'data: ${jsonEncode({
        'candidates': [
          {
            'content': {
              'parts': [
                {'text': text}
              ]
            }
          }
        ]
      })}\n\n';
  return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
}

http.StreamedResponse _streamSseFnCall(String name, Map<String, dynamic> args) {
  final sse = 'data: ${jsonEncode({
        'candidates': [
          {
            'content': {
              'parts': [
                {
                  'functionCall': {
                    'id': 'call_1',
                    'name': name,
                    'args': args,
                  }
                }
              ]
            }
          }
        ]
      })}\n\n';
  return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
}

class _ThrowingReadSecureStorage extends FlutterSecureStorage {
  final Map<String, String> backing;
  bool throwOnRead;
  int transientFailuresRemaining;
  _ThrowingReadSecureStorage({
    Map<String, String>? initial,
    this.throwOnRead = false,
    this.transientFailuresRemaining = 0,
  }) : backing = Map<String, String>.from(initial ?? {});

  @override
  Future<String?> read({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (throwOnRead) {
      throw PlatformException(code: 'KEYSTORE_LOCKED', message: 'Keystore unavailable');
    }
    if (transientFailuresRemaining > 0) {
      transientFailuresRemaining--;
      throw PlatformException(code: 'KEYSTORE_BUSY', message: 'Transient read error');
    }
    return backing[key];
  }

  @override
  Future<Map<String, String>> readAll({
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (throwOnRead) {
      throw PlatformException(
          code: 'KEYSTORE_LOCKED', message: 'Keystore unavailable');
    }
    if (transientFailuresRemaining > 0) {
      transientFailuresRemaining--;
      throw PlatformException(
          code: 'KEYSTORE_BUSY', message: 'Transient read error');
    }
    return Map<String, String>.from(backing);
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      backing.remove(key);
    } else {
      backing[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    backing.remove(key);
  }

  @override
  Future<void> deleteAll({
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    backing.clear();
  }
}

class _FakeSqlDbFile {
  final String? password;
  int version;
  int autoInc = 1;
  final Map<String, List<Map<String, dynamic>>> tables = {};
  _FakeSqlDbFile(this.password, {this.version = 1});
}

class _FakeSqlDatabase implements Database {
  final _FakeSqlDbFile file;
  bool _open = true;
  _FakeSqlDatabase(this.file);

  @override
  bool get isOpen => _open;

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) async {
    final trimmed = sql.trim();
    final createMatch = RegExp(
      r'CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?([a-zA-Z0-9_]+)',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (createMatch != null) {
      file.tables.putIfAbsent(createMatch.group(1)!, () => []);
      return;
    }
  }

  @override
  Future<List<Map<String, Object?>>> rawQuery(String sql, [List<Object?>? arguments]) async {
    final low = sql.trim().toLowerCase();
    if (low.contains('sqlite_master')) {
      return file.tables.keys.map((k) => {'name': k}).toList();
    }
    if (low.startsWith('pragma table_info(')) {
      final tbl = RegExp(r'pragma table_info\(([^)]+)\)', caseSensitive: false)
          .firstMatch(sql)
          ?.group(1)
          ?.trim();
      if (tbl == 'tasks') {
        return [
          {'name': 'id'},
          {'name': 'is_completed'},
          {'name': 'completed_at'},
        ];
      }
      if (tbl == 'messages') {
        return [
          {'name': 'id'},
          {'name': 'action_json'},
        ];
      }
      if (tbl == 'processed_emails') {
        return [
          {'name': 'message_id'},
          {'name': 'processed_at'},
        ];
      }
      if (tbl == 'memories') {
        return [
          {'name': 'key'},
          {'name': 'id'},
          {'name': 'value'},
          {'name': 'text'},
          {'name': 'category'},
          {'name': 'created_at'},
          {'name': 'last_used_at'},
          {'name': 'updated_at'},
          {'name': 'source'},
          {'name': 'pinned'},
        ];
      }
      if (tbl == 'conversations') {
        return [
          {'name': 'id'},
          {'name': 'rolling_summary'},
          {'name': 'last_user_message'},
          {'name': 'last_assistant_message'},
        ];
      }
    }
    return const [];
  }

  @override
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) async {
    final rows = file.tables.putIfAbsent(table, () => []);
    final row = Map<String, dynamic>.from(values);
    if (table == 'task_audit_log' && !row.containsKey('id')) {
      row['id'] = file.autoInc++;
    }
    final pk = _pkFor(table);
    final pkVal = row[pk];
    if (pkVal != null) {
      final idx = rows.indexWhere((r) => r[pk] == pkVal);
      if (idx != -1) {
        if (conflictAlgorithm == ConflictAlgorithm.ignore) return 0;
        rows[idx] = row;
        return 1;
      }
    }
    rows.add(row);
    return 1;
  }

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) async {
    var rows = List<Map<String, dynamic>>.from(file.tables[table] ?? const []);
    if (where != null && whereArgs != null && whereArgs.isNotEmpty) {
      final eqMatch = RegExp(r'^([a-zA-Z0-9_]+)\s*=\s*\?$').firstMatch(where.trim());
      if (eqMatch != null) {
        final col = eqMatch.group(1)!;
        rows = rows.where((r) => r[col] == whereArgs.first).toList();
      } else if (where.contains('legacy') || where.contains('id IN')) {
        rows = rows.where((r) => false).toList();
      }
    }
    if (orderBy != null && orderBy.contains('id DESC')) {
      rows.sort((a, b) => ((b['id'] as num?) ?? 0).compareTo((a['id'] as num?) ?? 0));
    }
    if (limit != null && rows.length > limit) {
      rows = rows.sublist(0, limit);
    }
    return rows.map((r) => Map<String, Object?>.from(r)).toList();
  }

  @override
  Future<int> update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) async {
    final rows = file.tables[table] ?? const [];
    final eqMatch = where != null
        ? RegExp(r'^([a-zA-Z0-9_]+)\s*=\s*\?$').firstMatch(where.trim())
        : null;
    int updated = 0;
    for (final r in rows) {
      if (eqMatch == null ||
          (whereArgs != null && r[eqMatch.group(1)!] == whereArgs.first)) {
        r.addAll(values);
        updated++;
      }
    }
    return updated;
  }

  @override
  Future<int> delete(String table, {String? where, List<Object?>? whereArgs}) async {
    final rows = file.tables[table];
    if (rows == null) return 0;
    if (where == null) {
      final c = rows.length;
      rows.clear();
      return c;
    }
    final eqMatch = RegExp(r'^([a-zA-Z0-9_]+)\s*=\s*\?$').firstMatch(where.trim());
    if (eqMatch != null && whereArgs != null && whereArgs.isNotEmpty) {
      final col = eqMatch.group(1)!;
      final before = rows.length;
      rows.removeWhere((r) => r[col] == whereArgs.first);
      return before - rows.length;
    }
    return 0;
  }

  @override
  Future<void> close() async {
    _open = false;
  }

  static String _pkFor(String table) {
    switch (table) {
      case 'memories':
        return 'key';
      case 'meta_flags':
        return 'key';
      case 'pending_actions':
        return 'action_id';
      case 'processed_emails':
        return 'message_id';
      case 'iky_calendar_events':
        return 'event_id';
      default:
        return 'id';
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FailingWriteDbService extends LocalDbService {
  _FailingWriteDbService() : super(inMemoryOnly: true);

  @override
  Future<ScheduledTask?> getTask(String taskId) async => null;
}

class _SpyLocalNotificationService extends LocalNotificationService {
  _SpyLocalNotificationService() : super(skipPlatformInit: true);

  final List<String> scheduledChatTitles = [];

  @override
  Future<bool> scheduleChatReminder({
    required String reminderId,
    required String title,
    String? dueDateIsoOrYmd,
    VoiceService? voiceService,
    String? spokenName,
    String? userName,
    String fallbackTime = '09:00',
    bool allowImmediateFallback = true,
    DateTime? nowOverride,
  }) async {
    scheduledChatTitles.add(title);
    return true;
  }
}
