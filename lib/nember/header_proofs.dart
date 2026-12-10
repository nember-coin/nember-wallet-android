// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.
//
// Proofs that tie what a server says to the real Nember chain:
// - a header at or below the checkpoint is proved by a merkle branch to the
//   checkpoint root built into the app (the Electrum "cp_height" method);
// - headers above the checkpoint must link one by one from the checkpoint
//   block and each must meet its own difficulty target;
// - a transaction is proved by a merkle branch to the merkle root of a
//   header proved as above.

import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import 'emberpow.dart';

/// A main-network block well below the reorg limit, with the root of the
/// merkle tree of all block hashes from genesis up to and including it, as
/// ElectrumX builds it. Computed from a Nember node's headers with
/// tool/nember_checkpoint.dart, which also checks that the app's EmberPow
/// hash equals the node's for every block. Move it forward with each release.
const ({int height, String blockHash, String headersRoot}) kNemberCheckpoint = (
  height: 12000,
  blockHash: "00000000325ad96b6842213373040adca42875277decd27f9cf74c6f1dfc1e66",
  headersRoot:
      "89f4789b1a108a7f6c4f7adae83c960084001803984406e4a16a4b892d94c4e6",
);

/// Unix time from which main-network headers are EmberPow (120 bytes).
const int kNemberMainnetEmberpowActivationTime = 1796230801;

/// Size of an EmberPow header.
const int kNemberHeaderSize = 120;

/// The chain the server shows does not match what the app can prove.
class NemberProofException implements Exception {
  NemberProofException(this.reason);

  /// Our own fixed text, never text from the server.
  final String reason;

  @override
  String toString() => "NemberProofException: $reason";
}

final RegExp _hexOnly = RegExp(r'^[0-9a-fA-F]*$');

Uint8List hexToBytes(String hex) {
  if (hex.length.isOdd) throw NemberProofException("odd hex length");
  if (!_hexOnly.hasMatch(hex)) throw NemberProofException("bad hex");
  final out = Uint8List(hex.length ~/ 2);
  for (int i = 0; i < out.length; i++) {
    final v = int.tryParse(hex.substring(2 * i, 2 * i + 2), radix: 16);
    if (v == null) throw NemberProofException("bad hex");
    out[i] = v;
  }
  return out;
}

String bytesToHex(List<int> b) =>
    b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

Uint8List _sha256d(List<int> b) => Uint8List.fromList(
  crypto.sha256.convert(crypto.sha256.convert(b).bytes).bytes,
);

/// Display-order hex (as servers and explorers show hashes) to the
/// internal byte order used inside hashes.
Uint8List _internal(String displayHex) {
  if (displayHex.length != 64) throw NemberProofException("bad hash length");
  return Uint8List.fromList(hexToBytes(displayHex).reversed.toList());
}

/// Root of a Bitcoin-style merkle branch, display-order hex. Used both for
/// transaction proofs (blockchain.transaction.get_merkle) and header proofs
/// (blockchain.block.header with cp_height).
String merkleRootFromBranch(String leaf, List<String> branch, int index) {
  if (index < 0) throw NemberProofException("negative merkle index");
  if (branch.length > 40) throw NemberProofException("merkle branch too long");
  var h = _internal(leaf);
  var i = index;
  for (final item in branch) {
    final sibling = _internal(item);
    h = (i & 1) == 0
        ? _sha256d([...h, ...sibling])
        : _sha256d([...sibling, ...h]);
    i >>= 1;
  }
  if (i != 0) throw NemberProofException("merkle index too large for branch");
  return bytesToHex(h.reversed.toList());
}

/// Checks a header at or below the checkpoint with the server's branch.
/// Returns the parsed header. [height] is what we asked for.
NemberHeader verifyHeaderAgainstCheckpoint({
  required int height,
  required String headerHex,
  required List<String> branch,
  required String root,
  String? expectedRoot,
  int? checkpointHeight,
  String? genesisHeaderHex,
  String? genesisHash,
}) {
  final cpRoot = expectedRoot ?? kNemberCheckpoint.headersRoot;
  final cpHeight = checkpointHeight ?? kNemberCheckpoint.height;
  if (height < 0 || height > cpHeight) {
    throw NemberProofException("height outside the checkpoint range");
  }
  if (root.toLowerCase() != cpRoot) {
    throw NemberProofException("server checkpoint root differs");
  }
  final raw = hexToBytes(headerHex);
  final header = NemberHeader.parse(raw, kNemberMainnetEmberpowActivationTime);
  String hash;
  if (header.hash.isEmpty) {
    // Only the genesis header is older than EmberPow.
    if (height != 0 ||
        genesisHeaderHex == null ||
        genesisHash == null ||
        headerHex.toLowerCase() != genesisHeaderHex) {
      throw NemberProofException("unexpected pre-EmberPow header");
    }
    hash = genesisHash;
  } else {
    if (header.height != height) {
      throw NemberProofException("header height field differs");
    }
    hash = header.hash;
  }
  if (merkleRootFromBranch(hash, branch, height) != cpRoot) {
    throw NemberProofException("header is not under the checkpoint");
  }
  return header;
}

/// Checks [count] consecutive EmberPow headers starting at [startHeight]
/// that must follow the block [prevHash]. Returns them in order.
List<NemberHeader> verifyHeaderRun({
  required int startHeight,
  required String prevHash,
  required String hex,
  required int count,
}) {
  final raw = hexToBytes(hex);
  if (count <= 0 || raw.length != count * kNemberHeaderSize) {
    throw NemberProofException("header run has the wrong size");
  }
  final out = <NemberHeader>[];
  var prev = prevHash.toLowerCase();
  for (int i = 0; i < count; i++) {
    final h = NemberHeader.parse(
      Uint8List.sublistView(
        raw,
        i * kNemberHeaderSize,
        (i + 1) * kNemberHeaderSize,
      ),
      kNemberMainnetEmberpowActivationTime,
    );
    if (h.height != startHeight + i) {
      throw NemberProofException("header height field differs");
    }
    if (h.prevHash != prev) {
      throw NemberProofException("headers do not link");
    }
    if (!h.meetsTarget) {
      throw NemberProofException("header does not meet its target");
    }
    out.add(h);
    prev = h.hash;
  }
  return out;
}

/// Checks that transaction [txid] is in the block whose header has
/// [merkleRoot], with the branch from blockchain.transaction.get_merkle.
void verifyTransactionInBlock({
  required String txid,
  required List<String> branch,
  required int pos,
  required String merkleRoot,
}) {
  if (merkleRootFromBranch(txid, branch, pos) != merkleRoot.toLowerCase()) {
    throw NemberProofException("transaction is not in the block");
  }
}
