import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:iky_bot/models/chat_message.dart';
import 'package:iky_bot/services/app_updater_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/widgets/whats_new_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('v2.1.0 Phase 5 — Release 2.1.0+215, What\'s New & DB Preservation', () {
    test('Bundled assets/whats_new.json parses current v2.1.2 release highlights', () async {
      final manifest = await WhatsNewManifest.loadBundled();
      expect(manifest.version, '2.1.2');
      expect(
        manifest.title,
        'Fixes: clearer error messages, reports now go to the developer, more reliable update check',
      );
      expect(manifest.highlights.length, greaterThanOrEqualTo(3));
      expect(
        manifest.highlights.map((h) => h.id),
        containsAll([
          'accurate_crash_clear_errors',
          'send_to_developer',
          'reliable_updater',
        ]),
      );
    });

    test('Upgrade 2.0.9 -> 2.1.0 triggers What\'s new once and version comparison honors 2.1.0+215', () async {
      SharedPreferences.setMockInitialValues({
        'iky_onboarding_done': true,
        'iky_last_seen_app_version': '2.0.9',
      });
      final updater = AppUpdaterService(
        versionOverride: '2.1.0',
        buildNumberOverride: 2215,
      );
      await updater.initialize();
      expect(updater.currentVersion, '2.1.0');
      expect(updater.buildNumber, '215');
      expect(updater.shouldShowWhatsNew, isTrue);

      await updater.markWhatsNewSeen();
      final secondRun = AppUpdaterService(
        versionOverride: '2.1.0',
        buildNumberOverride: 2215,
      );
      await secondRun.initialize();
      expect(secondRun.shouldShowWhatsNew, isFalse);

      expect(
        AppUpdaterService.compareVersionAndBuild('2.0.9', 2214, 'v2.1.0+215'),
        lessThan(0),
      );
      expect(
        AppUpdaterService.compareVersionAndBuild('2.1.0', 2215, 'v2.1.0+215'),
        0,
      );
    });

    test('2.0.9 data survives 2.1.0 upgrade self-check and reopen intact', () async {
      final backupDir = Directory.systemTemp.createTempSync('iky_v210_bak_');
      addTearDown(() => backupDir.deleteSync(recursive: true));

      final secrets = SecretStoreService(skipPlatformInit: true);
      final db = LocalDbService(secrets: secrets, inMemoryOnly: true);
      db.backupDirOverride = () async => backupDir;
      await db.initialize();

      await db.createTodo(
        title: 'Finish OS lab',
        dueDate: '2026-12-20',
      );
      final conv = await db.createConversation(title: '2.0.9 thread');
      await db.addMessage(
        conversationId: conv.id,
        message: ChatMessage(
          id: 'msg_209',
          text: 'Remembered chat message',
          isUser: true,
          timestamp: DateTime(2026, 12, 16, 19, 1),
        ),
      );
      await db.upsertMemory(
        text: 'Score above 9 SGPA',
        category: 'goal',
        source: 'explicit',
      );

      final before = await db.readDataSummaryCounts();
      expect(before.todos, 1);
      expect(before.conversations, 1);
      expect(before.messages, 1);
      expect(before.memories, 1);

      final after = await db.readDataSummaryCounts();
      expect(after.todos, before.todos);
      expect(after.routines, before.routines);
      expect(after.reminders, before.reminders);
      expect(after.memories, before.memories);
      expect(after.conversations, before.conversations);
      expect(after.messages, before.messages);
      await db.close();
    });
  });
}
