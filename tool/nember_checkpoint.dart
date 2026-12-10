// Copyright (c) 2026 Nember developers
//
// Computes the checkpoint for lib/nember/header_proofs.dart from a Nember
// node, so the value in the app never has to be taken from an ElectrumX
// server. Input: lines "height blockhash headerhex" for heights 0..N, made
// on a node with:
//   for h in $(seq 0 N); do b=$(nember-cli getblockhash $h);
//     echo "$h $b $(nember-cli getblockheader $b false)"; done > headers.txt
// Run: dart run tool/nember_checkpoint.dart headers.txt
//
// Checks that the app's EmberPow code gives the node's hash for every
// header and that the headers link, then prints the height, the block hash
// and the root of the merkle tree of all block hashes (ElectrumX method).

import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:stackwallet/nember/emberpow.dart';
import 'package:stackwallet/nember/header_proofs.dart';

Uint8List _sha256d(List<int> b) => Uint8List.fromList(
  crypto.sha256.convert(crypto.sha256.convert(b).bytes).bytes,
);

/// Bitcoin-style merkle root of display-order hashes (last one doubled on
/// odd levels), as ElectrumX's Merkle.root().
String merkleRoot(List<String> displayHashes) {
  var level = [
    for (final h in displayHashes)
      Uint8List.fromList(hexToBytes(h).reversed.toList()),
  ];
  while (level.length > 1) {
    if (level.length.isOdd) level.add(level.last);
    level = [
      for (int i = 0; i < level.length; i += 2)
        _sha256d([...level[i], ...level[i + 1]]),
    ];
  }
  return bytesToHex(level.single.reversed.toList());
}

void main(List<String> args) {
  final lines = File(args.single)
      .readAsLinesSync()
      .where((l) => l.trim().isNotEmpty)
      .toList();
  final hashes = <String>[];
  String? prev;
  for (int i = 0; i < lines.length; i++) {
    final parts = lines[i].trim().split(' ');
    final height = int.parse(parts[0]);
    final nodeHash = parts[1];
    final header = parts[2];
    if (height != i) throw StateError("line $i has height $height");
    final h = NemberHeader.parse(
      hexToBytes(header),
      kNemberMainnetEmberpowActivationTime,
    );
    if (height == 0) {
      if (h.hash.isNotEmpty) throw StateError("genesis is not pre-EmberPow");
    } else {
      if (h.hash != nodeHash) {
        throw StateError("block $height: app hash ${h.hash} != $nodeHash");
      }
      if (h.height != height) throw StateError("block $height: height field");
      if (h.prevHash != prev) throw StateError("block $height: does not link");
      if (!h.meetsTarget) throw StateError("block $height: target");
    }
    hashes.add(nodeHash);
    prev = nodeHash;
  }
  stdout.writeln("checked ${lines.length} headers: app hash == node hash");
  stdout.writeln("height: ${lines.length - 1}");
  stdout.writeln("blockHash: ${hashes.last}");
  stdout.writeln("headersRoot: ${merkleRoot(hashes)}");
}
