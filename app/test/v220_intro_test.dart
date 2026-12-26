import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iky_bot/widgets/iky_intro_overlay.dart';

void main() {
  testWidgets('IkyIntroOverlay completes in ~1.75s when ready and logs timeline', (tester) async {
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
    await tester.pump(const Duration(milliseconds: 900));
    expect(finished, isFalse);
    await tester.pump(const Duration(milliseconds: 650));
    expect(finished, isFalse); // 1.55s still finishing gentle dissolve
    await tester.pump(const Duration(milliseconds: 300));
    expect(finished, isTrue); // 1.85s completed cleanly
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
