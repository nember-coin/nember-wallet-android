// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.
//
// EmberPow light hash and block header checks, ported from the Nember web
// wallet (emberpow.ts) and checked against the same node test vectors.
//
// The light hash is progpow::hash_no_verify() of the Nember node: two
// Keccak-f[800] permutations whose free state words hold the 15-character
// constant "NEMBER-EMBERPOW". It does NOT touch the 2.5 GB DAG, so the
// mix_hash inside a header is taken on trust: a server that wants to lie can
// find a mix_hash that meets the target cheaply. These checks catch broken or
// careless servers. Protection against a lying server comes from comparing
// two servers and from checkpoints.

import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

const int _mask32 = 0xffffffff;

final List<int> nemberEmberpowConstant = List.unmodifiable(
  'NEMBER-EMBERPOW'.codeUnits,
);

const List<int> _rc = [
  0x00000001, 0x00008082, 0x0000808a, 0x80008000, 0x0000808b, 0x80000001, //
  0x80008081, 0x00008009, 0x0000008a, 0x00000088, 0x80008009, 0x8000000a,
  0x8000808b, 0x0000008b, 0x00008089, 0x00008003, 0x00008002, 0x00000080,
  0x0000800a, 0x8000000a, 0x80008081, 0x00008080,
];

// Keccak rotation offsets for lane x + 5*y, reduced to 32-bit lanes.
final List<int> _rho = [
  0, 1, 62, 28, 27, 36, 44, 6, 55, 20, 3, 10, 43, 25, 39, 41, 45, 15, 21, //
  8, 18, 2, 61, 56, 14,
].map((r) => r % 32).toList(growable: false);

int _rol(int x, int s) {
  x &= _mask32;
  if (s == 0) return x;
  return ((x << s) | (x >> (32 - s))) & _mask32;
}

/// Keccak-f[800], 22 rounds, on 25 uint32 lanes.
List<int> keccakF800(List<int> state) {
  if (state.length != 25) throw ArgumentError('state must have 25 lanes');
  var a = state.map((v) => v & _mask32).toList();
  final b = List<int>.filled(25, 0);
  for (final rc in _rc) {
    final c = List<int>.generate(
      5,
      (x) => (a[x] ^ a[x + 5] ^ a[x + 10] ^ a[x + 15] ^ a[x + 20]) & _mask32,
    );
    final d = List<int>.generate(
      5,
      (x) => (c[(x + 4) % 5] ^ _rol(c[(x + 1) % 5], 1)) & _mask32,
    );
    a = List<int>.generate(25, (i) => (a[i] ^ d[i % 5]) & _mask32);
    for (int x = 0; x < 5; x++) {
      for (int y = 0; y < 5; y++) {
        b[y + 5 * ((2 * x + 3 * y) % 5)] = _rol(a[x + 5 * y], _rho[x + 5 * y]);
      }
    }
    a = List<int>.generate(25, (i) {
      final row = 5 * (i ~/ 5);
      return (b[i] ^ ((~b[row + ((i + 1) % 5)]) & b[row + ((i + 2) % 5)])) &
          _mask32;
    });
    a[0] = (a[0] ^ rc) & _mask32;
  }
  return a;
}

List<int> _words(Uint8List bytes) {
  final v = ByteData.sublistView(bytes);
  return List<int>.generate(
    bytes.length ~/ 4,
    (i) => v.getUint32(4 * i, Endian.little),
  );
}

