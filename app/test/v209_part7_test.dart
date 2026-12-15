import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iky_bot/providers/chat_provider.dart';
import 'package:iky_bot/providers/settings_provider.dart';
import 'package:iky_bot/providers/task_provider.dart';
import 'package:iky_bot/screens/settings_screen.dart';
import 'package:iky_bot/screens/settings_sub_screens.dart';
import 'package:iky_bot/services/app_updater_service.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/device_action_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/local_notification_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/voice_service.dart';
import 'package:iky_bot/services/wake_word_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeWakeWordEngine implements WakeWordEngine {
  bool initialized = false;
  bool running = false;
  bool disposed = false;
  void Function()? _onDetected;
  void Function(String)? _onError;

  @override
  Future<void> initialize({
    required String accessKey,
    required String keywordPath,
    required double sensitivity,
    required void Function() onDetected,
    required void Function(String reason) onError,
  }) async {
    initialized = true;
    _onDetected = onDetected;
    _onError = onError;
  }

  @override
  Future<void> start() async {
    running = true;
  }

  @override
  Future<void> stop() async {
    running = false;
  }

  @override
  Future<void> dispose() async {
    running = false;
    disposed = true;
  }

  void trigger() => _onDetected?.call();
  void fail(String reason) => _onError?.call(reason);
}

