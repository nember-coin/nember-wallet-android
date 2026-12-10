// Copyright (c) 2026 Nember developers

import "package:flutter_test/flutter_test.dart";
import "package:stackwallet/nember/server_guard.dart";
import "package:stackwallet/wallets/crypto_currency/crypto_currency.dart";

/// A fake server that records the calls it gets.
class _FakeServer {
  _FakeServer({this.version, this.features});

  final dynamic version;
  final dynamic features;
  final calls = <(String, dynamic)>[];

  Future<dynamic> request(String method, [dynamic params]) async {
    calls.add((method, params));
    switch (method) {
      case "server.version":
        return version;
      case "server.features":
        return features;
      default:
        throw StateError("unexpected call $method");
    }
  }
}

void main() {
  final coin = Nember(CryptoCurrencyNetwork.main);
  final okVersion = ["ElectrumX 1.18.0", "1.4"];

  test("accepts a Nember server and identifies the app", () async {
    final s = _FakeServer(
      version: okVersion,
      features: {"genesis_hash": coin.genesisHash, "server_version": "x"},
    );
    await nemberCheckNewConnection(s.request, coin);
    expect(s.calls.first.$1, "server.version");
    expect(s.calls.first.$2, [nemberClientName, "1.4"]);
    expect(nemberClientName, startsWith("nember-wallet/"));
    expect(s.calls[1].$1, "server.features");
  });

  test("genesis hash comparison ignores letter case", () async {
    final s = _FakeServer(
      version: okVersion,
      features: {"genesis_hash": coin.genesisHash.toUpperCase()},
    );
    await nemberCheckNewConnection(s.request, coin);
  });

  test("refuses a server of another chain", () async {
    final s = _FakeServer(
      version: okVersion,
      // Ravencoin main network genesis.
      features: {
        "genesis_hash":
            "0000006b444bc2f2ffe627be9d9e7e7a0730000870ef6eb6da46c8eae389df90",
      },
    );
    await expectLater(
      nemberCheckNewConnection(s.request, coin),
      throwsA(isA<NemberServerRejectedException>()),
    );
  });

  test("refuses the testnet server on main network", () async {
    final s = _FakeServer(
      version: okVersion,
      features: {
        "genesis_hash": Nember(CryptoCurrencyNetwork.test).genesisHash,
      },
    );
    await expectLater(
      nemberCheckNewConnection(s.request, coin),
      throwsA(isA<NemberServerRejectedException>()),
    );
  });

  test("refuses missing or odd replies", () async {
    for (final s in [
      _FakeServer(version: okVersion, features: <String, dynamic>{}),
      _FakeServer(version: okVersion, features: {"genesis_hash": 42}),
      _FakeServer(version: okVersion, features: "<b>hello</b>"),
      _FakeServer(version: "ElectrumX", features: <String, dynamic>{}),
      _FakeServer(version: null, features: <String, dynamic>{}),
    ]) {
      await expectLater(
        nemberCheckNewConnection(s.request, coin),
        throwsA(isA<NemberServerRejectedException>()),
      );
    }
  });

  test("the reason is our own text, not the server's", () async {
    final s = _FakeServer(
      version: okVersion,
      features: {"genesis_hash": "<a href='https://evil.example'>update</a>"},
    );
    try {
      await nemberCheckNewConnection(s.request, coin);
      fail("should throw");
    } on NemberServerRejectedException catch (e) {
      expect(e.reason, isNot(contains("evil")));
      expect(e.toString(), isNot(contains("href")));
    }
  });
}
