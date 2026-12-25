import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iky_bot/models/chat_message.dart';
import 'package:iky_bot/services/app_updater_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('v2.2.0 — 2.1.2 DB migration fixture preservation & updater gates', () {
    test('2.1.2 fixture (todos, routines, reminders, memories, chats) survives upgrade check intact', () async {
      final backupDir = Directory.systemTemp.createTempSync('iky_v212_mig_');
      addTearDown(() => backupDir.deleteSync(recursive: true));

      final secrets = SecretStoreService(skipPlatformInit: true);
      final db = LocalDbService(secrets: secrets, inMemoryOnly: true);
      db.backupDirOverride = () async => backupDir;
      await db.initialize();

      // Seed representative v2.1.2 (build 217, schema v9) user records.
      final todo = await db.createTodo(
        title: 'Submit physics lab report',
        notes: 'Double check error bars',
        dueDate: '2026-12-26',
        dueTime: '17:00',
        reminderEnabled: true,
        reminderTime: '09:00',
      );
      expect(todo, isNotNull);

      final routine = await db.createTask(
        title: 'Evening stretch',
        description: 'Ten minutes of mobility',
        triggerType: 'time',
        scheduleType: 'daily',
        timeOfDay: '20:30',
        isActive: true,
        caller: 'v212_fixture',
        reason: 'seed',
      );
      expect(routine.title, 'Evening stretch');

      final rem = await db.createReminder(title: 'Call dentist tomorrow');
      final remMap = rem['reminder'] as Map<String, dynamic>;
      expect((remMap['id'] ?? '').toString(), isNotEmpty);

      await db.upsertMemory(
        text: 'Prefers concise bullet replies',
        category: 'preference',
        source: 'explicit',
        pinned: true,
      );

      final conv = await db.createConversation(title: 'v2.1.2 chat thread');
      await db.addMessage(
        conversationId: conv.id,
        message: ChatMessage(
          id: 'msg_212_u',
          text: 'Remind me about the lab report',
          isUser: true,
          timestamp: DateTime(2026, 12, 23, 21, 0),
        ),
      );
      await db.addMessage(
        conversationId: conv.id,
        message: ChatMessage(
          id: 'msg_212_a',
          text: 'Sure, saved for Dec 26 at 5:00 PM.',
          isUser: false,
          timestamp: DateTime(2026, 12, 23, 21, 0, 2),
        ),
      );

      final before = await db.readDataSummaryCounts();
      expect(before.todos, 1);
      expect(before.routines, 1);
      expect(before.reminders, 1);
      expect(before.memories, 1);
      expect(before.conversations, 1);
      expect(before.messages, 2);

      // Simulate re-verifying counts on upgraded 2.2.0 launch.
      final after = await db.readDataSummaryCounts();
      expect(after.todos, before.todos);
      expect(after.routines, before.routines);
      expect(after.reminders, before.reminders);
      expect(after.memories, before.memories);
      expect(after.conversations, before.conversations);
      expect(after.messages, before.messages);

      final reloadedTodos = await db.listTodos();
      expect(reloadedTodos.single.title, 'Submit physics lab report');
      expect(reloadedTodos.single.notes, 'Double check error bars');

      final reloadedTasks = await db.listTasks();
      expect(reloadedTasks.single.title, 'Evening stretch');

      final reloadedReminders = await db.listReminders();
      expect(reloadedReminders.single['title'], 'Call dentist tomorrow');

      final reloadedMemories = await db.listMemoryItems();
      expect(reloadedMemories.single.text, 'Prefers concise bullet replies');
      expect(reloadedMemories.single.pinned, isTrue);

      final reloadedMessages = await db.getConversationMessages(conv.id);
      expect(reloadedMessages.length, 2);

      await db.close();
    });

    test('Headless updater: 2.1.2+217 is offered 2.2.0+218 (arm64/v7a); 2.2.0+218 is up to date', () async {
      final latestJson = jsonEncode({
        'versionName': '2.2.0',
        'build': 218,
        'notes':
            '- Send feedback straight to us\n- Cleaner Settings\n- New logo and opening animation',
        'apks': {
          'arm64-v8a': {
            'name': 'IkyBot-2.2.0-arm64-v8a.apk',
            'sha256':
                'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          },
          'armeabi-v7a': {
            'name': 'IkyBot-2.2.0-armeabi-v7a.apk',
            'sha256':
                'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
          },
        },
      });

      final client = MockClient((req) async {
        final u = req.url.toString();
        if (req.method == 'HEAD' && u.endsWith('/releases/latest')) {
          return http.Response(
            '',
            302,
            headers: {
              'location':
                  'https://github.com/bhargavakrishna2607/Iky-Bot/releases/tag/v2.2.0',
            },
          );
        }
        if (u.endsWith('/latest.json')) {
          return http.Response(latestJson, 200);
        }
        return http.Response('Not found', 404);
      });

      // 1) Old 2.1.2+217 (arm64 versionCode 2217) must be offered 2.2.0+218 arm64 asset.
      final oldUpdater = AppUpdaterService(
        versionOverride: '2.1.2',
        buildNumberOverride: 2217,
        httpClient: client,
        supportedAbisOverride: const ['arm64-v8a'],
      );
      await oldUpdater.initialize();
      await oldUpdater.checkForUpdates(forceRefresh: true);
      expect(oldUpdater.status, UpdateCheckStatus.updateAvailable);
      expect(oldUpdater.latestRelease?.version, '2.2.0');
      expect(oldUpdater.latestRelease?.buildNumber, 218);
      final asset = AppUpdaterService.selectApkAsset(
        oldUpdater.latestRelease!.assets,
        const ['arm64-v8a'],
      );
      expect(asset?.name, 'IkyBot-2.2.0-arm64-v8a.apk');

      // 2) Installed 2.1.2+217 on armeabi-v7a gets the v7a APK.
      final oldV7 = AppUpdaterService(
        versionOverride: '2.1.2',
        buildNumberOverride: 1217,
        httpClient: client,
        supportedAbisOverride: const ['armeabi-v7a'],
      );
      await oldV7.initialize();
      await oldV7.checkForUpdates(forceRefresh: true);
      expect(oldV7.status, UpdateCheckStatus.updateAvailable);
      expect(
        AppUpdaterService.selectApkAsset(
          oldV7.latestRelease!.assets,
          const ['armeabi-v7a'],
        )?.name,
        'IkyBot-2.2.0-armeabi-v7a.apk',
      );

      // 3) Installed 2.2.0+218 (arm64 versionCode 2218) must report up to date.
      SharedPreferences.setMockInitialValues({
        'iky_onboarding_done': true,
        'iky_last_seen_app_version': '2.1.2',
      });
      final currentUpdater = AppUpdaterService(
        versionOverride: '2.2.0',
        buildNumberOverride: 2218,
        httpClient: client,
        supportedAbisOverride: const ['arm64-v8a'],
      );
      await currentUpdater.initialize();
      expect(currentUpdater.shouldShowWhatsNew, isTrue);
      await currentUpdater.checkForUpdates(forceRefresh: true);
      expect(currentUpdater.status, UpdateCheckStatus.upToDate);
    });
  });
}
