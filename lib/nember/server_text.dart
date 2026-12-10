// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.
//
// Text from a server is never shown as it is. In 2018-19 attackers ran
// Electrum servers whose error messages told users to "update" from a link
// to a fake wallet. Here a server message reaches the user only if it is a
// short plain sentence like the node's own errors ("min relay fee not met",
// "txn-mempool-conflict"): no links, addresses, domains or markup.
// Anything else is replaced with our own fixed text.

const String kNemberServerErrorFallback =
    "The server returned an error. Its message is not shown because it "
    "could contain a link.";

final RegExp _allowed = RegExp(r"^[A-Za-z0-9 ,;:()<>=_'\-\.]*$");
// A dot is only allowed between two digits (amounts like 0.01).
final RegExp _badDot = RegExp(r"(?<!\d)\.|\.(?!\d)");

/// [text] if it is a safe plain message, otherwise our fixed text.
String nemberSafeServerText(String text) {
  final t = text.replaceAll(RegExp(r"\s+"), " ").trim();
  if (t.isEmpty ||
      t.length > 160 ||
      !_allowed.hasMatch(t) ||
      _badDot.hasMatch(t)) {
    return kNemberServerErrorFallback;
  }
  return t;
}

/// An error that came from a server, with text that is safe to show.
class NemberServerError implements Exception {
  NemberServerError(String serverText)
    : message = nemberSafeServerText(serverText);

  final String message;

  @override
  String toString() => "Server error: $message";
}

/// The server's own words inside an error, if it has any.
String nemberServerMessageOf(Object e) {
  try {
    final m = (e as dynamic).message;
    if (m is String) return m;
  } catch (_) {}
  return e.toString();
}

/// Text of a JSON-RPC "error" field: {"code": 1, "message": "..."} or a
/// plain string.
String nemberRpcErrorText(Object? error) {
  if (error is Map && error["message"] is String) {
    return error["message"] as String;
  }
  return error?.toString() ?? "";
}
