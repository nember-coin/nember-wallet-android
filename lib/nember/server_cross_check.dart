// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.
//
// A second opinion: the wallet asks the other public Nember server for its
// tip and compares it with the chain it verified through its own server.
// Only headers are asked for, so the other server learns no addresses.
// A server that hides new blocks, or shows a side chain, is noticed when
// the two do not agree.

import 'dart:math';

import 'package:flutter/foundation.dart';

import '../wallets/crypto_currency/coins/nember.dart';
import 'emberpow.dart';
import 'header_proofs.dart';
import 'server_guard.dart';

/// The public Nember servers (SSL, port 50002).
const List<String> kNemberPublicServers = [
  "electrum.nember.org",
  "electrum2.nember.org",
];

enum NemberServerAgreement { unknown, agree, disagree }

class NemberCrossCheck {
  const NemberCrossCheck(this.state, this.reason, {this.height});

  final NemberServerAgreement state;

  /// For "agree": the height at which both servers have the same block.
  final int? height;

  /// Our own fixed text, never text from a server.
  final String reason;
}

/// Latest result, for the user interface. Null until the first check.
final ValueNotifier<NemberCrossCheck?> nemberServerAgreement = ValueNotifier(
  null,
);

/// The server to ask for a second opinion while connected to [currentHost].
String nemberOtherServer(String currentHost) => kNemberPublicServers.firstWhere(
  (h) => h != currentHost,
  orElse: () => kNemberPublicServers[0],
);

/// Compares the other server's chain with ours. [ourHashAt] gives the hash
/// of our verified block at a height, or null if we do not have it.
Future<NemberCrossCheck> nemberCrossCheck({
  required ElectrumRequest other,
  required Nember coin,
  required int ourHeight,
  required String? Function(int height) ourHashAt,
  int maxGap = 2,
}) async {
  await nemberCheckNewConnection(other, coin);
  final tip = await other("blockchain.headers.subscribe");
  if (tip is! Map || tip["height"] is! int || tip["hex"] is! String) {
    return const NemberCrossCheck(
      NemberServerAgreement.unknown,
      "unexpected reply from the other server",
    );
  }
  final theirHeight = tip["height"] as int;
  final gap = (theirHeight - ourHeight).abs();
  final common = min(theirHeight, ourHeight);
  final ours = ourHashAt(common);
  if (ours == null) {
    return const NemberCrossCheck(NemberServerAgreement.unknown, "no block");
  }
  final hex = theirHeight == common
      ? tip["hex"]
      : await other("blockchain.block.header", [common]);
  if (hex is! String) {
    return const NemberCrossCheck(
      NemberServerAgreement.unknown,
      "unexpected reply from the other server",
    );
  }
  final theirs = NemberHeader.parse(
    hexToBytes(hex),
    kNemberMainnetEmberpowActivationTime,
  );
  if (theirs.hash != ours || theirs.height != common) {
    return NemberCrossCheck(
      NemberServerAgreement.disagree,
      "the servers show different blocks at height $common",
    );
  }
  if (gap > maxGap) {
    // Same chain, but one server is far behind: still a warning, and blocks
    // up to the common height count.
    return NemberCrossCheck(
      NemberServerAgreement.disagree,
      "the servers are $gap blocks apart",
      height: common,
    );
  }
  return NemberCrossCheck(NemberServerAgreement.agree, "", height: common);
}
