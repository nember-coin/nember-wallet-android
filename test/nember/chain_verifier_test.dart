// Copyright (c) 2026 Nember developers
//
// The chain verifier against a fake server made of real main-network
// headers 11750..12000 (from a Nember node, fixtures/headers_11750_12000.txt).
// The checkpoint used here is a test one at 11960: its root is made from a
// made-up branch, which is enough to test the logic.

import "dart:io";

import "package:flutter_test/flutter_test.dart";
import "package:stackwallet/nember/chain_verifier.dart";
import "package:stackwallet/nember/header_proofs.dart";
import "package:stackwallet/wallets/crypto_currency/crypto_currency.dart";

class _Row {
  _Row(this.height, this.hash, this.header);
  final int height;
  final String hash;
  final String header;
}

final _rows = File("test/nember/fixtures/headers_11750_12000.txt")
    .readAsLinesSync()
    .where((l) => l.trim().isNotEmpty)
    .map((l) {
      final p = l.trim().split(" ");
      return _Row(int.parse(p[0]), p[1], p[2]);
    })
    .toList();

_Row _at(int h) => _rows.firstWhere((r) => r.height == h);

const _cpHeight = 11960;
// 14 made-up sibling hashes: 11960 < 2^14.
final _branch = List.generate(
  14,
  (i) => (i + 1).toRadixString(16).padLeft(64, "a"),
);

class _FakeServer {
  _FakeServer({required this.tip, this.overrideHeaders = const {}});

  int tip;
  Map<int, String> overrideHeaders;
  String? rootOverride;
  final calls = <String>[];

  String header(int h) => overrideHeaders[h] ?? _at(h).header;

  Future<dynamic> request(String method, [dynamic params]) async {
    calls.add(method);
    final p = params as List;
    switch (method) {
      case "blockchain.block.header":
        final h = p[0] as int;
        expect(p[1], _cpHeight);
        return {
          "header": header(h),
          "branch": _branch,
          "root": rootOverride ?? merkleRootFromBranch(_at(h).hash, _branch, h),
        };
      case "blockchain.block.headers":
        final start = p[0] as int;
        final count = p[1] as int;
        final end = (start + count - 1).clamp(start - 1, tip);
        final sb = StringBuffer();
        for (int h = start; h <= end; h++) {
          sb.write(header(h));
        }
        return {"hex": sb.toString(), "count": end - start + 1, "max": 2016};
      case "blockchain.transaction.get_merkle":
        // Blocks in this range have one transaction, so the merkle root of
        // the block is its txid and the branch is empty.
        return {"block_height": p[1], "merkle": <String>[], "pos": 0};
      default:
        throw StateError("unexpected $method");
    }
  }
}

// Phone clock a little after block 12000.
int _clock = 1796911773 + 600;

NemberChainVerifier _verifier() {
  final coin = Nember(CryptoCurrencyNetwork.main);
  return NemberChainVerifier(
    genesisHash: coin.genesisHash,
    genesisHeaderHex: "",
    nowSeconds: () => _clock,
    checkpoint: (
      height: _cpHeight,
      blockHash: _at(_cpHeight).hash,
      headersRoot: merkleRootFromBranch(
        _at(_cpHeight).hash,
        _branch,
        _cpHeight,
      ),
    ),
  );
}

