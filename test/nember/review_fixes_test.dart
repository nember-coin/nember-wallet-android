// Copyright (c) 2026 Nember developers
//
// Checks for the fixes made after the security review of 2026-12-12:
// fee rate limits, Base58-only addresses and the reply line limit.

import "dart:async";
import "dart:typed_data";

import "package:coinlib_flutter/coinlib_flutter.dart" as coinlib;
import "package:flutter_test/flutter_test.dart";
import "package:stackwallet/nember/server_guard.dart";
import "package:stackwallet/nember/tls_pin.dart";
import "package:stackwallet/wallets/crypto_currency/crypto_currency.dart";
import "package:stackwallet/wallets/wallet/impl/nember_wallet.dart";

void main() {
  group("fee rate from the server", () {
    final floor = BigInt.from(1000000); // 0.01 NEMB/kB
    final cap = BigInt.from(10000000); // 0.1 NEMB/kB

    test("is raised to the relay fee and lowered to the cap", () {
      expect(nemberClampFeeRate(BigInt.from(-1), floor, cap), floor);
      expect(nemberClampFeeRate(BigInt.zero, floor, cap), floor);
      expect(
        nemberClampFeeRate(BigInt.from(2000000), floor, cap),
        BigInt.from(2000000),
      );
      expect(nemberClampFeeRate(BigInt.from(500000000), floor, cap), cap);
    });

    test("a huge relay fee from the server is capped too", () {
      expect(
        nemberClampFeeRate(BigInt.from(1), BigInt.from(900000000), cap),
        cap,
      );
    });

    test("the cap is 10x the node's minimum relay fee", () {
      final w = NemberWallet(CryptoCurrencyNetwork.main);
      final min = Nember(CryptoCurrencyNetwork.main).defaultFeeRate;
      expect(BigInt.from(w.maximumFeerate), min * BigInt.from(10));
    });
  });

  test("segwit (bech32) addresses are refused", () async {
    await coinlib.loadCoinlib();
    final main = Nember(CryptoCurrencyNetwork.main);
    final bech32 = coinlib.P2WPKHAddress.fromHash(
      Uint8List(20),
      hrp: "nemb",
    ).toString();
    expect(bech32, startsWith("nemb1"));
    expect(main.validateAddress(bech32), isFalse);
  });

  group("reply line limit", () {
    Future<(List<int>, Object?, bool)> run(
      List<List<int>> chunks,
      int max,
    ) async {
      bool closed = false;
      final got = <int>[];
      Object? error;
      final done = Completer<void>();
      nemberCapLines(
        Stream.fromIterable(chunks),
        () => closed = true,
        maxBytes: max,
      ).listen(
        got.addAll,
        onError: (Object e) => error = e,
        onDone: done.complete,
      );
      await done.future;
      return (got, error, closed);
    }

    List<int> b(String s) => s.codeUnits;

    test("normal lines pass, also when split across chunks", () async {
      final (got, error, closed) = await run([
        b("abc"),
        b("de\nfg"),
        b("h\n"),
      ], 5);
      expect(String.fromCharCodes(got), "abcde\nfgh\n");
      expect(error, isNull);
      expect(closed, isFalse);
    });

    test("a line that never ends closes the connection", () async {
      final (got, error, closed) = await run([b("abc"), b("def"), b("ghi")], 5);
      expect(String.fromCharCodes(got), "abc");
      expect(error, isA<NemberServerRejectedException>());
      expect(closed, isTrue);
    });

    test("a long line inside one chunk is caught", () async {
      final (_, error, closed) = await run([b("a\nbcdefghij\nk\n")], 5);
      expect(error, isA<NemberServerRejectedException>());
      expect(closed, isTrue);
    });
  });
}
