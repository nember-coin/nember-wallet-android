// Copyright (c) 2026 Nember developers
// The transaction cache must keep the raw bytes ("hex") of Nember
// transactions: the wallet checks every transaction against them.

import 'package:flutter_test/flutter_test.dart';
import 'package:mockito/mockito.dart';
import 'package:stackwallet/electrumx_rpc/cached_electrumx_client.dart';
import 'package:stackwallet/wallets/crypto_currency/crypto_currency.dart';

import '../cached_electrumx_test.mocks.dart';
import '../hive/hive_ce_test_utils.dart';

void main() {
  setUp(() async => await setUpHiveCeTest());
  tearDown(() async => await tearDownHiveCeTest());

  Map<String, dynamic> tx() => {"txid": "aa", "hex": "0100", "vout": []};

  test("Nember transactions keep their raw bytes", () async {
    final client = MockElectrumXClient();
    when(client.getTransaction(txHash: "aa", verbose: true))
        .thenAnswer((_) async => tx());
    final cached = CachedElectrumXClient(electrumXClient: client);

    final got = await cached.getTransaction(
      txHash: "aa",
      cryptoCurrency: Nember(CryptoCurrencyNetwork.test),
    );
    expect(got["hex"], "0100");
  });

  test("Nember batch fetch keeps raw bytes", () async {
    final client = MockElectrumXClient();
    when(client.getBatchTransactions(txHashes: ["aa"]))
        .thenAnswer((_) async => [tx()]);
    final cached = CachedElectrumXClient(electrumXClient: client);

    final got = await cached.getBatchTransactions(
      txHashes: ["aa"],
      cryptoCurrency: Nember(CryptoCurrencyNetwork.main),
    );
    expect(got.single["hex"], "0100");
  });

  test("other coins still drop raw bytes", () async {
    final client = MockElectrumXClient();
    when(client.getTransaction(txHash: "aa", verbose: true))
        .thenAnswer((_) async => tx());
    final cached = CachedElectrumXClient(electrumXClient: client);

    final got = await cached.getTransaction(
      txHash: "aa",
      cryptoCurrency: Bitcoin(CryptoCurrencyNetwork.main),
    );
    expect(got.containsKey("hex"), false);
  });
}
