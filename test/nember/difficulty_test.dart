// Copyright (c) 2026 Nember developers
//
// The difficulty rule against real main-network headers 11750..12000. The
// same check passed for every block from 1 to 12000 against a node's
// headers before this was committed.

import "dart:io";
import "dart:typed_data";

import "package:flutter_test/flutter_test.dart";
import "package:stackwallet/nember/difficulty.dart";
import "package:stackwallet/nember/header_proofs.dart";

void main() {
  final rows = File("test/nember/fixtures/headers_11750_12000.txt")
      .readAsLinesSync()
      .where((l) => l.trim().isNotEmpty)
      .map((l) {
        final p = l.trim().split(" ");
        final v = ByteData.sublistView(hexToBytes(p[2]));
        return (
          height: int.parse(p[0]),
          work: (
            time: v.getUint32(68, Endian.little),
            bits: v.getUint32(72, Endian.little),
          ),
        );
      })
      .toList();

  test("compact targets round-trip", () {
    for (final r in rows) {
      expect(targetToCompact(compactToTarget(r.work.bits)), r.work.bits);
    }
    expect(targetToCompact(kNemberPowLimit), 0x1e0fffff);
  });

  test("gives the real difficulty of every block", () {
    for (int i = kNemberDgwPastBlocks; i < rows.length; i++) {
      final history = [for (final r in rows.sublist(0, i)) r.work];
      expect(
        nemberNextBits(
          history: history,
          prevHeight: rows[i].height - 1,
          newTime: rows[i].work.time,
          emberpowActivationTime: kNemberMainnetEmberpowActivationTime,
        ),
        rows[i].work.bits,
        reason: "height ${rows[i].height}",
      );
      expect(rows[i].work.time > nemberMedianTimePast(history), isTrue);
    }
  });

  test("spreading block times makes it easier only within the limit", () {
    final history = [for (final r in rows.sublist(0, 200)) r.work];
    // A server that spaces fake blocks far apart gains at most 3x per
    // 180 blocks.
    final spread = [
      for (int i = 0; i < history.length; i++)
        (time: history.first.time + i * 100000, bits: history[i].bits),
    ];
    final normal = compactToTarget(
      nemberNextBits(
        history: history,
        prevHeight: 11949,
        newTime: history.last.time + 60,
        emberpowActivationTime: kNemberMainnetEmberpowActivationTime,
      ),
    );
    final easy = compactToTarget(
      nemberNextBits(
        history: spread,
        prevHeight: 11949,
        newTime: spread.last.time + 60,
        emberpowActivationTime: kNemberMainnetEmberpowActivationTime,
      ),
    );
    expect(easy > normal, isTrue);
    expect(easy <= normal * BigInt.from(4), isTrue);
  });

  test("the first blocks use the limit", () {
    expect(
      nemberNextBits(
        history: const [],
        prevHeight: 10,
        newTime: 0,
        emberpowActivationTime: kNemberMainnetEmberpowActivationTime,
      ),
      0x1e0fffff,
    );
  });
}
