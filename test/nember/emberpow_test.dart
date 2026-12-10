// Copyright (c) 2026 Nember developers
//
// The same 17 node test vectors and main-network headers that the Nember
// node, the Python emberpow package and the web wallet are checked with.

import "dart:convert";
import "dart:io";
import "dart:typed_data";

import "package:flutter_test/flutter_test.dart";
import "package:stackwallet/nember/emberpow.dart";

const _mainnetActivationTime = 1796230801;

Uint8List _bytes(String hex) => Uint8List.fromList([
  for (int i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
]);

String _hex(Uint8List b) =>
    b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

dynamic _fixture(String name) =>
    jsonDecode(File("test/nember/fixtures/$name").readAsStringSync());

void main() {
  group("EmberPow light hash", () {
    final vectors = (_fixture("emberpow_vectors.json") as List)
        .cast<Map<String, dynamic>>();

    test("has the 17 test vectors of the node", () {
      expect(vectors.length, 17);
    });

    for (final v in vectors) {
      test("node vector at block ${v["block_number"]}", () {
        final got = emberpowLightHash(
          _bytes(v["header_hash"] as String),
          _bytes(v["mix_hash"] as String),
          BigInt.parse(v["nonce"] as String, radix: 16),
        );
        expect(_hex(got), v["final_hash"]);
      });
    }

    test("reproduces Ravencoin's published KawPow vector", () {
      // Independent check of the Keccak-f[800] code with Ravencoin's words
      // (cpp-kawpow progpow_test_vectors.hpp).
      final rvn = [0x72, ..."AVENCOINKAWPOW".codeUnits];
      final got = emberpowLightHash(
        Uint8List(32),
        _bytes(
          "6e97b47b134fda0c7888802988e1a373affeb28bcd813b6e9a0fc669c935d03a",
        ),
        BigInt.zero,
        constant: rvn,
      );
      expect(
        _hex(got),
        "e601a7257a70dc48fccc97a7330d704d776047623b92883d77111fb36870f3d1",
      );
    });

    test("refuses bad input", () {
      final z = Uint8List(32);
      final max = (BigInt.one << 64) - BigInt.one;
      expect(
        () => emberpowLightHash(Uint8List(31), z, BigInt.zero),
        throwsArgumentError,
      );
      expect(
        () => emberpowLightHash(z, Uint8List(33), BigInt.zero),
        throwsArgumentError,
      );
      expect(
        () => emberpowLightHash(z, z, BigInt.from(-1)),
        throwsArgumentError,
      );
      expect(
        () => emberpowLightHash(z, z, BigInt.one << 64),
        throwsArgumentError,
      );
      expect(() => emberpowLightHash(z, z, max), returnsNormally);
    });
  });

  group("main network headers", () {
    final rows = ((_fixture("mainnet_headers.json") as Map)["headers"] as List)
        .cast<Map<String, dynamic>>();

    for (final row in rows.where((r) => (r["height"] as int) > 0)) {
      test("block ${row["height"]}: hash, height field and proof of work", () {
        final h = NemberHeader.parse(
          _bytes(row["header"] as String),
          _mainnetActivationTime,
        );
        expect(h.hash, row["hash"]);
        expect(h.height, row["height"]);
        expect(h.version, 0x20000000);
        expect(h.meetsTarget, isTrue);
        expect(headerWork(h.bits) > BigInt.zero, isTrue);
      });
    }

    test("genesis is an 80-byte header with no computed hash", () {
      final g = rows.firstWhere((r) => r["height"] == 0);
      final h = NemberHeader.parse(
        _bytes(g["header"] as String),
        _mainnetActivationTime,
      );
      expect(h.raw.length, 80);
      expect(h.hash, "");
      expect(h.meetsTarget, isFalse);
    });

    test("consecutive headers link by previous hash", () {
      final byHeight = {for (final r in rows) r["height"] as int: r};
      int linked = 0;
      for (final r in rows) {
        final prev = byHeight[(r["height"] as int) - 1];
        if (prev == null) continue;
        final h = NemberHeader.parse(
          _bytes(r["header"] as String),
          _mainnetActivationTime,
        );
        expect(h.prevHash, prev["hash"]);
        linked++;
      }
      expect(linked, greaterThan(0));
    });

    test("a changed nonce breaks the proof of work", () {
      final row = rows.firstWhere((r) => (r["height"] as int) > 0);
      final raw = _bytes(row["header"] as String);
      raw[80] ^= 1;
      final h = NemberHeader.parse(raw, _mainnetActivationTime);
      expect(h.hash, isNot(row["hash"]));
    });
  });

  group("compact target", () {
    test("refuses negative, zero and overflowing targets", () {
      expect(() => bitsToTarget(0x1d800000), throwsFormatException);
      expect(() => bitsToTarget(0x1d000000), throwsFormatException);
      expect(() => bitsToTarget(0xff123456), throwsFormatException);
    });

    test("Bitcoin's genesis bits give the known target", () {
      expect(
        bitsToTarget(0x1d00ffff),
        BigInt.parse("ffff", radix: 16) << (8 * 26),
      );
    });
  });
}
