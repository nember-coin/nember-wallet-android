// Copyright (c) 2026 Nember developers
//
// The fee shown on the send form must match the fee the wallet pays.
// Mainnet test 2026-12-12: the form showed ~0.0049 NEMB, the transaction
// paid 0.0025 NEMB (1 input, 2 outputs, ~225 bytes at ~1110 favils/byte).

import "package:flutter_test/flutter_test.dart";
import "package:stackwallet/wallets/wallet/impl/nember_wallet.dart";

void main() {
  group("transaction size", () {
    test("1 input and 2 outputs is about 226 bytes", () {
      expect(nemberTxSizeEstimate(1, 2), 226);
    });

    test("matches the mainnet test fee within 2%", () {
      const rate = 1115; // favils per byte (0.01114277 NEMB/kB from server)
      const paid = 249748; // favils, txid 3275e92d...
      final estimate = nemberTxSizeEstimate(1, 2) * rate;
      expect((estimate - paid).abs() / paid, lessThan(0.02));
    });
  });

  group("inputs picked like the real send", () {
    const height = 16700;
    // Values in favils. Newest coin first after sorting.
    final coins = <NemberCoin>[
      (value: 5000000, blockTime: 1000), // 0.05, old
      (value: 30000000, blockTime: 3000), // 0.30, newest
      (value: 10000000, blockTime: 2000), // 0.10
    ];

    test("one large new coin covers the amount", () {
      expect(nemberInputCountFor(coins, BigInt.from(20000000), height), 1);
    });

    test("more coins are added only when needed", () {
      expect(nemberInputCountFor(coins, BigInt.from(35000000), height), 2);
      expect(nemberInputCountFor(coins, BigInt.from(42000000), height), 3);
    });

    test("unconfirmed coins (no block time) count as newest", () {
      final withPending = [...coins, (value: 1000, blockTime: null)];
      expect(nemberSortLikeSend(withPending, height).first.blockTime, isNull);
    });
  });
}
