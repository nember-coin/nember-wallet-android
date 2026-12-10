// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.
//
// Checks every new ElectrumX connection before the wallet uses it.

import '../wallets/crypto_currency/crypto_currency.dart';

/// Version of this app, sent to servers as "nember-wallet/<version>". Lets the
/// server operators turn away a dangerous old version (ElectrumX DROP_CLIENT).
/// Keep in step with the version in pubspec.yaml when releasing.
const String kNemberWalletVersion = "0.1.0";

/// The Electrum protocol version this app speaks.
const String kElectrumProtocolVersion = "1.4";

String get nemberClientName => "nember-wallet/$kNemberWalletVersion";

/// A server failed a check and must not be used.
class NemberServerRejectedException implements Exception {
  NemberServerRejectedException(this.reason);

  /// Our own fixed text, never text from the server.
  final String reason;

  @override
  String toString() => "NemberServerRejectedException: $reason";
}

typedef ElectrumRequest = Future<dynamic> Function(
  String method, [
  dynamic params,
]);

/// Runs right after a connection is opened, in place of the plain
/// `server.version` call. Throws [NemberServerRejectedException] if the
/// server belongs to another chain or answers nonsense.
Future<void> nemberCheckNewConnection(
  ElectrumRequest request,
  Nember coin,
) async {
  // server.version must be the first call of a session.
  final version = await request("server.version", [
    nemberClientName,
    kElectrumProtocolVersion,
  ]);
  if (version is! List || version.length != 2) {
    throw NemberServerRejectedException("unexpected server.version reply");
  }

  final features = await request("server.features");
  if (features is! Map) {
    throw NemberServerRejectedException("unexpected server.features reply");
  }
  final genesis = features["genesis_hash"];
  if (genesis is! String || genesis.toLowerCase() != coin.genesisHash) {
    throw NemberServerRejectedException(
      "server is on another chain (genesis hash differs)",
    );
  }
}
