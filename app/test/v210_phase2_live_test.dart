import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iky_bot/providers/chat_provider.dart';
import 'package:iky_bot/providers/settings_provider.dart';
import 'package:iky_bot/providers/task_provider.dart';
import 'package:iky_bot/screens/iky_live_screen.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/voice_service.dart';
import 'package:iky_bot/theme/app_colors.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('v2.1.0 Phase 2 — Iky Live Redesign', () {
    test('accentColorForState maps mint, lavender, amber, soft red cleanly', () {
      expect(
        IkyLiveScreen.accentColorForState(IkyLiveState.listening),
        AppColors.pastelTeal,
      );
      expect(
        IkyLiveScreen.accentColorForState(IkyLiveState.speaking),
        AppColors.pastelPurple,
      );
      expect(
        IkyLiveScreen.accentColorForState(IkyLiveState.processing),
        const Color(0xFFF5B759),
      );
      expect(
        IkyLiveScreen.accentColorForState(IkyLiveState.error),
        const Color(0xFFFF6B6B),
      );
    });

    testWidgets(
      'IkyLiveScreen renders >=55% orb, 48dp+ circular controls, voice chip, settings sheet, error retry & 1.3x scale without BackdropFilter',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        SharedPreferences.setMockInitialValues({});
        final secrets = SecretStoreService(skipPlatformInit: true);
        await secrets.saveGeminiApiKey('AIzaTestLiveKey1234');
        await secrets.saveElevenLabsApiKey('sk_test_live_1234');

        final db = LocalDbService(inMemoryOnly: true);
        final client = MockClient.streaming((req, _) async {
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
                    'finishReason': 'STOP',
                    'content': {
                      'parts': [
                        {'text': '**Plain** _reply_ without raw markdown.'}
                      ],
                    },
                  }
                ],
              })}\n\n';
          return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
        });

        final email = EmailService(secrets);
        final cal = CalendarService(secrets, skipPlatformInit: true);
        final voice = VoiceService(
          secrets,
          skipPlatformInit: true,
          httpClient: client,
        );
        voice.micPermissionOverride = () async => false;
        final settings = SettingsProvider(
          secrets: secrets,
          db: db,
          email: email,
          calendar: cal,
          voice: voice,
          skipPlatformInit: true,
        );
        final agent = GeminiAgentService(
          secrets: secrets,
          db: db,
          email: email,
          calendar: cal,
          httpClient: client,
        );
        final tp = TaskProvider(db: db, voiceService: voice, skipAutoLoad: true);
        final cp = ChatProvider(
          agent: agent,
          db: db,
          voiceService: voice,
          taskProvider: tp,
          skipPlatformInit: true,
        );

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<VoiceService>.value(value: voice),
              ChangeNotifierProvider<ChatProvider>.value(value: cp),
              ChangeNotifierProvider<SettingsProvider>.value(value: settings),
              ChangeNotifierProvider<TaskProvider>.value(value: tp),
            ],
            child: MaterialApp(
              builder: (ctx, child) => MediaQuery(
                data: MediaQuery.of(ctx).copyWith(
                  textScaler: const TextScaler.linear(1.3),
                ),
                child: child!,
              ),
              home: const IkyLiveScreen(autoStartListening: true),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        // Inline error state with Retry button when mic unavailable
        expect(find.text('Microphone unavailable'), findsOneWidget);
        expect(find.text('Retry'), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);

        // Touch target sizes >= 48dp on all circular bottom buttons
        final muteSize = tester.getSize(find.byKey(const Key('iky_live_mute_btn')));
        final stopSize = tester.getSize(find.byKey(const Key('iky_live_stop_btn')));
        final keySize = tester.getSize(find.byKey(const Key('iky_live_keyboard_btn')));
        expect(muteSize.width, greaterThanOrEqualTo(48));
        expect(stopSize.width, greaterThanOrEqualTo(48));
        expect(keySize.width, greaterThanOrEqualTo(48));

        // Large orb size (at least 55% of viewport width)
        final screenW = tester.getSize(find.byType(Scaffold)).width;
        final orbSize = tester.getSize(find.byKey(const Key('iky_live_orb')));
        expect(orbSize.width, greaterThanOrEqualTo(screenW * 0.55));

        // Voice picker sheet switches Alice -> Lily
        expect(find.text('Alice'), findsOneWidget);
        await tester.tap(find.byKey(const Key('iky_live_voice_chip')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Choose Voice'), findsOneWidget);
        await tester.tap(find.text('Lily'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(voice.selectedVoiceProfile.name, 'Lily');

        // Gear opens bottom sheet with Auto-listen, Speech language, Silence wait
        await tester.tap(find.byKey(const Key('iky_live_settings_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Voice & Mic Settings'), findsOneWidget);
        expect(find.text('Auto-listen after reply'), findsOneWidget);
        expect(find.text('Speech language'), findsOneWidget);
        expect(find.text('Silence wait before sending'), findsOneWidget);
        await tester.tap(find.text('5 s'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(voice.micSilenceSeconds, 5.0);

        expect(tester.takeException(), isNull);
        await db.close();
      },
    );
  });
}
