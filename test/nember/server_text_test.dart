// Copyright (c) 2026 Nember developers
//
// Server text reaches the user only as a short plain message.

import "package:flutter_test/flutter_test.dart";
import "package:stackwallet/nember/server_text.dart";

void main() {
  test("node errors pass as they are", () {
    for (final t in [
      "min relay fee not met, 1000 < 1000000 (code 66)",
      "txn-mempool-conflict",
      "bad-txns-inputs-missingorspent",
      "insufficient fee, rejecting replacement; new feerate 0.01 <= old feerate 0.01",
      "64: dust",
      "Missing inputs",
    ]) {
      expect(nemberSafeServerText(t), t);
    }
  });

  test("links, domains, markup and long text are replaced", () {
    for (final t in [
      "Please update your wallet at https://nember-wallet.example/update",
      "<a href='x'>Update required</a>",
      "Update required: visit nember-update.com now",
      "Download the new version from github.com/somebody/wallet",
      "Unsupported version. See www.example.org",
      "Write to support@example.org",
      "line one\nline two with nember.org",
      "x" * 161,
      "",
      "Update at nember․org", // one-dot leader that looks like a dot
    ]) {
      expect(nemberSafeServerText(t), kNemberServerErrorFallback, reason: t);
    }
  });

  test("whitespace is folded to one line", () {
    expect(
      nemberSafeServerText("  txn-mempool-conflict \n "),
      "txn-mempool-conflict",
    );
  });

  test("server error object keeps only safe text", () {
    expect(
      NemberServerError("go to https://evil.example").toString(),
      "Server error: $kNemberServerErrorFallback",
    );
    expect(NemberServerError("Missing inputs").message, "Missing inputs");
    expect(
      nemberRpcErrorText({"code": 1, "message": "txn-mempool-conflict"}),
      "txn-mempool-conflict",
    );
    expect(nemberRpcErrorText("plain"), "plain");
    expect(nemberRpcErrorText(null), "");
  });
}
