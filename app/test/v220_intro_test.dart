import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iky_bot/widgets/iky_intro_overlay.dart';

void main() {
  testWidgets('IkyIntroOverlay matches 72dp start -> 58dp + 10dp gap + 56sp centered lockup on real phone sizes', (tester) async {
    for (final phoneSize in const [Size(412, 915), Size(360, 780)]) {
      await tester.binding.setSurfaceSize(phoneSize);
      bool finished = false;

      await tester.pumpWidget(
        MaterialApp(
          home: IkyIntroOverlay(
            key: ValueKey(phoneSize),
            appReady: true,
            onFinished: () => finished = true,
          ),
        ),
      );

      final markFinder = find.descendant(
        of: find.byType(IkyIntroOverlay),
        matching: find.byType(CustomPaint),
      );

      // t = 0ms: icon centered at exact 72dp tall, zero transparent padding (width = 72 * 0.34).
      final startPaintBox = tester.getRect(markFinder);
      expect(startPaintBox.height, closeTo(72.0, 0.2));
      expect(startPaintBox.width, closeTo(72.0 * 0.34, 0.2));
      expect(startPaintBox.center.dx, closeTo(phoneSize.width / 2, 0.5));
      expect(startPaintBox.center.dy, closeTo(phoneSize.height / 2, 0.5));
      expect(finished, isFalse);

      // t = 150ms (0-300ms dot bounce phase): icon still centered at 72dp.
      await tester.pump(const Duration(milliseconds: 150));
      final bounceBox = tester.getRect(markFinder);
      expect(bounceBox.height, closeTo(72.0, 0.2));
      expect(bounceBox.center.dx, closeTo(phoneSize.width / 2, 0.5));
      expect(finished, isFalse);

      // t = 950ms (hold phase 900-1400ms): icon scaled to 58dp, 10dp gap to 56sp "Iky",
      // combined group horizontally and vertically centered.
      await tester.pump(const Duration(milliseconds: 800));
      final endIcon = tester.getRect(markFinder);
      final endText = tester.getRect(find.text('Iky'));
      expect(endIcon.height, closeTo(58.0, 0.3));
      expect(endText.left - endIcon.right, closeTo(10.0, 0.5));
      final groupCenterX = (endIcon.left + endText.right) / 2;
      final groupCenterY = (endIcon.top + endIcon.bottom) / 2;
      expect(groupCenterX, closeTo(phoneSize.width / 2, 0.8));
      expect(groupCenterY, closeTo(phoneSize.height / 2, 1.0));
      expect(finished, isFalse);

      // t = 1400ms: still visible (starting crossfade 1400-1800ms).
      await tester.pump(const Duration(milliseconds: 450));
      expect(finished, isFalse);

      // t = 1850ms: crossfade finished cleanly.
      await tester.pump(const Duration(milliseconds: 450));
      expect(finished, isTrue);
      expect(tester.takeException(), isNull);
    }
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('IkyIntroOverlay holds during 900-1400ms when appReady is false, then crossfades once ready', (tester) async {
    bool finished = false;
    await tester.pumpWidget(
      MaterialApp(
        home: IkyIntroOverlay(
          appReady: false,
          onFinished: () => finished = true,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 2200));
    expect(finished, isFalse);

    await tester.pumpWidget(
      MaterialApp(
        home: IkyIntroOverlay(
          appReady: true,
          onFinished: () => finished = true,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(finished, isTrue);
  });

  testWidgets('IkyIntroOverlay supports tap-to-skip and 500ms reduced-motion fade', (tester) async {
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
    await tester.pump(const Duration(milliseconds: 250));
    expect(reducedDone, isFalse);
    await tester.pump(const Duration(milliseconds: 350));
    expect(reducedDone, isTrue);
  });
}