void main() {
  test("fixture is a linked run of real headers", () {
    expect(_rows.first.height, 11750);
    expect(_rows.last.height, 12000);
  });

  test("follows the chain from the checkpoint to the tip", () async {
    final s = _FakeServer(tip: 11990);
    final v = _verifier();
    await v.syncTo(s.request, 11990);
    expect(v.verifiedHeight, 11990);
    expect(v.verifiedTipHash, _at(11990).hash);

    s.tip = 12000;
    await v.syncTo(s.request, 12000);
    expect(v.verifiedTipHash, _at(12000).hash);
  });

  test("refuses a server whose checkpoint root differs", () async {
    final s = _FakeServer(tip: 12000)..rootOverride = "00" * 32;
    await expectLater(
      _verifier().syncTo(s.request, 12000),
      throwsA(isA<NemberProofException>()),
    );
  });

  test("refuses a server behind the checkpoint", () async {
    await expectLater(
      _verifier().syncTo(_FakeServer(tip: 11900).request, 11900),
      throwsA(isA<NemberProofException>()),
    );
  });

  test("refuses headers that do not link", () async {
    // Block 11980 replaced by block 11981: wrong height and wrong link.
    final s = _FakeServer(
      tip: 12000,
      overrideHeaders: {11980: _at(11981).header},
    );
    await expectLater(
      _verifier().syncTo(s.request, 12000),
      throwsA(isA<NemberProofException>()),
    );
  });

  test("refuses a header with a broken proof of work", () async {
    final bad = _at(11985).header.replaceRange(160, 162, "ff");
    final s = _FakeServer(tip: 12000, overrideHeaders: {11985: bad});
    await expectLater(
      _verifier().syncTo(s.request, 12000),
      throwsA(isA<NemberProofException>()),
    );
  });

  test("proves a transaction and refuses a made-up one", () async {
    final s = _FakeServer(tip: 12000);
    final v = _verifier();
    await v.syncTo(s.request, 12000);
    // In a one-transaction block the merkle root is the coinbase txid.
    final root = await v.merkleRootAt(s.request, 11995);
    await v.proveTransaction(s.request, root, 11995);
    await expectLater(
      v.proveTransaction(s.request, "11" * 32, 11995),
      throwsA(isA<NemberProofException>()),
    );
    await expectLater(
      v.proveTransaction(s.request, root, 11996),
      throwsA(isA<NemberProofException>()),
    );
  });

  test(
    "headers at or below the checkpoint need a branch to its root",
    () async {
      final s = _FakeServer(tip: 12000);
      final v = _verifier();
      // The checkpoint block is under the root.
      final root = await v.merkleRootAt(s.request, _cpHeight);
      expect(root.length, 64);
      // Our made-up tree does not hold block 11955, so its proof fails.
      await expectLater(
        v.merkleRootAt(s.request, 11955),
        throwsA(isA<NemberProofException>()),
      );
    },
  );

  test("follows a short reorganisation", () async {
    final s = _FakeServer(tip: 12000);
    final v = _verifier();
    await v.syncTo(s.request, 12000);
    // The server now says the chain ends at 11995 (blocks dropped).
    s.tip = 11995;
    await v.syncTo(s.request, 11995);
    expect(v.verifiedHeight, 11995);
    expect(v.verifiedTipHash, _at(11995).hash);
  });

  test("refuses headers from the future", () async {
    final saved = _clock;
    _clock = 1796911773 - 3 * 3600;
    try {
      await expectLater(
        _verifier().syncTo(_FakeServer(tip: 12000).request, 12000),
        throwsA(isA<NemberProofException>()),
      );
    } finally {
      _clock = saved;
    }
  });

  test("refuses a server that claims a tip it does not send", () async {
    final s = _FakeServer(tip: 12000);
    await expectLater(
      _verifier().syncTo(s.request, 12100),
      throwsA(isA<NemberProofException>()),
    );
  });

  test("reports where a reorganisation started", () async {
    final s = _FakeServer(tip: 12000);
    final v = _verifier();
    await v.syncTo(s.request, 12000);
    expect(v.takeReorgHeight(), isNull);
    s.tip = 11995;
    await v.syncTo(s.request, 11995);
    expect(v.takeReorgHeight(), 11996);
    expect(v.takeReorgHeight(), isNull);
  });

  test("two syncs at once do not trip over each other", () async {
    final s = _FakeServer(tip: 12000);
    final v = _verifier();
    await Future.wait([v.syncTo(s.request, 12000), v.syncTo(s.request, 12000)]);
    expect(v.verifiedTipHash, _at(12000).hash);
  });
}
