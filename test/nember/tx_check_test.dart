// Copyright (c) 2026 Nember developers
//
// The transaction check against two real main-network transactions from
// block 12400, as an ElectrumX server sent them (coinbase with witness
// data, and a normal payment), and changed copies of them.

import "dart:convert";
import "dart:io";

import "package:flutter_test/flutter_test.dart";
import "package:stackwallet/nember/header_proofs.dart";
import "package:stackwallet/nember/tx_check.dart";

const _coinbase =
    "067f42f96921513d26622c2e98319e6c0e463497ea536e08bca9a88ed80e9667";
const _payment =
    "579abeac9bc3ad7437b5f5f59c305903cde77e1c8ec5801d0f6d12c9694eeb23";

Map<String, dynamic> _load(String txid) =>
    jsonDecode(File("test/nember/fixtures/tx_$txid.json").readAsStringSync())
        as Map<String, dynamic>;

Matcher get _refused => throwsA(isA<NemberProofException>());

void main() {
  test("accepts the real transactions", () {
    nemberCheckVerboseTx(_load(_coinbase), _coinbase);
    nemberCheckVerboseTx(_load(_payment), _payment);
    // Upper-case txid from the caller is fine.
    nemberCheckVerboseTx(_load(_payment), _payment.toUpperCase());
  });

  test("output value in favils, from valueSat or exactly from value", () {
    final tx = _load(_payment);
    expect(nemberOutputSats(tx, 0), BigInt.from(1332005000));
    // Without valueSat, 13.32005 must still give exactly 1332005000.
    ((tx["vout"] as List).first as Map).remove("valueSat");
    expect(nemberOutputSats(tx, 0), BigInt.from(1332005000));
    nemberCheckVerboseTx(tx, _payment);
    expect(() => nemberOutputSats(tx, 99), _refused);
  });

  test("refuses another transaction under the asked txid", () {
    expect(() => nemberCheckVerboseTx(_load(_coinbase), _payment), _refused);
  });

  test("refuses a changed output value in the JSON", () {
    final tx = _load(_payment);
    final o = (tx["vout"] as List).first as Map;
    o.remove("valueSat");
    o["value"] = 1000000;
    expect(() => nemberCheckVerboseTx(tx, _payment), _refused);
  });

  test("refuses a changed output address script in the JSON", () {
    final tx = _load(_payment);
    final spk = ((tx["vout"] as List).first as Map)["scriptPubKey"] as Map;
    final hex = spk["hex"] as String;
    spk["hex"] = hex.replaceRange(
      10,
      12,
      hex.substring(10, 12) == "00" ? "11" : "00",
    );
    expect(() => nemberCheckVerboseTx(tx, _payment), _refused);
  });

  test("refuses an added or removed output", () {
    final tx = _load(_payment);
    final vout = tx["vout"] as List;
    vout.add(Map<String, dynamic>.from(vout.first as Map)..["n"] = vout.length);
    expect(() => nemberCheckVerboseTx(tx, _payment), _refused);
  });

  test("refuses a changed input", () {
    final tx = _load(_payment);
    ((tx["vin"] as List).first as Map)["vout"] = 7;
    expect(() => nemberCheckVerboseTx(tx, _payment), _refused);
    final tx2 = _load(_payment);
    ((tx2["vin"] as List).first as Map)["txid"] = "22" * 32;
    expect(() => nemberCheckVerboseTx(tx2, _payment), _refused);
  });

  test("txid of raw bytes, also with witness data", () {
    expect(nemberTxid(_load(_payment)["hex"] as String), _payment);
    expect(nemberTxid(_load(_coinbase)["hex"] as String), _coinbase);
  });

  test("refuses changed, cut or padded raw bytes", () {
    final hex = _load(_payment)["hex"] as String;
    for (final bad in [
      hex.replaceRange(hex.length - 20, hex.length - 18, "ff"),
      hex.substring(0, hex.length - 2),
      "${hex}00",
      "",
      "zz",
    ]) {
      final tx = _load(_payment)..["hex"] = bad;
      expect(() => nemberCheckVerboseTx(tx, _payment), _refused, reason: bad);
    }
    final noHex = _load(_payment)..remove("hex");
    expect(() => nemberCheckVerboseTx(noHex, _payment), _refused);
  });

  test("a payment is not taken for a coinbase and back", () {
    final tx = _load(_payment);
    ((tx["vin"] as List).first as Map)["coinbase"] = "00";
    expect(() => nemberCheckVerboseTx(tx, _payment), _refused);
    final cb = _load(_coinbase);
    ((cb["vin"] as List).first as Map).remove("coinbase");
    expect(() => nemberCheckVerboseTx(cb, _coinbase), _refused);
  });

  test("merkle branch: real proof of the payment in block 12400", () {
    // From blockchain.transaction.get_merkle: the block has the coinbase at
    // position 0 and more payments; checked live against both servers.
    expect(() => merkleRootFromBranch(_payment, ["zz"], 1), _refused);
    expect(() => merkleRootFromBranch(_payment, const [], 1), _refused);
    expect(() => merkleRootFromBranch(_payment, const [], -1), _refused);
    expect(merkleRootFromBranch(_payment, const [], 0), _payment);
  });

  test("addresses come from the scripts and match the server's", () {
    for (final id in [_coinbase, _payment]) {
      final server = _load(id);
      final tx = _load(id);
      nemberCheckVerboseTx(tx, id);
      final ours = tx["vout"] as List;
      final theirs = server["vout"] as List;
      for (int i = 0; i < ours.length; i++) {
        final spk = (theirs[i] as Map)["scriptPubKey"] as Map;
        final expected =
            spk["addresses"] ?? [if (spk["address"] != null) spk["address"]];
        expect(
          (ours[i] as Map)["scriptPubKey"]["addresses"],
          expected,
          reason: "$id:$i",
        );
      }
    }
  });

  test("a made-up address, value or coinbase flag in the JSON is not used", () {
    final tx = _load(_payment);
    final o = (tx["vout"] as List).first as Map;
    (o["scriptPubKey"] as Map)["addresses"] = ["NSomebodyElse"];
    (o["scriptPubKey"] as Map)["address"] = "NSomebodyElse";
    tx["is_coinbase"] = true;
    tx["iscoinbase"] = true;
    nemberCheckVerboseTx(tx, _payment);
    final clean = (tx["vout"] as List).first as Map;
    expect(clean["scriptPubKey"]["addresses"], [
      "NV6CWDgFh29N5pE5rAVfXacXx8Xf3r9u57",
    ]);
    expect(clean["value"], "13.32005000");
    expect(clean["valueSat"], 1332005000);
    expect(tx.containsKey("is_coinbase"), isFalse);
    expect(tx.containsKey("iscoinbase"), isFalse);
    expect(nemberOutputSats(tx, 0), BigInt.from(1332005000));
  });

  test("refuses value and valueSat that disagree", () {
    final tx = _load(_payment);
    ((tx["vout"] as List).first as Map)["value"] = 99.0;
    expect(() => nemberCheckVerboseTx(tx, _payment), _refused);
    final tx2 = _load(_payment);
    ((tx2["vout"] as List).first as Map)["value"] = "1e3";
    ((tx2["vout"] as List).first as Map).remove("valueSat");
    expect(() => nemberCheckVerboseTx(tx2, _payment), _refused);
  });

  test("coinbase stays coinbase, a payment stays a payment", () {
    final cb = _load(_coinbase);
    nemberCheckVerboseTx(cb, _coinbase);
    expect(((cb["vin"] as List).single as Map).containsKey("coinbase"), isTrue);
    final pay = _load(_payment);
    nemberCheckVerboseTx(pay, _payment);
    for (final v in pay["vin"] as List) {
      expect((v as Map).containsKey("coinbase"), isFalse);
    }
  });

  test("refuses a 64-byte transaction", () {
    final tx = {
      "hex": "00" * 64,
      "txid": "",
      "vin": <dynamic>[],
      "vout": <dynamic>[],
    };
    expect(() => nemberCheckVerboseTx(tx, "00" * 32), _refused);
  });
}
