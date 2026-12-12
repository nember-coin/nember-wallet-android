// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.
//
// A server sends transactions as JSON ("verbose") with the raw bytes in
// "hex". The txid is the hash of the raw bytes (without witness data), so
// the raw bytes cannot be faked for a given txid, but the JSON fields next
// to them can. This checks that the JSON says the same as the raw bytes,
// then rewrites the fields the wallet reads (values, addresses, inputs,
// coinbase flag) from the raw bytes, so nothing else the server added is
// used. It has its own small, strict reader of the bytes.

import 'dart:typed_data';

import 'package:bs58check/bs58check.dart' as bs58check;
import 'package:crypto/crypto.dart' as crypto;

import 'header_proofs.dart';

class _In {
  _In(this.prevTxid, this.prevN, this.scriptSig, this.sequence);
  final String prevTxid;
  final int prevN;
  final String scriptSig;
  final int sequence;
}

class _Out {
  _Out(this.value, this.script);
  final BigInt value;
  final String script;
}

class _ParsedTx {
  _ParsedTx(this.version, this.txid, this.wtxid, this.inputs, this.outputs);
  final int version;
  final String txid;
  final String wtxid;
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
  // A 64-byte transaction could pass for an inner node of a merkle tree.
  if (raw.length == 64) throw NemberProofException("64-byte transaction");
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
    final scriptSig = bytesToHex(r.take(r.varint()));
    final sequence = r.u32();
    inputs.add(_In(bytesToHex(prev.reversed.toList()), n, scriptSig, sequence));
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
  // The txid is hashed over this form, so it must not be 64 bytes either.
  if (legacy.length == 64) throw NemberProofException("64-byte transaction");
  String hash256(List<int> b) => bytesToHex(
    crypto.sha256
        .convert(crypto.sha256.convert(b).bytes)
        .bytes
        .reversed
        .toList(),
  );
  return _ParsedTx(
    ByteData.sublistView(version).getUint32(0, Endian.little),
    hash256(legacy),
    hash256(raw),
    inputs,
    outputs,
  );
}

/// Transaction id of the raw transaction [rawHex] (legacy serialisation).
String nemberTxid(String rawHex) => _parse(hexToBytes(rawHex)).txid;

/// Base58 address of a standard output script, or null.
String? nemberScriptAddress(
  String scriptHex, {
  required int p2pkhPrefix,
  required int p2shPrefix,
}) {
  final b = hexToBytes(scriptHex);
  List<int>? payload;
  if (b.length == 25 &&
      b[0] == 0x76 &&
      b[1] == 0xa9 &&
      b[2] == 0x14 &&
      b[23] == 0x88 &&
      b[24] == 0xac) {
    payload = [p2pkhPrefix, ...b.sublist(3, 23)];
  } else if (b.length == 23 && b[0] == 0xa9 && b[1] == 0x14 && b[22] == 0x87) {
    payload = [p2shPrefix, ...b.sublist(2, 22)];
  }
  return payload == null ? null : bs58check.encode(Uint8List.fromList(payload));
}

/// Exact decimal NEMB string of [sats], e.g. "13.32005000".
String _coins(BigInt sats) {
  final s = sats.toString().padLeft(9, "0");
  return "${s.substring(0, s.length - 8)}.${s.substring(s.length - 8)}";
}

/// Throws [NemberProofException] unless [tx] is the transaction [txid] and
/// its "vin"/"vout" fields match its raw bytes. Then rewrites "txid",
/// "hash", "version", "vin" and "vout" from the raw bytes, with addresses
/// worked out from the output scripts, and drops the server's coinbase flags.
void nemberCheckVerboseTx(
  Map<String, dynamic> tx,
  String txid, {
  int p2pkhPrefix = 0x35,
  int p2shPrefix = 0x5c,
}) {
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

  tx["txid"] = parsed.txid;
  tx["hash"] = parsed.wtxid;
  tx["version"] = parsed.version;
  tx.remove("is_coinbase");
  tx.remove("is-coinbase");
  tx.remove("iscoinbase");
  tx["vin"] = [
    for (final i in parsed.inputs)
      parsed.isCoinbase
          ? {"coinbase": i.scriptSig, "sequence": i.sequence}
          : {
              "txid": i.prevTxid,
              "vout": i.prevN,
              "scriptSig": {"hex": i.scriptSig},
              "sequence": i.sequence,
            },
  ];
  tx["vout"] = [
    for (int n = 0; n < parsed.outputs.length; n++)
      _cleanOutput(n, parsed.outputs[n], p2pkhPrefix, p2shPrefix),
  ];
}

Map<String, dynamic> _cleanOutput(int n, _Out o, int p2pkh, int p2sh) {
  final address = nemberScriptAddress(
    o.script,
    p2pkhPrefix: p2pkh,
    p2shPrefix: p2sh,
  );
  return {
    "n": n,
    "value": _coins(o.value),
    "valueSat": o.value.toInt(),
    "scriptPubKey": {
      "hex": o.script,
      "addresses": [if (address != null) address],
    },
  };
}

/// Value in favils of output [n] of a checked verbose transaction.
BigInt nemberOutputSats(Map<String, dynamic> tx, int n) {
  final vout = tx["vout"];
  if (vout is! List || n < 0 || n >= vout.length || vout[n] is! Map) {
    throw NemberProofException("transaction output missing");
  }
  return _sats(vout[n] as Map<dynamic, dynamic>);
}

/// Output value in favils. "value" and "valueSat" must agree when both are
/// there; at least one must be.
BigInt _sats(Map<dynamic, dynamic> o) {
  final valueSat = o["valueSat"];
  final value = o["value"];
  BigInt? fromValue;
  if (value is String) {
    fromValue = _parseCoins(value);
  } else if (value is num) {
    fromValue = _parseCoins(value is int ? "$value" : value.toStringAsFixed(8));
  } else if (value != null) {
    throw NemberProofException("transaction output value is not a number");
  }
  if (valueSat != null && valueSat is! int) {
    throw NemberProofException("transaction output value is not a number");
  }
  final fromSat = valueSat == null ? null : BigInt.from(valueSat as int);
  if (fromValue != null && fromSat != null && fromValue != fromSat) {
    throw NemberProofException("transaction output values disagree");
  }
  final sats = fromSat ?? fromValue;
  if (sats == null) {
    throw NemberProofException("transaction output has no value");
  }
  return sats;
}

BigInt _parseCoins(String s) {
  if (!RegExp(r'^[0-9]{1,11}(\.[0-9]{1,8})?$').hasMatch(s)) {
    throw NemberProofException("transaction output value is not a number");
  }
  final parts = s.split(".");
  final frac = (parts.length > 1 ? parts[1] : "").padRight(8, "0");
  return BigInt.parse(parts[0]) * BigInt.from(100000000) + BigInt.parse(frac);
}
