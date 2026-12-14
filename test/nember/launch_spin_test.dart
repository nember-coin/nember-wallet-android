import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:stackwallet/nember/ui/launch_spin.dart';

Widget _app({required bool ready}) => MaterialApp(
  home: NemberLaunchSpin(ready: ready, child: const Text("first screen")),
);

void main() {
  setUp(() {
    GoogleFonts.config.allowRuntimeFetching = false;
    NemberLaunchSpin.resetForTest();
  });

  testWidgets("turn finishes before the app is shown", (tester) async {
    await tester.pumpWidget(_app(ready: true));
    expect(find.text("first screen"), findsNothing);
    expect(find.byType(CustomPaint), findsWidgets);

    // Halfway through the turn: still the coin, even though the app is ready.
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text("first screen"), findsNothing);

    // Turn done: the app fades in under the coin, then the coin is gone.
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text("first screen"), findsOneWidget);
    expect(find.textContaining("Wallet", findRichText: true), findsNothing);
  });

  testWidgets("coin keeps glowing until a slow app is ready", (tester) async {
    await tester.pumpWidget(_app(ready: false));
    await tester.pump(const Duration(seconds: 3));
    expect(find.text("first screen"), findsNothing);
    expect(find.textContaining("Wallet", findRichText: true), findsOneWidget);

    await tester.pumpWidget(_app(ready: true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text("first screen"), findsOneWidget);
  });

  testWidgets("plays only once per process", (tester) async {
    await tester.pumpWidget(_app(ready: true));
    await tester.pump(const Duration(milliseconds: 1700));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_app(ready: true));
    expect(find.text("first screen"), findsOneWidget);
  });
}
