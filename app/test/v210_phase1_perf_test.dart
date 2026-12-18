import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iky_bot/providers/settings_provider.dart';
import 'package:iky_bot/screens/settings_sub_screens.dart';
import 'package:iky_bot/services/calendar_service.dart';
import 'package:iky_bot/services/email_service.dart';
import 'package:iky_bot/services/local_db_service.dart';
import 'package:iky_bot/services/secret_store_service.dart';
import 'package:iky_bot/services/voice_service.dart';
import 'package:iky_bot/theme/app_colors.dart';
import 'package:iky_bot/utils/performance_tracker.dart';
import 'package:iky_bot/widgets/voice_orb_widget.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<SettingsProvider> _buildSettings() async {
  SharedPreferences.setMockInitialValues({});
  final secrets = SecretStoreService(skipPlatformInit: true);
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
    autoInit: false,
  );
  return settings;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PerformanceTracker.instance.resetStats();
  });

  group('v2.1.0 Phase 1 — PerformanceTracker & Smooth Mode', () {
    test('PerformanceTracker computes p50/p90/p99, over16/over33 percentages & engages Auto Smooth Mode on >20% 3s jank', () async {
      final t = PerformanceTracker.instance;
      t.setDeviceMetaForTest(refreshRateHz: 120.0, deviceModel: 'Test Phone');
      expect(t.autoSmoothEngaged, isFalse);

      final base = DateTime(2026, 12, 18, 12, 0, 0);
      // 14 fast frames (6ms) + 6 janky frames (24ms..40ms) => 30% > 20% jank in 3s
      for (int i = 0; i < 14; i++) {
        t.recordFrameMs(
          buildMs: 3.0,
          rasterMs: 3.0,
          screen: 'Chat',
          interaction: 'scroll',
          timestamp: base.add(Duration(milliseconds: i * 16)),
        );
      }
      for (int i = 0; i < 6; i++) {
        t.recordFrameMs(
          buildMs: 20.0,
          rasterMs: i < 3 ? 4.0 : 18.0,
          screen: 'Chat',
          interaction: 'scroll',
          timestamp: base.add(Duration(milliseconds: (14 + i) * 16)),
        );
      }

      expect(t.autoSmoothEngaged, isTrue);
      final stats = t.snapshotBuckets().single;
      expect(stats.key, 'Chat / scroll');
      expect(stats.frameCount, 20);
      expect(stats.over16Pct, closeTo(30.0, 0.1));
      expect(stats.over33Pct, closeTo(15.0, 0.1));
      expect(stats.totalP90Ms, greaterThan(20.0));

      final report = t.formatReport(smoothModeLabel: 'Auto');
      expect(report, contains('Device: Test Phone'));
      expect(report, contains('Display: 120 Hz (budget 8.3 ms)'));
      expect(report, contains('Chat / scroll'));
      expect(report, contains('auto-engaged'));
    });

    test('SettingsProvider persists SmoothModePreference (Auto default, On, Off) and tracks autoSmoothEngaged', () async {
      final settings = await _buildSettings();
      expect(settings.smoothMode, SmoothModePreference.auto);
      expect(settings.isSmoothModeActive, isFalse);

      PerformanceTracker.instance.setAutoSmoothEngagedForTest(true);
      expect(settings.isSmoothModeActive, isTrue);
      expect(settings.smoothModeLabel, 'Auto (simplified)');

      await settings.setSmoothMode(SmoothModePreference.off);
      expect(settings.isSmoothModeActive, isFalse);

      await settings.setSmoothMode(SmoothModePreference.on);
      expect(settings.isSmoothModeActive, isTrue);
    });

    testWidgets('AppearanceSettingsScreen shows Smooth mode Auto / On / Off options', (tester) async {
      final settings = await _buildSettings();
      await tester.pumpWidget(
        ChangeNotifierProvider<SettingsProvider>.value(
          value: settings,
          child: const MaterialApp(home: AppearanceSettingsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Smooth mode'), findsOneWidget);
      expect(find.text('Auto'), findsOneWidget);
      expect(find.text('On'), findsOneWidget);
      expect(find.text('Off'), findsOneWidget);

      await tester.tap(find.text('On'));
      await tester.pumpAndSettle();
      expect(settings.smoothMode, SmoothModePreference.on);
    });

    testWidgets('Hidden diagnostic dialog includes Performance tab and Copy/share report button', (tester) async {
      final settings = await _buildSettings();
      PerformanceTracker.instance.recordFrameMs(
        buildMs: 4.5,
        rasterMs: 5.5,
        screen: 'Home',
        interaction: 'idle',
      );
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = ((call.arguments as Map)['text'] ?? '').toString();
          }
          return null;
        },
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            Provider<LocalDbService?>.value(value: null),
          ],
          child: MaterialApp(
            home: Builder(
              builder: (ctx) => Scaffold(
                body: TextButton(
                  onPressed: () =>
                      showDiagnosticLogSheet(ctx, IkyPalette.of(ctx)),
                  child: const Text('Open Diag'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Diag'));
      await tester.pumpAndSettle();
      expect(find.text('Performance'), findsOneWidget);
      await tester.ensureVisible(find.text('Performance'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Performance'));
      await tester.pumpAndSettle();

      expect(find.text('Copy/share report'), findsOneWidget);
      expect(find.textContaining('Home / idle'), findsOneWidget);

      await tester.tap(find.text('Copy/share report'));
      await tester.pumpAndSettle();
      expect(copied, contains('Iky Performance Report'));
      expect(copied, contains('Home / idle'));
    });

    testWidgets('VoiceOrbWidget CustomPainter builds cleanly in normal and Smooth mode', (tester) async {
      final settings = await _buildSettings();
      await tester.pumpWidget(
        ChangeNotifierProvider<SettingsProvider>.value(
          value: settings,
          child: const MaterialApp(
            home: Scaffold(
              body: VoiceOrbWidget(
                isListening: false,
                isSpeaking: false,
                showIdleOrb: true,
                showLabel: false,
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(CustomPaint), findsWidgets);

      await settings.setSmoothMode(SmoothModePreference.on);
      await tester.pump(const Duration(milliseconds: 50));
      expect(settings.isSmoothModeActive, isTrue);
    });
  });
}
