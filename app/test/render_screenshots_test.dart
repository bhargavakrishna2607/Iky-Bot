import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iky_bot/models/chat_message.dart';
import 'package:iky_bot/providers/chat_provider.dart';
import 'package:iky_bot/providers/settings_provider.dart';
import 'package:iky_bot/providers/task_provider.dart';
import 'package:iky_bot/screens/iky_live_screen.dart';
import 'package:iky_bot/screens/main_navigation.dart';
import 'package:iky_bot/services/app_updater_service.dart';
import 'package:iky_bot/services/briefing_service.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/device_action_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/feedback_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/google_auth_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/local_notification_service.dart';
import 'package:iky_bot/services/memory_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/voice_service.dart';
import 'package:iky_bot/services/wake_word_service.dart';
import 'package:iky_bot/theme/app_theme.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const bool _renderEnabled = bool.fromEnvironment('RENDER_SCREENSHOTS');

class _OfflineDemoEmailService extends EmailService {
  _OfflineDemoEmailService(super.secrets, {super.googleAuth});

  @override
  Future<List<Map<String, dynamic>>> readUnreadEmails({
    int maxResults = 15,
    bool includeBody = true,
    bool forceRefresh = false,
  }) async =>
      const [
        {
          'id': 'ex_1',
          'sender': 'Jordan Lee <jordan@example.com>',
          'subject': 'Q1 launch review notes',
          'date': '2027-01-01T09:20:00Z',
          'snippet': 'Sharing final notes ahead of standup.',
          'is_unread': true,
        },
        {
          'id': 'ex_2',
          'sender': 'Sam Rivera <sam@example.com>',
          'subject': 'Weekend hike plan',
          'date': '2027-01-01T08:05:00Z',
          'snippet': 'Meet at the trailhead at 7:30 AM?',
          'is_unread': true,
        },
      ];
}

Future<void> _pumpFrames(WidgetTester tester, {int count = 6, int stepMs = 120}) async {
  for (int i = 0; i < count; i++) {
    await tester.pump(Duration(milliseconds: stepMs));
  }
}

Future<void> _loadRealFonts() async {
  // Load bundled Poppins font weights from app/assets/fonts/
  final poppins = FontLoader('Poppins');
  for (final file in const [
    'assets/fonts/Poppins-Regular.ttf',
    'assets/fonts/Poppins-SemiBold.ttf',
  ]) {
    final bytes = await File(file).readAsBytes();
    poppins.addFont(Future.value(ByteData.view(bytes.buffer)));
  }
  await poppins.load();

  // Resolve Flutter SDK cached material_fonts relative to dart executable
  // (bin/cache/dart-sdk/bin/dart.exe -> ../../../artifacts/material_fonts).
  final dartDir = p.dirname(Platform.resolvedExecutable);
  final matFontsDir = p.normalize(
    p.join(dartDir, '..', '..', '..', 'artifacts', 'material_fonts'),
  );
  final matIconFile = File(p.join(matFontsDir, 'materialicons-regular.otf'));
  if (!await matIconFile.exists()) {
    throw StateError('MaterialIcons font missing at $matFontsDir');
  }
  final iconBytes = await matIconFile.readAsBytes();
  final icons = FontLoader('MaterialIcons')
    ..addFont(Future.value(ByteData.view(iconBytes.buffer)));
  await icons.load();

  final roboto = FontLoader('Roboto');
  for (final name in const [
    'roboto-regular.ttf',
    'roboto-medium.ttf',
    'roboto-bold.ttf',
  ]) {
    final rf = File(p.join(matFontsDir, name));
    if (await rf.exists()) {
      final bytes = await rf.readAsBytes();
      roboto.addFont(Future.value(ByteData.view(bytes.buffer)));
    }
  }
  await roboto.load();
}

Future<void> _capturePng(
  WidgetTester tester,
  GlobalKey boundaryKey,
  String outPath,
) async {
  final boundary = boundaryKey.currentContext!.findRenderObject()!
      as RenderRepaintBoundary;
  final img = await tester.runAsync(() => boundary.toImage(pixelRatio: 2.0));
  if (img == null) throw StateError('Failed to rasterize $outPath');
  final byteData =
      await tester.runAsync(() => img.toByteData(format: ui.ImageByteFormat.png));
  img.dispose();
  if (byteData == null) throw StateError('Failed to encode PNG $outPath');
  final file = File(outPath);
  await tester.runAsync(() async {
    await file.parent.create(recursive: true);
    await file.writeAsBytes(byteData.buffer.asUint8List());
  });
}

