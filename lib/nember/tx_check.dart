// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.
//
// A server sends transactions as JSON ("verbose") with the raw bytes in
// "hex". The txid is the hash of the raw bytes (without witness data), so
// the raw bytes cannot be faked for a given txid, but the JSON fields next
// to them can. This checks that the JSON the wallet reads says the same as
// the raw bytes. It has its own small, strict reader of the bytes.

import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import 'header_proofs.dart';

class _In {
  _In(this.prevTxid, this.prevN);
  final String prevTxid;
  final int prevN;
}

class _Out {
  _Out(this.value, this.script);
  final BigInt value;
  final String script;
}

class _ParsedTx {
  _ParsedTx(this.txid, this.inputs, this.outputs);
  final String txid;
  final List<_In> inputs;
  final List<_Out> outputs;

  bool get isCoinbase =>
      inputs.length == 1 &&
      inputs.single.prevTxid == "0" * 64 &&
      inputs.single.prevN == 0xffffffff;
}

class _Reader {
  _Reader(this.b);
  final Uint8List b;
  int pos = 0;

  Uint8List take(int n) {
    if (n < 0 || pos + n > b.length) {
      throw NemberProofException("transaction bytes too short");
    }
    final out = Uint8List.sublistView(b, pos, pos + n);
    pos += n;
    return out;
  }

  int u8() => take(1)[0];

  int u32() => ByteData.sublistView(take(4)).getUint32(0, Endian.little);

  BigInt u64() {
    final v = ByteData.sublistView(take(8));
    return (BigInt.from(v.getUint32(4, Endian.little)) << 32) +
        BigInt.from(v.getUint32(0, Endian.little));
  }

  int varint() {
    final first = u8();
    final int v;
    if (first < 0xfd) {
      v = first;
    } else if (first == 0xfd) {
      v = ByteData.sublistView(take(2)).getUint16(0, Endian.little);
    } else if (first == 0xfe) {
      v = u32();
    } else {
      throw NemberProofException("transaction count too large");
    }
    // Nothing in a transaction can be longer than the bytes left.
    if (v > b.length - pos) throw NemberProofException("bad transaction count");
    return v;
  }
}

_ParsedTx _parse(Uint8List raw) {
  final r = _Reader(raw);
  final version = r.take(4);
  final bool witness;
  if (raw.length > 6 && raw[4] == 0 && raw[5] == 1) {
    r.take(2);
    witness = true;
  } else {
    witness = false;
  }
  final ioStart = r.pos;
  final inputs = <_In>[];
  final nIn = r.varint();
  for (int i = 0; i < nIn; i++) {
    final prev = r.take(32);
    final n = r.u32();
    r.take(r.varint()); // scriptSig
    r.take(4); // sequence
    inputs.add(_In(bytesToHex(prev.reversed.toList()), n));
  }
  final outputs = <_Out>[];
  final nOut = r.varint();
  for (int i = 0; i < nOut; i++) {
    final value = r.u64();
    outputs.add(_Out(value, bytesToHex(r.take(r.varint()))));
  }
  final ioEnd = r.pos;
  if (witness) {
    for (int i = 0; i < nIn; i++) {
      final items = r.varint();
      for (int j = 0; j < items; j++) {
        r.take(r.varint());
      }
    }
  }
  final lockTime = r.take(4);
  if (r.pos != raw.length) {
    throw NemberProofException("transaction has extra bytes");
  }
  if (nIn == 0) throw NemberProofException("transaction has no inputs");
  final legacy = [
    ...version,
    ...Uint8List.sublistView(raw, ioStart, ioEnd),
    ...lockTime,
  ];
  final hash = crypto.sha256.convert(crypto.sha256.convert(legacy).bytes);
  return _ParsedTx(bytesToHex(hash.bytes.reversed.toList()), inputs, outputs);
}

/// Throws [NemberProofException] unless [tx] is the transaction [txid] and
/// its "vin"/"vout" fields match its raw bytes.
void nemberCheckVerboseTx(Map<String, dynamic> tx, String txid) {
  final hex = tx["hex"];
  if (hex is! String) throw NemberProofException("transaction has no hex");
  final parsed = _parse(hexToBytes(hex));
  if (parsed.txid != txid.toLowerCase() || tx["txid"] != parsed.txid) {
    throw NemberProofException("transaction id differs");
  }

  final vout = tx["vout"];
  if (vout is! List || vout.length != parsed.outputs.length) {
    throw NemberProofException("transaction outputs differ");
  }
  for (int i = 0; i < vout.length; i++) {
    final o = vout[i];
    final out = parsed.outputs[i];
    if (o is! Map || o["n"] != i) {
      throw NemberProofException("transaction outputs differ");
    }
    final script = (o["scriptPubKey"] as Map?)?["hex"];
    if (script is! String || script.toLowerCase() != out.script) {
      throw NemberProofException("transaction output script differs");
    }
    if (_sats(o) != out.value) {
      throw NemberProofException("transaction output value differs");
    }
  }

  final vin = tx["vin"];
  if (vin is! List || vin.length != parsed.inputs.length) {
    throw NemberProofException("transaction inputs differ");
  }
  for (int i = 0; i < vin.length; i++) {
    final v = vin[i];
    final input = parsed.inputs[i];
    if (v is! Map || parsed.isCoinbase != (v["coinbase"] != null)) {
      throw NemberProofException("transaction inputs differ");
    }
    if (!parsed.isCoinbase &&
        (v["txid"] != input.prevTxid || v["vout"] != input.prevN)) {
      throw NemberProofException("transaction inputs differ");
    }
  }
}

/// Value in favils of output [n] of a checked verbose transaction.
BigInt nemberOutputSats(Map<String, dynamic> tx, int n) {
  final vout = tx["vout"];
  if (vout is! List || n < 0 || n >= vout.length || vout[n] is! Map) {
    throw NemberProofException("transaction output missing");
  }
  return _sats(vout[n] as Map<dynamic, dynamic>);
}

/// Output value in favils from "valueSat", or exactly from "value".
BigInt _sats(Map<dynamic, dynamic> o) {
  final valueSat = o["valueSat"];
  if (valueSat is int) return BigInt.from(valueSat);
  final value = o["value"];
  if (value is num) {
    // Decimal string from the number, never floating point maths.
    final s = value is int ? "$value" : value.toStringAsFixed(8);
    final parts = s.split(".");
    final frac = (parts.length > 1 ? parts[1] : "").padRight(8, "0");
    return BigInt.parse(parts[0]) * BigInt.from(100000000) +
        BigInt.parse(frac.substring(0, 8));
  }
  throw NemberProofException("transaction output has no value");
}
