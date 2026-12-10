// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.
//
// Follows the server's chain from the built-in checkpoint to its tip and
// proves the wallet's transactions against it. Kept in memory: on each app
// start the headers above the checkpoint are fetched again (about 1440 a day
// since the checkpoint, 120 bytes each), which is why the checkpoint moves
// forward with every release.

import 'emberpow.dart';
import 'header_proofs.dart';
import 'server_guard.dart' show ElectrumRequest;

class NemberChainVerifier {
  NemberChainVerifier({
    required this.genesisHash,
    required this.genesisHeaderHex,
    ({int height, String blockHash, String headersRoot})? checkpoint,
  }) : checkpoint = checkpoint ?? kNemberCheckpoint;

  final String genesisHash;
  final String genesisHeaderHex;
  final ({int height, String blockHash, String headersRoot}) checkpoint;

  /// Block hashes and merkle roots of verified headers above the
  /// checkpoint; index 0 is checkpoint.height + 1.
  final List<String> _hashes = [];
  final List<String> _merkleRoots = [];

  /// Merkle roots of proved headers at or below the checkpoint.
  final Map<int, String> _oldRoots = {};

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
  Future<void> syncTo(ElectrumRequest request, int tipHeight) async {
    if (tipHeight < checkpoint.height) {
      throw NemberProofException("server is behind the checkpoint");
    }
    if (_hashes.isEmpty) {
      await _checkCheckpointBlock(request);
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
    }
    while (verifiedHeight < tipHeight) {
      final start = verifiedHeight + 1;
      final count = (tipHeight - verifiedHeight).clamp(1, chunk);
      final hex = await _serverHeaders(request, start, count);
      if (hex.isEmpty) break;
      final headers = verifyHeaderRun(
        startHeight: start,
        prevHash: verifiedTipHash,
        hex: hex,
        count: hex.length ~/ (kNemberHeaderSize * 2),
      );
      for (final h in headers) {
        _hashes.add(h.hash);
        _merkleRoots.add(h.merkleRoot);
      }
    }
  }

  void _dropLast() {
    _hashes.removeLast();
    _merkleRoots.removeLast();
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
  Future<String> merkleRootAt(ElectrumRequest request, int height) async {
    if (height <= checkpoint.height) {
      final cached = _oldRoots[height];
      if (cached != null) return cached;
      final proof = await _headerUnderCheckpoint(request, height);
      _oldRoots[height] = proof.merkleRoot;
      return proof.merkleRoot;
    }
    if (height > verifiedHeight) {
      throw NemberProofException("block is above the verified chain");
    }
    return _merkleRoots[height - checkpoint.height - 1];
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
  NemberHeaderProof({required this.hash, required this.merkleRoot});

  final String hash;
  final String merkleRoot;
}
