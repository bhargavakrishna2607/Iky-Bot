import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iky_bot/providers/chat_provider.dart';
import 'package:iky_bot/providers/settings_provider.dart';
import 'package:iky_bot/providers/task_provider.dart';
import 'package:iky_bot/screens/chat_screen.dart';
import 'package:iky_bot/screens/iky_live_screen.dart';
import 'package:iky_bot/screens/settings_sub_screens.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/gemini_agent_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/voice_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  group('v2.0.9 Part 4 - Continuous Mic & Iky Live', () {
    test('VoiceService accumulates transcript across Android recognizer restarts without premature send',
        () async {
      final secrets = await _buildSecrets();
      final voice = VoiceService(secrets, skipPlatformInit: true);

      expect(voice.autoSendVoiceTranscript, isFalse);
      expect(voice.micSilenceSeconds, 3.0);
      expect(voice.micLocaleId, 'en_IN');

      void Function(String status)? triggerStatus;
      void Function(String words, bool isFinal)? emitResult;
      String? capturedLocale;
      var listenStarts = 0;

      voice.micPermissionOverride = () async => true;
      voice.sttInitOverride = ({required onStatus, required onError}) async {
        triggerStatus = onStatus;
        return true;
      };
      voice.sttListenOverride = ({
        required onResult,
        onSoundLevel,
        localeId,
      }) async {
        listenStarts++;
        emitResult = onResult;
        capturedLocale = localeId;
      };
      voice.sttStopOverride = () async {};

      final partials = <String>[];
      final finals = <String>[];

      await voice.startListening(
        autoStopOnSilence: false,
        onPartialResult: partials.add,
        onFinalResult: finals.add,
      );

      expect(voice.isListening, isTrue);
      expect(listenStarts, 1);
      expect(capturedLocale, 'en_IN');

      // First Android chunk
      emitResult!('Hello Iky', true);
      expect(partials.last, 'Hello Iky');
      // Must NOT auto-send mid-speech
      expect(finals, isEmpty);

      // Android drops recognizer with status 'done'
      triggerStatus!('done');
      await Future<void>.delayed(const Duration(milliseconds: 140));

      // Recognizer seamlessly restarted for chunk 2
      expect(listenStarts, 2);
      expect(voice.isListening, isTrue);

      emitResult!('please remind me about my exam tomorrow', false);
      expect(
        voice.lastWords,
        'Hello Iky please remind me about my exam tomorrow',
      );
      expect(finals, isEmpty);

      await voice.stopListening();
      expect(voice.isListening, isFalse);
      expect(finals, ['Hello Iky please remind me about my exam tomorrow']);
    });

    testWidgets(
        'ChatScreen composer keeps transcript without auto-send by default, and offers 2s Cancel countdown when auto-send is ON',
        (tester) async {
      final secrets = await _buildSecrets();
      final db = LocalDbService(inMemoryOnly: true);
      final email = EmailService(secrets);
      final cal = CalendarService(secrets, skipPlatformInit: true);
      final voice = VoiceService(secrets, skipPlatformInit: true);

      var geminiRequests = 0;
      final client = MockClient.streaming((req, _) async {
        geminiRequests++;
        final sse = 'data: ${jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {'text': 'Got it.'},
                    ],
                  },
                },
              ],
            })}\n\n';
        return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
      });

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
      final settings = SettingsProvider(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        voice: voice,
        skipPlatformInit: true,
      );

      void Function(String words, bool isFinal)? emitResult;
      voice.micPermissionOverride = () async => true;
      voice.sttInitOverride = ({required onStatus, required onError}) async => true;
      voice.sttListenOverride = ({required onResult, onSoundLevel, localeId}) async {
        emitResult = onResult;
      };
      voice.sttStopOverride = () async {};

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: cp),
            ChangeNotifierProvider.value(value: tp),
            ChangeNotifierProvider.value(value: voice),
          ],
          child: const MaterialApp(home: ChatScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // Start mic in default mode (autoSend == false)
      await tester.tap(find.byIcon(Icons.mic_none_rounded));
      await tester.pump();
      emitResult!('Draft voice note', true);
      await tester.pump();
      await tester.tap(find.text('Stop'));
      await tester.pumpAndSettle();

      // Transcript sits in composer cleanly and did NOT trigger Gemini send
      expect(find.text('Draft voice note'), findsOneWidget);
      expect(geminiRequests, 0);

      // Now turn on autoSendVoiceTranscript and verify 2s countdown + Cancel!
      await voice.setAutoSendVoiceTranscript(true);
      await tester.pump();

      // Clear text field to tap mic again cleanly
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('composer_mic_send_btn')));
      await tester.pump();
      emitResult!('Cancelable voice note', true);
      await tester.pump();
      await tester.tap(find.text('Stop'));
      await tester.pump();

      expect(find.text('Sending in 2s...'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));

      expect(find.text('Sending in 2s...'), findsNothing);
      expect(find.text('Cancelable voice note'), findsOneWidget);
      expect(geminiRequests, 0);

      await db.close();
    });

    testWidgets(
        'IkyLiveScreen renders without overflow at 1.3x scale, supports barge-in tap, Repeat, Mute, and Switch to text',
        (tester) async {
      final secrets = await _buildSecrets();
      final db = LocalDbService(inMemoryOnly: true);
      final email = EmailService(secrets);
      final cal = CalendarService(secrets, skipPlatformInit: true);
      final elevenLabsDelay = Completer<void>();
      var ttsCalls = 0;
      final mockClient = MockClient.streaming((req, _) async {
        if (req.url.path.endsWith('/models')) {
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({
              'models': [
                {
                  'name': 'models/gemini-2.5-flash',
                  'supportedGenerationMethods': ['generateContent'],
                }
              ],
            }))),
            200,
          );
        }
        if (req.url.host.contains('elevenlabs')) {
          ttsCalls++;
          if (ttsCalls == 1 && !elevenLabsDelay.isCompleted) {
            await elevenLabsDelay.future;
          }
          return http.StreamedResponse(
            Stream.value(List<int>.filled(256, 7)),
            200,
          );
        }
        final sse = 'data: ${jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {'text': 'All clear on your schedule today.'},
                    ],
                  },
                },
              ],
            })}\n\n';
        return http.StreamedResponse(Stream.value(utf8.encode(sse)), 200);
      });

      final voice = VoiceService(
        secrets,
        skipPlatformInit: true,
        httpClient: mockClient,
      );
      void Function(String words, bool isFinal)? emitResult;
      void Function(double level)? emitLevel;
      voice.micPermissionOverride = () async => true;
      voice.sttInitOverride = ({required onStatus, required onError}) async => true;
      voice.sttListenOverride = ({required onResult, onSoundLevel, localeId}) async {
        emitResult = onResult;
        emitLevel = onSoundLevel;
      };
      voice.sttStopOverride = () async {};

      final agent = GeminiAgentService(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        httpClient: mockClient,
      );
      final tp = TaskProvider(db: db, voiceService: voice, skipAutoLoad: true);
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
        skipPlatformInit: true,
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: cp),
            ChangeNotifierProvider.value(value: tp),
            ChangeNotifierProvider.value(value: voice),
          ],
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: const MediaQueryData(
                size: Size(390, 844),
                textScaler: TextScaler.linear(1.3),
              ),
              child: child!,
            ),
            home: const IkyLiveScreen(autoStartListening: true),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Listening...'), findsOneWidget);
      emitLevel?.call(6.5);
      emitResult?.call('What is my schedule today', true);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('What is my schedule today'), findsOneWidget);

      // Tap Silence completion via stop -> sends live turn to Gemini -> starts speaking
      await voice.finishListening(emitFinal: true);
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        find.text('Iky is speaking'),
        findsOneWidget,
      );
      expect(
        find.text('Tap the orb anytime to interrupt'),
        findsOneWidget,
      );

      // Orb barge-in while speaking stops audio and resumes listening immediately!
      await tester.tap(find.byKey(const Key('iky_live_orb')));
      await tester.pump(const Duration(milliseconds: 160));
      await tester.pump(const Duration(milliseconds: 160));
      if (!elevenLabsDelay.isCompleted) elevenLabsDelay.complete();
      expect(find.text('Listening...'), findsOneWidget);

      await tester.tap(find.byKey(const Key('iky_live_mute_btn')));
      await tester.pump();
      expect(find.byTooltip('Unmute'), findsOneWidget);

      // Keyboard button (Switch to text) pops cleanly
      expect(find.byTooltip('Switch to text'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const Key('iky_live_keyboard_btn')));
      await tester.pumpAndSettle();

      await db.close();
    });

    testWidgets(
        'VoiceSettingsScreen updates silence wait, speech language & auto-send settings',
        (tester) async {
      final secrets = await _buildSecrets();
      final db = LocalDbService(inMemoryOnly: true);
      final email = EmailService(secrets);
      final cal = CalendarService(secrets, skipPlatformInit: true);
      final voice = VoiceService(secrets, skipPlatformInit: true);
      final settings = SettingsProvider(
        secrets: secrets,
        db: db,
        email: email,
        calendar: cal,
        voice: voice,
        skipPlatformInit: true,
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: voice),
          ],
          child: const MaterialApp(home: VoiceSettingsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('5s'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('5s'));
      await tester.pumpAndSettle();
      expect(voice.micSilenceSeconds, 5.0);

      await tester.tap(find.text('English (US)'));
      await tester.pumpAndSettle();
      expect(voice.micLocaleId, 'en_US');

      await tester.scrollUntilVisible(
        find.text('Auto-send when I finish'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Auto-send when I finish'));
      await tester.pumpAndSettle();
      expect(voice.autoSendVoiceTranscript, isTrue);

      await db.close();
    });
  });
}
