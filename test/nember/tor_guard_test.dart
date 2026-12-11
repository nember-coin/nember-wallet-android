// Copyright (c) 2026 Nember developers
// Nember builds have no Tor feature, and pTorService throws there. The
// wallet network screen and the Electrum server test must only read it
// behind the feature check (both were found unguarded in the testnet run).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void expectGuarded(String path, String marker) {
  final lines = File(path).readAsLinesSync();
  final i = lines.indexWhere((l) => l.contains(marker));
  expect(i, isNot(-1), reason: "marker not found in $path");
  final around = lines.sublist(i, i + 4).join("\n");
  expect(around.contains("AppFeature.tor"), true, reason: "$path:${i + 1}");
}

void main() {
  test("wallet network screen reads Tor status behind the feature", () {
    expectGuarded(
      "lib/pages/settings_views/wallet_settings_view/"
          "wallet_network_settings_view/wallet_network_settings_view.dart",
      "_torConnectionStatus = ",
    );
  });

  test("Electrum server test reads Tor behind the feature", () {
    expectGuarded(
      "lib/utilities/test_node_connection.dart",
      "overrideTorService:",
    );
  });
}
