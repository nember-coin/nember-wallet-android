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
        expect(p[1], anyOf(_cpHeight, 11970));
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

/// The server switches to another branch from [fork] + 1: its block there
/// is not ours (and not valid), so the wallet drops back to [fork].
Future<void> _reorgTo(NemberChainVerifier v, _FakeServer s, int fork) async {
  s.tip = fork + 1;
  s.overrideHeaders = {fork + 1: _at(11800).header};
  try {
    await v.syncTo(s.request, fork + 1);
  } on NemberProofException {
    // The block of the other branch is refused; the drop has happened.
  }
  s.overrideHeaders = const {};
}

// Phone clock a little after block 12000.
int _clock = 1796911773 + 600;

NemberChainVerifier _verifier({
  NemberProofCache? cache,
  int cpHeight = _cpHeight,
  int maxReorgDepth = 100,
}) {
  final coin = Nember(CryptoCurrencyNetwork.main);
  return NemberChainVerifier(
    cache: cache,
    cacheRun: 16,
    maxReorgDepth: maxReorgDepth,
    genesisHash: coin.genesisHash,
    genesisHeaderHex: "",
    nowSeconds: () => _clock,
    checkpoint: (
      height: cpHeight,
      blockHash: _at(cpHeight).hash,
      headersRoot: merkleRootFromBranch(_at(cpHeight).hash, _branch, cpHeight),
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
    // The server now has another block at 11996 (blocks dropped).
    await _reorgTo(v, s, 11995);
    expect(v.verifiedHeight, 11995);
    expect(v.verifiedTipHash, _at(11995).hash);
  });

  test("a reorganisation deeper than allowed changes nothing", () async {
    final s = _FakeServer(tip: 12000);
    final v = _verifier(maxReorgDepth: 5);
    await v.syncTo(s.request, 12000);
    // A server that says the chain is 10 blocks shorter, refresh after
    // refresh, must not roll the chain back a little each time.
    s.tip = 11990;
    for (int i = 0; i < 3; i++) {
      await expectLater(
        v.syncTo(s.request, 11990),
        throwsA(isA<NemberProofException>()),
      );
      expect(v.verifiedHeight, 12000);
      expect(v.verifiedTipHash, _at(12000).hash);
    }
    expect(v.takeReorgHeight(), isNull);
    // Same with headers of another chain from 11990 up.
    s.tip = 12000;
    s.overrideHeaders = {
      for (int h = 11990; h <= 12000; h++) h: _at(11800).header,
    };
    await expectLater(
      v.syncTo(s.request, 12000),
      throwsA(isA<NemberProofException>()),
    );
    expect(v.verifiedHeight, 12000);
    expect(v.verifiedTipHash, _at(12000).hash);
  });

  test("a server behind on the same chain drops nothing", () async {
    final s = _FakeServer(tip: 12000);
    final v = _verifier();
    await v.syncTo(s.request, 12000);
    s.tip = 11998;
    await v.syncTo(s.request, 11998);
    expect(v.verifiedHeight, 12000);
    expect(v.verifiedTipHash, _at(12000).hash);
    expect(v.takeReorgHeight(), isNull);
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
    await _reorgTo(v, s, 11995);
    expect(v.takeReorgHeight(), 11996);
    expect(v.takeReorgHeight(), isNull);
  });

  test("two syncs at once do not trip over each other", () async {
    final s = _FakeServer(tip: 12000);
    final v = _verifier();
    await Future.wait([v.syncTo(s.request, 12000), v.syncTo(s.request, 12000)]);
    expect(v.verifiedTipHash, _at(12000).hash);
  });

  group("cache between app starts", () {
    int headersAsked(_FakeServer s) =>
        s.calls.where((c) => c == "blockchain.block.headers").length;

    test("a second start reads headers and proofs from the cache", () async {
      final cache = NemberMemoryProofCache();
      final s1 = _FakeServer(tip: 12000);
      final v1 = _verifier(cache: cache);
      await v1.syncTo(s1.request, 12000);
      final root = await v1.merkleRootAt(s1.request, 11995);
      await v1.proveTransaction(s1.request, root, 11995);
      // 40 headers above the checkpoint: two full runs of 16 are kept.
      expect(cache.values.containsKey("h:0"), isTrue);
      expect(cache.values.containsKey("h:1"), isTrue);
      expect(cache.values.containsKey("h:2"), isFalse);

      final s2 = _FakeServer(tip: 12000);
      final v2 = _verifier(cache: cache);
      await v2.syncTo(s2.request, 12000);
      expect(v2.verifiedTipHash, _at(12000).hash);
      // No checkpoint proof and no 180 old headers: one header to match
      // the cached tip with the server and one run for the last 8.
      expect(s2.calls, isNot(contains("blockchain.block.header")));
      expect(headersAsked(s2), 2);
      await v2.proveTransaction(s2.request, root, 11995);
      expect(s2.calls, isNot(contains("blockchain.transaction.get_merkle")));
    });

    test("broken cached headers are not used", () async {
      final cache = NemberMemoryProofCache();
      await _verifier(cache: cache)
          .syncTo(_FakeServer(tip: 12000).request, 12000);
      // Break the proof of work of a header in the second run.
      final run = cache.values["h:1"]!;
      cache.values["h:1"] = run.replaceRange(160, 162, "ff");

      final s = _FakeServer(tip: 12000);
      final v = _verifier(cache: cache);
      await v.syncTo(s.request, 12000);
      expect(v.verifiedTipHash, _at(12000).hash);
      // It started again from the checkpoint and saved good runs again.
      expect(cache.values["h:1"], run);
    });

    test("headers cached for another checkpoint are dropped", () async {
      final cache = NemberMemoryProofCache();
      await _verifier(cache: cache)
          .syncTo(_FakeServer(tip: 12000).request, 12000);
      final s = _FakeServer(tip: 12000);
      final v = _verifier(cache: cache, cpHeight: 11970);
      await v.syncTo(s.request, 12000);
      expect(v.verifiedTipHash, _at(12000).hash);
      expect(s.calls, contains("blockchain.block.header"));
      expect(cache.values["cp"], "11970:${_at(11970).hash}");
    });

    test("a wrong cached merkle proof is asked again", () async {
      final cache = NemberMemoryProofCache();
      final s1 = _FakeServer(tip: 12000);
      final v1 = _verifier(cache: cache);
      await v1.syncTo(s1.request, 12000);
      final root = await v1.merkleRootAt(s1.request, 11995);
      await v1.proveTransaction(s1.request, root, 11995);
      cache.values["t:$root"] =
          '{"block_height":11995,"merkle":["${"22" * 32}"],"pos":1}';

      final s2 = _FakeServer(tip: 12000);
      final v2 = _verifier(cache: cache);
      await v2.syncTo(s2.request, 12000);
      await v2.proveTransaction(s2.request, root, 11995);
      expect(s2.calls, contains("blockchain.transaction.get_merkle"));
      // And the cache cannot make a made-up transaction pass.
      cache.values["t:${"11" * 32}"] =
          '{"block_height":11995,"merkle":[],"pos":0}';
      await expectLater(
        v2.proveTransaction(s2.request, "11" * 32, 11995),
        throwsA(isA<NemberProofException>()),
      );
    });

    test("a reorganisation into a cached run takes it back", () async {
      final cache = NemberMemoryProofCache();
      final s = _FakeServer(tip: 12000);
      final v = _verifier(cache: cache);
      await v.syncTo(s.request, 12000);
      // Runs cover 11961..11976 and 11977..11992; drop down to 11990.
      await _reorgTo(v, s, 11990);
      expect(v.verifiedTipHash, _at(11990).hash);
      expect(cache.values.containsKey("h:1"), isFalse);
      s.tip = 12000;
      await v.syncTo(s.request, 12000);
      expect(cache.values.containsKey("h:1"), isTrue);

      final v2 = _verifier(cache: cache);
      await v2.syncTo(_FakeServer(tip: 12000).request, 12000);
      expect(v2.verifiedTipHash, _at(12000).hash);
    });

    test("old block proofs below the checkpoint are cached", () async {
      final cache = NemberMemoryProofCache();
      final s1 = _FakeServer(tip: 12000);
      await _verifier(cache: cache).merkleRootAt(s1.request, _cpHeight);
      final s2 = _FakeServer(tip: 12000);
      final r = await _verifier(cache: cache)
          .merkleRootAt(s2.request, _cpHeight);
      expect(r.length, 64);
      expect(s2.calls, isEmpty);
    });
  });

  test("a check that waits for the lock never moves the tip down", () async {
    final s = _FakeServer(tip: 12000);
    final v = _verifier();
    await v.syncTo(s.request, 12000);
    await v.syncAtLeast(s.request, 11990);
    expect(v.verifiedHeight, 12000);
    expect(v.takeReorgHeight(), isNull);
  });

  test("a proof checked across a reorganisation is checked again", () async {
    final s = _FakeServer(tip: 12000);
    final v = _verifier();
    await v.syncTo(s.request, 12000);
    final root = await v.merkleRootAt(s.request, 11999);
    // The server drops block 11999 while the proof is on its way.
    Future<dynamic> slow(String method, [dynamic params]) async {
      if (method == "blockchain.transaction.get_merkle") {
        await _reorgTo(v, s, 11995);
      }
      return s.request(method, params);
    }

    await expectLater(
      v.proveTransaction(slow, root, 11999),
      throwsA(isA<NemberProofException>()),
    );
  });
}
