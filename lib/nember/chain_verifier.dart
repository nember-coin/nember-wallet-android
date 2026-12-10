// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.
//
// Follows the server's chain from the built-in checkpoint to its tip and
// proves the wallet's transactions against it. Kept in memory: on each app
// start the headers above the checkpoint are fetched again (about 1440 a day
// since the checkpoint, 120 bytes each), which is why the checkpoint moves
// forward with every release.

import 'package:mutex/mutex.dart';

import 'difficulty.dart';
import 'emberpow.dart';
import 'header_proofs.dart';
import 'server_guard.dart' show ElectrumRequest;

class NemberChainVerifier {
  NemberChainVerifier({
    required this.genesisHash,
    required this.genesisHeaderHex,
    ({int height, String blockHash, String headersRoot})? checkpoint,
    int Function()? nowSeconds,
  }) : checkpoint = checkpoint ?? kNemberCheckpoint,
       _now =
           nowSeconds ?? (() => DateTime.now().millisecondsSinceEpoch ~/ 1000);

  final String genesisHash;
  final String genesisHeaderHex;
  final ({int height, String blockHash, String headersRoot}) checkpoint;

  /// Block hashes and merkle roots of verified headers above the
  /// checkpoint; index 0 is checkpoint.height + 1.
  final List<String> _hashes = [];
  final List<String> _merkleRoots = [];

  /// Time and difficulty of the blocks: first the [kNemberDgwPastBlocks]
  /// blocks up to and including the checkpoint, then one per verified header
  /// above it. Needed for the difficulty and time rules.
  final List<NemberWork> _work = [];

  final int Function() _now;
  final Mutex _lock = Mutex();

  /// Lowest height whose block was dropped by a reorganisation since the
  /// last [takeReorgHeight], or null.
  int? _reorgFrom;

  /// Proved headers at or below the checkpoint.
  final Map<int, NemberHeaderProof> _old = {};

  /// Transactions already proved: txid -> height.
  final Map<String, int> _provedTxs = {};

  /// Most headers asked for at once; ElectrumX allows up to 2016.
  static const int chunk = 2016;

  /// How far back a reorganisation is followed before giving up. The node
  /// itself refuses reorganisations deeper than 60 blocks once it is in sync.
  static const int maxReorgDepth = 100;

  int get verifiedHeight => checkpoint.height + _hashes.length;

  /// Hash of the verified block at [height], or null if not verified.
  String? hashAt(int height) {
    if (height == checkpoint.height) return checkpoint.blockHash;
    if (height <= checkpoint.height || height > verifiedHeight) return null;
    return _hashes[height - checkpoint.height - 1];
  }

  String get verifiedTipHash =>
      _hashes.isEmpty ? checkpoint.blockHash : _hashes.last;

  /// Brings the verified chain up to [tipHeight] with the server's headers.
  /// Follows a reorganisation of up to [maxReorgDepth] blocks.
  /// Only one sync runs at a time.
  Future<void> syncTo(ElectrumRequest request, int tipHeight) =>
      _lock.protect(() => _syncTo(request, tipHeight));

  /// Lowest height a reorganisation removed since the last call, or null.
  int? takeReorgHeight() {
    final h = _reorgFrom;
    _reorgFrom = null;
    return h;
  }

  Future<void> _syncTo(ElectrumRequest request, int tipHeight) async {
    if (tipHeight < checkpoint.height) {
      throw NemberProofException("server is behind the checkpoint");
    }
    if (_work.isEmpty) {
      await _checkCheckpointBlock(request);
      await _loadWorkBeforeCheckpoint(request);
    }
    // Drop blocks the server no longer has (reorganisation).
    int dropped = 0;
    final heightBefore = verifiedHeight;
    while (_hashes.isNotEmpty) {
      if (verifiedHeight > tipHeight) {
        _dropLast();
        dropped++;
      } else {
        final h = await _serverHeaders(request, verifiedHeight, 1);
        if (h.length == kNemberHeaderSize * 2 &&
            _hashFromHex(h) == verifiedTipHash) {
          break;
        }
        _dropLast();
        dropped++;
      }
      if (dropped > maxReorgDepth) {
        throw NemberProofException("reorganisation deeper than allowed");
      }
    }
    if (dropped > 0) {
      // Forget proofs of transactions in blocks that were dropped.
      final keep = heightBefore - dropped;
      _provedTxs.removeWhere((_, height) => height > keep);
      final from = keep + 1;
      _reorgFrom = _reorgFrom == null || from < _reorgFrom! ? from : _reorgFrom;
    }
    while (verifiedHeight < tipHeight) {
      final start = verifiedHeight + 1;
      final count = (tipHeight - verifiedHeight).clamp(1, chunk);
      final hex = await _serverHeaders(request, start, count);
      final got = hex.length ~/ (kNemberHeaderSize * 2);
      if (got < 1 || got > count) {
        throw NemberProofException("server did not send its headers");
      }
      final headers = verifyHeaderRun(
        startHeight: start,
        prevHash: verifiedTipHash,
        hex: hex,
        count: got,
      );
      for (final h in headers) {
        _checkWork(h);
        _hashes.add(h.hash);
        _merkleRoots.add(h.merkleRoot);
        _work.add((time: h.time, bits: h.bits));
      }
    }
  }

