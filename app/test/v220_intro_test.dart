import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iky_bot/widgets/iky_intro_overlay.dart';

void main() {
  testWidgets('IkyIntroOverlay completes in ~2.8s when ready and logs timeline', (tester) async {
    bool finished = false;
    await tester.pumpWidget(
      MaterialApp(
        home: IkyIntroOverlay(
          appReady: true,
          onFinished: () => finished = true,
        ),
      ),
    );
    expect(finished, isFalse);
    await tester.pump(const Duration(milliseconds: 1200));
    expect(finished, isFalse);
    await tester.pump(const Duration(milliseconds: 1400));
    expect(finished, isFalse); // 2.6s still finishing glide
    await tester.pump(const Duration(milliseconds: 300));
    expect(finished, isTrue); // 2.9s completed cleanly
  });

  testWidgets('IkyIntroOverlay holds when appReady is false, then completes once ready', (tester) async {
    bool finished = false;
    await tester.pumpWidget(
      MaterialApp(
        home: IkyIntroOverlay(
          appReady: false,
          onFinished: () => finished = true,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 3200));
    expect(finished, isFalse);

    await tester.pumpWidget(
      MaterialApp(
        home: IkyIntroOverlay(
          appReady: true,
          onFinished: () => finished = true,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 900));
    expect(finished, isTrue);
  });

  testWidgets('IkyIntroOverlay supports tap-to-skip and 600ms reduced-motion fade', (tester) async {
    bool skipped = false;
    await tester.pumpWidget(
      MaterialApp(
        home: IkyIntroOverlay(
          appReady: true,
          onFinished: () => skipped = true,
        ),
      ),
    );
    await tester.tap(find.byType(IkyIntroOverlay));
    await tester.pump();
    expect(skipped, isTrue);

    bool reducedDone = false;
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: IkyIntroOverlay(
            appReady: true,
            onFinished: () => reducedDone = true,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(reducedDone, isFalse);
    await tester.pump(const Duration(milliseconds: 400));
    expect(reducedDone, isTrue);
  });
}
