// Copyright (c) 2026 Nember developers

import "package:flutter_test/flutter_test.dart";
import "package:stackwallet/nember/pool.dart";

void main() {
  test("keeps the order and runs at most width at once", () async {
    int running = 0;
    int most = 0;
    final out = await nemberInParallel(List.generate(20, (i) => i), (i) async {
      running++;
      most = running > most ? running : most;
      await Future<void>.delayed(Duration(milliseconds: 20 - i));
      running--;
      return i * 2;
    }, width: 4);
    expect(out, List.generate(20, (i) => i * 2));
    expect(most, 4);
  });

  test("an empty list gives an empty result", () async {
    expect(await nemberInParallel(<int>[], (i) async => i), isEmpty);
  });

  test("the first error is thrown and no new tasks start", () async {
    final started = <int>[];
    await expectLater(
      nemberInParallel(List.generate(20, (i) => i), (i) async {
        started.add(i);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        if (i == 1) throw StateError("boom");
        return i;
      }, width: 2),
      throwsA(isA<StateError>()),
    );
    expect(started.length, lessThan(6));
  });
}
