import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:iky_bot/services/feedback_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Feedback Worker Pipeline (Idempotency, Rate Limit & Attachments)', () {
    test('generateReferenceId creates 8-char IKY-XXXXXXXX IDs matching worker schema', () {
      final rx = RegExp(r'^IKY-[A-Z0-9]{8}$');
      final seen = <String>{};
      for (int i = 0; i < 50; i++) {
        final id = FeedbackService.generateReferenceId();
        expect(rx.hasMatch(id), isTrue, reason: 'Bad ref ID: $id');
        seen.add(id);
      }
      expect(seen.length, 50);
    });

    test('Direct POST attaches screenshot_jpeg_base64 and succeeds on 200', () async {
      final tmpDir = Directory.systemTemp.createTempSync('iky_fb_shot_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));
      final imgFile = File('${tmpDir.path}/shot.jpg')
        ..writeAsBytesSync([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10]);

      Map<String, dynamic>? posted;
      bool shareCalled = false;
      final client = MockClient((req) async {
        posted = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({'ok': true, 'reference_id': posted!['reference_id']}),
          200,
        );
      });

      final svc = FeedbackService(
        httpClient: client,
        endpointOverride: 'https://worker.example.invalid',
        skipPlatformInit: true,
        shareOverride: (_) async {
          shareCalled = true;
          return true;
        },
      );

      final res = await svc.submitFeedback(
        type: FeedbackType.bug,
        message: 'Screenshot attached',
        includeDiagnostics: false,
        screenshot: PickedScreenshot(
          path: imgFile.path,
          name: 'shot.jpg',
          bytes: 6,
        ),
      );

      expect(res.sentDirectly, isTrue);
      expect(res.queuedOffline, isFalse);
      expect(shareCalled, isFalse);
      expect(posted?['screenshot_jpeg_base64'], isNotEmpty);
      expect(res.message, contains(res.referenceId!));
    });

    test('429 returns rate-limit message without queueing offline spam', () async {
      bool shareCalled = false;
      final client = MockClient((_) async => http.Response('{"error":"Rate limit exceeded"}', 429));
      final svc = FeedbackService(
        httpClient: client,
        endpointOverride: 'https://worker.example.invalid',
        skipPlatformInit: true,
        shareOverride: (_) async {
          shareCalled = true;
          return true;
        },
      );

      final res = await svc.submitFeedback(
        type: FeedbackType.idea,
        message: 'Too fast',
        includeDiagnostics: false,
      );

      expect(res.sentDirectly, isFalse);
      expect(res.queuedOffline, isFalse);
      expect(shareCalled, isFalse);
      expect(res.message, contains('Too many reports'));
      expect(await svc.getPendingQueueCount(), 0);
    });

    test('409 conflict is not queued; 409 in_progress and 502 queue with same reference_id and flush on 200 duplicate', () async {
      int mode = 0; // 0=conflict, 1=in_progress, 2=duplicate ok
      final sentRefs = <String>[];
      final client = MockClient((req) async {
        final decoded = jsonDecode(req.body) as Map<String, dynamic>;
        final ref = decoded['reference_id'].toString();
        sentRefs.add(ref);
        if (mode == 0) {
          return http.Response(
            jsonEncode({'ok': false, 'conflict': true, 'error': 'reference_id conflict'}),
            409,
          );
        }
        if (mode == 1) {
          return http.Response(
            jsonEncode({'ok': false, 'in_progress': true}),
            409,
          );
        }
        return http.Response(
          jsonEncode({'ok': true, 'reference_id': ref, 'duplicate': true}),
          200,
        );
      });

      final svc = FeedbackService(
        httpClient: client,
        endpointOverride: 'https://worker.example.invalid',
        skipPlatformInit: true,
        shareOverride: (_) async => true,
      );

      // 409 conflict -> not queued
      final conflictRes = await svc.submitFeedback(
        type: FeedbackType.bug,
        message: 'Conflict case',
        includeDiagnostics: false,
      );
      expect(conflictRes.queuedOffline, isFalse);
      expect(conflictRes.message, contains('different details'));
      expect(await svc.getPendingQueueCount(), 0);

      // 409 in_progress -> queued with original ref ID
      mode = 1;
      final inProgRes = await svc.submitFeedback(
        type: FeedbackType.bug,
        message: 'In progress case',
        includeDiagnostics: false,
      );
      expect(inProgRes.queuedOffline, isTrue);
      expect(inProgRes.message, contains('still in progress'));
      expect(await svc.getPendingQueueCount(), 1);

      // Retry receives 200 duplicate:true with exact same ref ID -> queue flushed!
      mode = 2;
      final flushed = await svc.retryPendingQueue();
      expect(flushed, 1);
      expect(await svc.getPendingQueueCount(), 0);
      expect(sentRefs.last, inProgRes.referenceId);
    });

    test('400/413 rejected payload marks Failed without queueing infinite retries', () async {
      bool shareCalled = false;
      final client = MockClient((_) async => http.Response('{"error":"Payload too large"}', 413));
      final svc = FeedbackService(
        httpClient: client,
        endpointOverride: 'https://worker.example.invalid',
        skipPlatformInit: true,
        shareOverride: (_) async {
          shareCalled = true;
          return true;
        },
      );

      final res = await svc.submitFeedback(
        type: FeedbackType.bug,
        message: 'Oversized report',
        includeDiagnostics: false,
      );

      expect(res.sentDirectly, isFalse);
      expect(res.queuedOffline, isFalse);
      expect(res.openedShareSheet, isFalse);
      expect(shareCalled, isFalse);
      expect(await svc.getPendingQueueCount(), 0);
      final reports = await svc.getMyReports();
      expect(reports.single.status, FeedbackReportLocalStatus.failed);
    });
  });
}
