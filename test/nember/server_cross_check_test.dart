// Copyright (c) 2026 Nember developers
//
// Second-server comparison with real main-network headers 11950..12000.

import "dart:io";

import "package:flutter_test/flutter_test.dart";
import "package:stackwallet/nember/server_cross_check.dart";
import "package:stackwallet/nember/server_guard.dart";
import "package:stackwallet/wallets/crypto_currency/crypto_currency.dart";

final _coin = Nember(CryptoCurrencyNetwork.main);

final _rows = {
  for (final l in File(
    "test/nember/fixtures/headers_11750_12000.txt",
  ).readAsLinesSync().where((l) => l.trim().isNotEmpty))
    int.parse(l.split(" ")[0]): (hash: l.split(" ")[1], hex: l.split(" ")[2]),
};

ElectrumRequest _other({
  required int tip,
  String? genesis,
  Map<int, String> fake = const {},
}) {
  String hex(int h) => fake[h] ?? _rows[h]!.hex;
  return (String method, [dynamic params]) async {
    switch (method) {
      case "server.version":
        return ["ElectrumX 1.18", "1.4"];
      case "server.features":
        return {"genesis_hash": genesis ?? _coin.genesisHash};
      case "blockchain.headers.subscribe":
        return {"height": tip, "hex": hex(tip)};
      case "blockchain.block.header":
        return hex((params as List)[0] as int);
    }
    throw StateError(method);
  };
}

String? _ours(int h) => _rows[h]?.hash;

Future<NemberCrossCheck> _check(ElectrumRequest other, int ourHeight) =>
    nemberCrossCheck(
      other: other,
      coin: _coin,
      ourHeight: ourHeight,
      ourHashAt: _ours,
    );

void main() {
  test("same tip: agree", () async {
    final r = await _check(_other(tip: 11990), 11990);
    expect(r.state, NemberServerAgreement.agree);
    expect(r.height, 11990);
  });

  test("agree gives the highest block both servers have", () async {
    expect((await _check(_other(tip: 11992), 11990)).height, 11990);
    expect((await _check(_other(tip: 11988), 11990)).height, 11988);
    // Far apart but on the same chain: a warning, yet the common block counts.
    expect((await _check(_other(tip: 12000), 11990)).height, 11990);
    expect((await _check(_other(tip: 11980), 11990)).height, 11980);
  });

  test("other one or two blocks ahead or behind: agree", () async {
    expect(
      (await _check(_other(tip: 11992), 11990)).state,
      NemberServerAgreement.agree,
    );
    expect(
      (await _check(_other(tip: 11988), 11990)).state,
      NemberServerAgreement.agree,
    );
  });

  test("other far ahead (our server hides blocks): disagree", () async {
    final r = await _check(_other(tip: 12000), 11990);
    expect(r.state, NemberServerAgreement.disagree);
    expect(r.reason, "the servers are 10 blocks apart");
  });

  test("far apart on another branch: disagree, nothing counts", () async {
    final r = await _check(
      _other(tip: 11980, fake: {11980: _rows[11979]!.hex}),
      11990,
    );
    expect(r.state, NemberServerAgreement.disagree);
    expect(r.height, isNull);
  });

  test("same height, other block: disagree", () async {
    final r = await _check(
      _other(tip: 11990, fake: {11990: _rows[11991]!.hex}),
      11990,
    );
    expect(r.state, NemberServerAgreement.disagree);
  });

  test("other ahead on a different branch: disagree", () async {
    final r = await _check(
      _other(tip: 11991, fake: {11990: _rows[11989]!.hex}),
      11990,
    );
    expect(r.state, NemberServerAgreement.disagree);
  });

  test("other server of another chain is refused", () async {
    await expectLater(
      _check(_other(tip: 11990, genesis: "00" * 32), 11990),
      throwsA(isA<NemberServerRejectedException>()),
    );
  });

  test("other server is chosen from the public list", () {
    expect(nemberOtherServer("electrum.nember.org"), "electrum2.nember.org");
    expect(nemberOtherServer("electrum2.nember.org"), "electrum.nember.org");
    expect(nemberOtherServer("192.168.1.10"), "electrum.nember.org");
  });
}