/// Final hash of hash_no_verify(), 32 bytes, same as emberpow.light_verify()
/// in Python and lightHash() in the web wallet.
Uint8List emberpowLightHash(
  Uint8List headerHash,
  Uint8List mixHash,
  BigInt nonce, {
  List<int>? constant,
}) {
  final k = constant ?? nemberEmberpowConstant;
  if (headerHash.length != 32 || mixHash.length != 32) {
    throw ArgumentError('hashes must be 32 bytes');
  }
  if (k.length != 15) throw ArgumentError('constant must have 15 words');
  if (nonce.isNegative || nonce.bitLength > 64) {
    throw ArgumentError('nonce must be a 64-bit unsigned integer');
  }
  final lo = (nonce & BigInt.from(_mask32)).toInt();
  final hi = (nonce >> 32).toInt();
  final seed = keccakF800([..._words(headerHash), lo, hi, ...k]).sublist(0, 8);
  final out = keccakF800([...seed, ..._words(mixHash), ...k.sublist(0, 9)])
      .sublist(0, 8);
  final res = Uint8List(32);
  final v = ByteData.sublistView(res);
  for (int i = 0; i < 8; i++) {
    v.setUint32(4 * i, out[i], Endian.little);
  }
  return res;
}

Uint8List _reverse(Uint8List b) => Uint8List.fromList(b.reversed.toList());

Uint8List _sha256d(Uint8List b) => Uint8List.fromList(
  crypto.sha256.convert(crypto.sha256.convert(b).bytes).bytes,
);

String _hex(Uint8List b) =>
    b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

class NemberHeader {
  NemberHeader._({
    required this.raw,
    required this.version,
    required this.prevHash,
    required this.merkleRoot,
    required this.time,
    required this.bits,
    required this.height,
    required this.hash,
  });

  final Uint8List raw;
  final int version;

  /// Display (big-endian) order hex.
  final String prevHash;
  final String merkleRoot;
  final int time;
  final int bits;

  /// nHeight field of 120-byte EmberPow headers; null for the genesis header.
  final int? height;

  /// Block hash in display order; empty for the pre-EmberPow genesis header,
  /// which the caller must compare byte for byte with the known one.
  final String hash;

  /// Decode one header and compute its block hash.
  factory NemberHeader.parse(Uint8List raw, int activationTime) {
    if (raw.length != 80 && raw.length != 120) {
      throw const FormatException('bad header length');
    }
    final v = ByteData.sublistView(raw);
    final time = v.getUint32(68, Endian.little);
    String hash;
    int? height;
    if (time >= activationTime) {
      if (raw.length != 120) {
        throw const FormatException('EmberPow header must be 120 bytes');
      }
      height = v.getUint32(76, Endian.little);
      final nonce = BigInt.parse(
        _hex(_reverse(Uint8List.sublistView(raw, 80, 88))),
        radix: 16,
      );
      hash = _hex(
        emberpowLightHash(
          _reverse(_sha256d(Uint8List.sublistView(raw, 0, 80))),
          _reverse(Uint8List.sublistView(raw, 88, 120)),
          nonce,
        ),
      );
    } else {
      if (raw.length != 80) {
        throw const FormatException('pre-EmberPow header must be 80 bytes');
      }
      hash = '';
    }
    return NemberHeader._(
      raw: raw,
      version: v.getUint32(0, Endian.little),
      prevHash: _hex(_reverse(Uint8List.sublistView(raw, 4, 36))),
      merkleRoot: _hex(_reverse(Uint8List.sublistView(raw, 36, 68))),
      time: time,
      bits: v.getUint32(72, Endian.little),
      height: height,
      hash: hash,
    );
  }

  bool get meetsTarget =>
      hash.isNotEmpty && BigInt.parse(hash, radix: 16) <= bitsToTarget(bits);
}

/// Target from compact nBits. Negative or overflowing encodings are refused.
BigInt bitsToTarget(int bits) {
  final exp = (bits >> 24) & 0xff;
  final mant = bits & 0x007fffff;
  if (bits & 0x00800000 != 0) throw const FormatException('negative target');
  if (mant == 0) throw const FormatException('zero target');
  final t = exp <= 3
      ? BigInt.from(mant >> (8 * (3 - exp)))
      : BigInt.from(mant) << (8 * (exp - 3));
  if (t >= BigInt.one << 256) throw const FormatException('target overflow');
  return t;
}

/// Amount of work a header proves, as Bitcoin Core's GetBlockProof().
BigInt headerWork(int bits) {
  final t = bitsToTarget(bits);
  return (BigInt.one << 256) ~/ (t + BigInt.one);
}