Future<SecretStoreService> _buildSecrets() async {
  final s = SecretStoreService(skipPlatformInit: true);
  await s.saveGeminiApiKey('AIzaTestKey123456');
  await s.saveElevenLabsApiKey('test-eleven-key-1234');
  return s;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('v2.0.9 Part 7 - Device Actions & Hey Iky Wake Word', () {
    test(
        'lock_screen intent handles missing permission, Android refusal, askBeforeLocking confirmation, and spoken lock',
        () async {
      final secrets = await _buildSecrets();
      final db = LocalDbService(inMemoryOnly: true);
      final spokenLines = <String>[];
      final voice = VoiceService(
        secrets,
        skipPlatformInit: true,
        httpClient: MockClient((req) async {
          final b = jsonDecode(req.body) as Map<String, dynamic>;
          spokenLines.add((b['text'] ?? '').toString());
          return http.Response.bytes(List<int>.filled(256, 7), 200);
        }),
      );

      final devActions = DeviceActionService(skipPlatformInit: true);
      var adminActive = false;
      var lockCalls = 0;
      var nextLockOk = true;
      devActions.adminStatusOverride = () async => adminActive;
      devActions.lockScreenOverride = () async {
        lockCalls++;
        if (!adminActive) {
          return {'ok': false, 'reason': 'device_admin_inactive'};
        }
        return nextLockOk
            ? {'ok': true}
            : {'ok': false, 'reason': 'permission_denied'};
      };

      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: EmailService(secrets),
        calendar: CalendarService(secrets, skipPlatformInit: true),
        voice: voice,
        deviceActions: devActions,
        lockDelay: Duration.zero,
      );

      // 1) Missing permission reports clearly with open_device_actions CTA
      final noPermEvents =
          await agent.streamMessage(userMessage: 'Lock the screen').toList();
      expect(noPermEvents.last.finalResponse?.reply,
          contains('Screen lock permission is off'));
      expect(noPermEvents.last.finalResponse?.actionType, 'open_device_actions');
      expect(lockCalls, 0);

      // 2) Active permission + refusal reports failure honestly
      adminActive = true;
      nextLockOk = false;
      final refusedEvents =
          await agent.streamMessage(userMessage: 'Lock the screen').toList();
      expect(refusedEvents.last.finalResponse?.reply,
          contains('Android refused to lock the screen'));
      expect(lockCalls, 1);

      // 3) Active permission + askBeforeLocking == false speaks "Locking now." and locks
      nextLockOk = true;
      spokenLines.clear();
      final lockedEvents =
          await agent.streamMessage(userMessage: 'Lock my phone').toList();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(lockedEvents.last.finalResponse?.reply, 'Locked your screen.');
      expect(spokenLines, contains('Locking now.'));
      expect(lockCalls, 2);

      // 4) askBeforeLocking == true shows confirmation card until confirmed
      await devActions.setAskBeforeLocking(true);
      final confirmEvents =
          await agent.streamMessage(userMessage: 'Lock the screen').toList();
      final conf = confirmEvents.last.finalResponse?.confirmation;
      expect(conf?.actionType, 'lock_screen');
      expect(lockCalls, 2);

      final res = await agent.resolveConfirmation(
        actionId: conf!.actionId,
        confirm: true,
      );
      expect(res['ok'], isTrue);
      expect(lockCalls, 3);

      await db.close();
    });

    test(
        'WakeWordService defaults OFF, swaps WakeWordEngine cleanly, pauses mic on detection, and resumes after live chat',
        () async {
      final secrets = await _buildSecrets();
      final wake = WakeWordService(secrets, skipPlatformInit: true);
      final fakeEngine = _FakeWakeWordEngine();
      wake.engineFactoryOverride = () => fakeEngine;

      // Default is OFF
      expect(wake.enabled, isFalse);
      expect(wake.status, WakeWordStatus.off);

      // Enabling without key shows honest needsKey status
      final missingRes = await wake.setEnabled(true);
      expect(missingRes.ok, isFalse);
      expect(wake.status, WakeWordStatus.needsKey);

      // Save AccessKey + .ppn keyword file -> listening starts
      await secrets.savePicovoiceAccessKey('test-picovoice-key-1234');
      await wake.setKeywordFile(path: '/tmp/hey_iky.ppn', name: 'hey_iky.ppn');
      final okRes = await wake.setEnabled(true);
      expect(okRes.ok, isTrue);
      expect(wake.status, WakeWordStatus.listening);
      expect(fakeEngine.running, isTrue);

      // Trigger wake word -> pauses wake-word engine BEFORE launching live speech to prevent mic clash!
      var launchedLive = false;
      wake.onWakeWordTriggered = () => launchedLive = true;
      fakeEngine.trigger();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(launchedLive, isTrue);
      expect(wake.status, WakeWordStatus.pausedForSpeech);
      expect(fakeEngine.running, isFalse);

      // Resume cleanly restores listening
      await wake.resumeAfterSpeech();
      expect(wake.status, WakeWordStatus.listening);
      expect(fakeEngine.running, isTrue);

      // Engine error transitions honestly to error/needsRestart
      fakeEngine.fail('audio_focus_lost');
      expect(wake.status, WakeWordStatus.error);
      expect(wake.lastError, 'audio_focus_lost');
    });

    testWidgets(
        'DeviceActionsSettingsScreen, WakeWordSettingsScreen & SettingsScreen render cleanly at 1.3x',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 780));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final secrets = await _buildSecrets();
      final db = LocalDbService(inMemoryOnly: true);
      final email = EmailService(secrets);
      final cal = CalendarService(secrets, skipPlatformInit: true);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final notifs = LocalNotificationService(skipPlatformInit: true);
      final devActions = DeviceActionService(skipPlatformInit: true);
      final wake = WakeWordService(secrets, skipPlatformInit: true);
      final tp = TaskProvider(db: db, voiceService: voice, skipAutoLoad: true);
      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        deviceActions: devActions,
      );
      final cp = ChatProvider(
        agent: agent,
        db: db,
        voiceService: voice,
        taskProvider: tp,
        skipPlatformInit: true,
      );
      final settings = SettingsProvider(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        voice: voice,
        notifications: notifs,
        skipPlatformInit: true,
      );
      final updater = AppUpdaterService(skipPlatformInit: true);

      for (final screen in const <Widget>[
        SettingsScreen(),
        DeviceActionsSettingsScreen(),
        WakeWordSettingsScreen(),
        PrivacySettingsScreen(),
      ]) {
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: secrets),
              ChangeNotifierProvider.value(value: settings),
              ChangeNotifierProvider.value(value: devActions),
              ChangeNotifierProvider.value(value: wake),
              ChangeNotifierProvider.value(value: voice),
              ChangeNotifierProvider.value(value: tp),
              ChangeNotifierProvider.value(value: cp),
              ChangeNotifierProvider.value(value: updater),
            ],
            child: MaterialApp(
              builder: (ctx, child) => MediaQuery(
                data: MediaQuery.of(ctx).copyWith(
                  textScaler: const TextScaler.linear(1.3),
                ),
                child: child!,
              ),
              home: screen,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      // Check Privacy "What Iky shares" includes Wake word disclosure
      await tester.tap(find.text('What Iky shares'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('wake word audio stays 100% on-device'),
        findsOneWidget,
      );

      await db.close();
    });
  });
}