  /// The header's difficulty must be exactly what the node's rule gives,
  /// and its time must follow the node's time rules.
  void _checkWork(NemberHeader h) {
    final history = _work.length > kNemberDgwPastBlocks
        ? _work.sublist(_work.length - kNemberDgwPastBlocks)
        : _work;
    final expected = nemberNextBits(
      history: history,
      prevHeight: h.height! - 1,
      newTime: h.time,
      emberpowActivationTime: kNemberMainnetEmberpowActivationTime,
    );
    if (h.bits != expected) {
      throw NemberProofException("header difficulty breaks the rule");
    }
    if (h.time <= nemberMedianTimePast(history)) {
      throw NemberProofException("header time is too early");
    }
    if (h.time > _now() + kNemberMaxFutureSeconds) {
      throw NemberProofException("header time is in the future");
    }
  }

  /// Times and difficulties of the blocks just below and at the checkpoint.
  /// They must link up to the checkpoint block, which fixes them all.
  Future<void> _loadWorkBeforeCheckpoint(ElectrumRequest request) async {
    const n = kNemberDgwPastBlocks;
    final start = checkpoint.height - n + 1;
    final hex = await _serverHeaders(request, start, n);
    if (hex.length != n * kNemberHeaderSize * 2) {
      throw NemberProofException("server did not send its headers");
    }
    final first = NemberHeader.parse(
      hexToBytes(hex.substring(0, kNemberHeaderSize * 2)),
      kNemberMainnetEmberpowActivationTime,
    );
    final headers = verifyHeaderRun(
      startHeight: start,
      prevHash: first.prevHash,
      hex: hex,
      count: n,
    );
    if (headers.last.hash != checkpoint.blockHash) {
      throw NemberProofException("checkpoint block differs");
    }
    _work
      ..clear()
      ..addAll(headers.map((h) => (time: h.time, bits: h.bits)));
  }

  void _dropLast() {
    _hashes.removeLast();
    _merkleRoots.removeLast();
    _work.removeLast();
  }

  /// The checkpoint block itself must be under the checkpoint root.
  Future<void> _checkCheckpointBlock(ElectrumRequest request) async {
    final header = await _headerUnderCheckpoint(request, checkpoint.height);
    if (header.hash != checkpoint.blockHash) {
      throw NemberProofException("checkpoint block differs");
    }
  }

  Future<NemberHeaderProof> _headerUnderCheckpoint(
    ElectrumRequest request,
    int height,
  ) async {
    final r = await request("blockchain.block.header", [
      height,
      checkpoint.height,
    ]);
    if (r is! Map ||
        r["header"] is! String ||
        r["root"] is! String ||
        r["branch"] is! List) {
      throw NemberProofException("unexpected header proof reply");
    }
    final header = verifyHeaderAgainstCheckpoint(
      height: height,
      headerHex: r["header"] as String,
      branch: (r["branch"] as List).map((e) => e.toString()).toList(),
      root: r["root"] as String,
      expectedRoot: checkpoint.headersRoot,
      checkpointHeight: checkpoint.height,
      genesisHeaderHex: genesisHeaderHex,
      genesisHash: genesisHash,
    );
    return NemberHeaderProof(
      hash: height == 0 ? genesisHash : header.hash,
      merkleRoot: header.merkleRoot,
      time: header.time,
    );
  }

  Future<String> _serverHeaders(
    ElectrumRequest request,
    int start,
    int count,
  ) async {
    final r = await request("blockchain.block.headers", [start, count]);
    if (r is! Map || r["hex"] is! String) {
      throw NemberProofException("unexpected headers reply");
    }
    return r["hex"] as String;
  }

  String _hashFromHex(String hex) => NemberHeader.parse(
    hexToBytes(hex),
    kNemberMainnetEmberpowActivationTime,
  ).hash;

  /// Merkle root of the proved header at [height].
  Future<String> merkleRootAt(ElectrumRequest request, int height) async =>
      (await blockAt(request, height)).merkleRoot;

  /// Hash, merkle root and time of the proved block at [height].
  Future<NemberHeaderProof> blockAt(ElectrumRequest request, int height) async {
    if (height <= checkpoint.height) {
      return _old[height] ??= await _headerUnderCheckpoint(request, height);
    }
    if (height > verifiedHeight) {
      throw NemberProofException("block is above the verified chain");
    }
    final i = height - checkpoint.height - 1;
    return NemberHeaderProof(
      hash: _hashes[i],
      merkleRoot: _merkleRoots[i],
      time: _work[kNemberDgwPastBlocks + i].time,
    );
  }

  /// Proves that [txid] is in the block at [height] of the verified chain.
  Future<void> proveTransaction(
    ElectrumRequest request,
    String txid,
    int height,
  ) async {
    if (_provedTxs[txid] == height) return;
    final r = await request("blockchain.transaction.get_merkle", [
      txid,
      height,
    ]);
    if (r is! Map ||
        r["merkle"] is! List ||
        r["pos"] is! int ||
        r["block_height"] != height) {
      throw NemberProofException("unexpected merkle proof reply");
    }
    verifyTransactionInBlock(
      txid: txid,
      branch: (r["merkle"] as List).map((e) => e.toString()).toList(),
      pos: r["pos"] as int,
      merkleRoot: await merkleRootAt(request, height),
    );
    _provedTxs[txid] = height;
  }
}

class NemberHeaderProof {
  NemberHeaderProof({
    required this.hash,
    required this.merkleRoot,
    required this.time,
  });

  final String hash;
  final String merkleRoot;
  final int time;
}
