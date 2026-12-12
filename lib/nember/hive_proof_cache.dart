// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.
//
// Keeps the chain verifier's server answers (headers and proofs, all
// public chain data) in a lazy Hive box of their own, one per wallet, so
// values stay on disk until read. A storage error never stops the wallet:
// the server is then asked again. The box is deleted with the wallet.

import 'package:hive_ce/hive.dart' show LazyBox;

import '../db/hive/db.dart';
import '../utilities/logger.dart';
import 'chain_verifier.dart';

/// Name of the proof box of wallet [walletId].
String nemberProofBoxName(String walletId) => "nember_proofs_$walletId";

/// Deletes the proof box of wallet [walletId], if there is one.
Future<void> nemberDeleteProofBox(String walletId) async {
  try {
    await DB.instance.deleteBoxFromDisk(boxName: nemberProofBoxName(walletId));
  } catch (_) {
    // Nothing to delete.
  }
}

class NemberHiveProofCache implements NemberProofCache {
  NemberHiveProofCache(this.boxName);

  final String boxName;
  Future<LazyBox<dynamic>>? _box;

  Future<LazyBox<dynamic>> _open() => _box ??= () async {
    final hive = DB.instance.hive;
    return hive.isBoxOpen(boxName)
        ? hive.lazyBox<dynamic>(boxName)
        : await hive.openLazyBox<dynamic>(boxName);
  }();

  Future<T?> _safely<T>(Future<T> Function(LazyBox<dynamic> box) f) async {
    try {
      return await f(await _open());
    } catch (e) {
      _box = null;
      Logging.instance.w("Nember proof cache: $e");
      return null;
    }
  }

  @override
  Future<String?> read(String key) async {
    final v = await _safely((b) => b.get(key));
    return v is String ? v : null;
  }

  @override
  Future<void> write(String key, String value) =>
      _safely((b) => b.put(key, value));

  @override
  Future<void> delete(String key) => _safely((b) => b.delete(key));

  @override
  Future<void> clear() => _safely((b) => b.clear());
}
