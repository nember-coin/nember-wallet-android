// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.
//
// The node's difficulty rule (Dark Gravity Wave v3 as in src/pow.cpp of
// Nember Core) and its time rules, so that a server cannot hand the wallet
// cheap headers with an easy target of its own choosing.

/// Main-network proof-of-work limit (consensus.powLimit; kawpowLimit is the
/// same on Nember).
final BigInt kNemberPowLimit = BigInt.parse(
  "00000fffffffffffffffffffffffffffffffffffffffffffffffffffffffffff",
  radix: 16,
);

/// Blocks DGW looks back over.
const int kNemberDgwPastBlocks = 180;

/// Target block spacing in seconds.
const int kNemberTargetSpacing = 60;

/// How far ahead of the phone's clock a header time may be. The node allows
/// 12 minutes; the phone's clock may be off, so this is looser.
const int kNemberMaxFutureSeconds = 2 * 60 * 60;

/// Time and difficulty of one header, oldest first in lists.
typedef NemberWork = ({int time, int bits});

/// arith_uint256::SetCompact for valid (non-negative, non-overflowing) bits.
BigInt compactToTarget(int bits) {
  final size = (bits >> 24) & 0xff;
  final word = bits & 0x007fffff;
  if (size <= 3) return BigInt.from(word >> (8 * (3 - size)));
  return BigInt.from(word) << (8 * (size - 3));
}

/// arith_uint256::GetCompact.
int targetToCompact(BigInt target) {
  var size = (target.bitLength + 7) ~/ 8;
  int compact;
  if (size <= 3) {
    compact = target.toInt() << (8 * (3 - size));
  } else {
    compact = (target >> (8 * (size - 3))).toInt();
  }
  if (compact & 0x00800000 != 0) {
    compact >>= 8;
    size++;
  }
  return (compact & 0x007fffff) | (size << 24);
}

/// nBits the node requires for the block after [history] (oldest first; the
/// last entry is the previous block at [prevHeight]), with block time
/// [newTime]. [history] must hold at least [kNemberDgwPastBlocks] entries
/// once prevHeight reaches that many.
int nemberNextBits({
  required List<NemberWork> history,
  required int prevHeight,
  required int newTime,
  required int emberpowActivationTime,
}) {
  final limit = targetToCompact(kNemberPowLimit);
  if (prevHeight < kNemberDgwPastBlocks) return limit;
  if (history.length < kNemberDgwPastBlocks) {
    throw StateError("not enough history for the difficulty rule");
  }
  BigInt avg = BigInt.zero;
  int emberpowBlocks = 0;
  for (int n = 1; n <= kNemberDgwPastBlocks; n++) {
    final w = history[history.length - n];
    final target = compactToTarget(w.bits);
    avg = n == 1
        ? target
        : (avg * BigInt.from(n) + target) ~/ BigInt.from(n + 1);
    if (w.time >= emberpowActivationTime) emberpowBlocks++;
  }
  if (newTime >= emberpowActivationTime &&
      emberpowBlocks != kNemberDgwPastBlocks) {
    return limit;
  }
  final last = history.last.time;
  final first = history[history.length - kNemberDgwPastBlocks].time;
  const targetSpan = kNemberDgwPastBlocks * kNemberTargetSpacing;
  final actual = (last - first).clamp(targetSpan ~/ 3, targetSpan * 3);
  var next = avg * BigInt.from(actual) ~/ BigInt.from(targetSpan);
  if (next > kNemberPowLimit) next = kNemberPowLimit;
  return targetToCompact(next);
}

/// Median time of the last 11 blocks (GetMedianTimePast); a new block must
/// be later than this.
int nemberMedianTimePast(List<NemberWork> history) {
  final n = history.length < 11 ? history.length : 11;
  final times = [
    for (int i = history.length - n; i < history.length; i++) history[i].time,
  ]..sort();
  return times[n ~/ 2];
}