Future<Widget> _buildAppTree({
  required GlobalKey boundaryKey,
  required Widget home,
  required SecretStoreService secrets,
  required LocalDbService db,
  required SettingsProvider settings,
  required TaskProvider tasks,
  required ChatProvider chat,
  required VoiceService voice,
  required BriefingService briefing,
  required LocalNotificationService notifications,
  required GoogleAuthService googleAuth,
  required WakeWordService wakeWord,
  required DeviceActionService deviceActions,
  required AppUpdaterService updater,
  required FeedbackService feedback,
}) async {
  return MultiProvider(
    providers: [
      Provider.value(value: db),
      Provider.value(value: briefing),
      Provider.value(value: googleAuth),
      Provider.value(value: feedback),
      ChangeNotifierProvider.value(value: secrets),
      ChangeNotifierProvider.value(value: deviceActions),
      ChangeNotifierProvider.value(value: settings),
      ChangeNotifierProvider.value(value: tasks),
      ChangeNotifierProvider.value(value: chat),
      ChangeNotifierProvider.value(value: voice),
      ChangeNotifierProvider.value(value: notifications),
      ChangeNotifierProvider.value(value: wakeWord),
      ChangeNotifierProvider.value(value: updater),
    ],
    child: RepaintBoundary(
      key: boundaryKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.darkTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.dark,
        home: home,
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Render real dark-mode README screenshots with fake data only',
    skip: !_renderEnabled,
    (tester) async {
      await tester.runAsync(_loadRealFonts);
      SharedPreferences.setMockInitialValues({});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/quick_actions'),
        (call) async => null,
      );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/quick_actions'),
          null,
        );
      });

      // Same tall phone size for all five screens: 390x844 @ 2x = 780x1688 PNG
      tester.view.physicalSize = const Size(780, 1688);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final outDir = p.normalize(p.join(Directory.current.path, '..', 'docs', 'screenshots'));
      final fixedNow = DateTime(2027, 1, 1, 10, 15);

      final secrets = SecretStoreService(skipPlatformInit: true);
      secrets.setTestOverrides(
        geminiKey: 'demo-gemini-key-placeholder',
        elevenLabsKey: 'demo-voice-key-placeholder',
      );
      await secrets.saveLinkedAccounts(
        gmailAddress: 'alex@example.com',
        gmailAppPassword: 'demoapppassword0',
      );
      final db = LocalDbService(inMemoryOnly: true, secrets: secrets);
      db.nowOverride = () => fixedNow;

      final googleAuth = GoogleAuthService(secrets, skipPlatformInit: true);
      final email = _OfflineDemoEmailService(secrets, googleAuth: googleAuth);
      final cal = CalendarService(secrets, googleAuth: googleAuth, skipPlatformInit: true);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final briefing = BriefingService(db, email, cal);
      final notifs = LocalNotificationService(skipPlatformInit: true);
      final wakeWord = WakeWordService(secrets, skipPlatformInit: true);
      final deviceActions = DeviceActionService(skipPlatformInit: true);
      final updater = AppUpdaterService(skipPlatformInit: true);
      final feedback = FeedbackService(skipPlatformInit: true);

      final settings = SettingsProvider(
        secrets: secrets,
        db: db,
        email: email,
        googleAuth: googleAuth,
        calendar: cal,
        voice: voice,
        notifications: notifs,
        skipPlatformInit: true,
      );
      await settings.completeOnboarding(name: 'Alex');

      // Sample fake to-dos + 1 overdue reminder
      final doneTodo = await db.createTodo(
        title: 'Send invoice to Northwind',
        dueDate: '2027-01-01',
      );
      await db.updateTodo(doneTodo!.id, done: true);
      await db.createTodo(
        title: 'Finalize Q1 roadmap',
        notes: 'Share draft before standup',
        dueDate: '2027-01-01',
        dueTime: '11:30',
        reminderEnabled: true,
        reminderTime: '11:15',
        isHighPriority: true,
      );
      await db.createTodo(
        title: 'Book dentist appointment',
        dueDate: '2027-01-01',
      );
      await db.createTodo(
        title: 'Order coffee beans',
        dueDate: '2027-01-02',
      );
      await db.createReminder(
        title: 'Return library book',
        dueDate: '2026-12-31 17:00',
      );
      await db.createTask(
        title: 'Morning stretch',
        scheduleType: 'daily',
        timeOfDay: '07:30',
        taskType: 'routine',
      );

      final tasks = TaskProvider(
        db: db,
        localNotifications: notifs,
        briefingService: briefing,
        emailService: email,
        calendarService: cal,
        voiceService: voice,
        skipAutoLoad: true,
      );
      tasks.nowOverride = fixedNow;
      await tasks.loadTasks();

      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        notifications: notifs,
        voice: voice,
        briefing: briefing,
        deviceActions: deviceActions,
      );
      final chat = ChatProvider(
        db: db,
        agent: agent,
        voiceService: voice,
        taskProvider: tasks,
        memoryService: MemoryService(db: db, secrets: secrets),
        skipPlatformInit: true,
      );

      // Seed fake Chat conversation
      final planConv = await db.createConversation(title: 'Morning plan');
      await db.addMessage(
        conversationId: planConv.id,
        message: ChatMessage(
          id: 'demo_u1',
          text: 'What should I focus on today?',
          isUser: true,
          timestamp: DateTime(2027, 1, 1, 9, 45),
        ),
      );
      await db.addMessage(
        conversationId: planConv.id,
        message: ChatMessage(
          id: 'demo_a1',
          text:
              "Good morning, Alex. Here's your day:\n\n"
              "- **Return library book** — *Overdue · Yesterday, 5:00 PM*\n"
              "- **Finalize Q1 roadmap** *(High)* — Today, 11:30 AM\n"
              "- **Book dentist appointment** — Today",
          isUser: false,
          timestamp: DateTime(2027, 1, 1, 9, 45, 3),
        ),
      );
      await db.addMessage(
        conversationId: planConv.id,
        message: ChatMessage(
          id: 'demo_u2',
          text: 'Remind me to prep slides too.',
          isUser: true,
          timestamp: DateTime(2027, 1, 1, 9, 46),
        ),
      );
      await db.addMessage(
        conversationId: planConv.id,
        message: ChatMessage(
          id: 'demo_a2',
          text:
              "Done — I added **Prep slides** to **Tasks > To-do** for today.",
          isUser: false,
          timestamp: DateTime(2027, 1, 1, 9, 46, 2),
          actionType: 'open_tasks',
          actionLabel: 'View in Tasks',
        ),
      );

      // Seed fake Email Summary conversation (example.com only)
      final mailConv = await db.createConversation(title: 'Unread email summary');
      await db.addMessage(
        conversationId: mailConv.id,
        message: ChatMessage(
          id: 'mail_u1',
          text: 'Summarize my unread emails',
          isUser: true,
          timestamp: DateTime(2027, 1, 1, 10, 5),
        ),
      );
      await db.addMessage(
        conversationId: mailConv.id,
        message: ChatMessage(
          id: 'mail_a1',
          text:
              "Here are your 2 unread emails, Alex — both look worth a quick look:",
          isUser: false,
          timestamp: DateTime(2027, 1, 1, 10, 5, 4),
          actionType: 'email_actions',
          actionPayload: {
            'emails': [
              {
                'id': 'ex_1',
                'sender_name': 'Jordan Lee',
                'sender_email': 'jordan@example.com',
                'subject': 'Q1 launch review notes',
                'friendly_date': 'Today, 9:20 AM',
                'is_gmail': false,
              },
              {
                'id': 'ex_2',
                'sender_name': 'Sam Rivera',
                'sender_email': 'sam@example.com',
                'subject': 'Weekend hike plan',
                'friendly_date': 'Today, 8:05 AM',
                'is_gmail': false,
              },
            ],
          },
        ),
      );

      await chat.refreshConversations();

      final boundaryKey = GlobalKey();
      final appWidget = await _buildAppTree(
        boundaryKey: boundaryKey,
        home: const MainNavigation(),
        secrets: secrets,
        db: db,
        settings: settings,
        tasks: tasks,
        chat: chat,
        voice: voice,
        briefing: briefing,
        notifications: notifs,
        googleAuth: googleAuth,
        wakeWord: wakeWord,
        deviceActions: deviceActions,
        updater: updater,
        feedback: feedback,
      );

      // 1. Home
      await tester.pumpWidget(appWidget);
      await _pumpFrames(tester, count: 6, stepMs: 120);
      await _capturePng(tester, boundaryKey, p.join(outDir, 'home_dark.png'));

      // 2. Chat
      await tester.tap(find.byIcon(Icons.chat_bubble_rounded));
      await chat.selectConversation(planConv.id);
      await _pumpFrames(tester, count: 10, stepMs: 100);
      await _capturePng(tester, boundaryKey, p.join(outDir, 'chat_dark.png'));

      // 3. Email summary (inside real ChatScreen with email_actions cards)
      await chat.selectConversation(mailConv.id);
      await _pumpFrames(tester, count: 10, stepMs: 100);
      await _capturePng(
        tester,
        boundaryKey,
        p.join(outDir, 'email_summary_dark.png'),
      );

      // 4. Tasks
      await tester.tap(find.byIcon(Icons.check_circle_rounded));
      await _pumpFrames(tester, count: 10, stepMs: 100);
      await _capturePng(tester, boundaryKey, p.join(outDir, 'tasks_dark.png'));

      // 5. Iky Live (inspect visually before keeping!)
      final liveKey = GlobalKey();
      final liveWidget = await _buildAppTree(
        boundaryKey: liveKey,
        home: const IkyLiveScreen(autoStartListening: false),
        secrets: secrets,
        db: db,
        settings: settings,
        tasks: tasks,
        chat: chat,
        voice: voice,
        briefing: briefing,
        notifications: notifs,
        googleAuth: googleAuth,
        wakeWord: wakeWord,
        deviceActions: deviceActions,
        updater: updater,
        feedback: feedback,
      );
      await tester.pumpWidget(liveWidget);
      await _pumpFrames(tester, count: 8, stepMs: 120);
      await _capturePng(tester, liveKey, p.join(outDir, 'iky_live_dark.png'));
    },
  );
}
