// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.
//
// Follows the server's chain from the built-in checkpoint to its tip and
// proves the wallet's transactions against it.
//
// Server answers can be kept in a [NemberProofCache] between app starts:
// headers in runs of [NemberChainVerifier.cacheRun], header proofs below the
// checkpoint and merkle proofs of transactions. Everything read back from
// the cache is checked again exactly like a fresh server answer, so the
// cache saves time and data, never trust. Without a cache everything is kept
// in memory only and fetched again on each app start.

import 'dart:convert';
import 'dart:typed_data';

import 'package:mutex/mutex.dart';

import 'difficulty.dart';
import 'emberpow.dart';
import 'header_proofs.dart';
import 'server_guard.dart' show ElectrumRequest;

/// Where server answers are kept between app starts. Values are plain
/// strings of public chain data.
abstract class NemberProofCache {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
  Future<void> clear();
}

/// A [NemberProofCache] in memory, for tests.
class NemberMemoryProofCache implements NemberProofCache {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<void> clear() async => values.clear();
}

class NemberChainVerifier {
  NemberChainVerifier({
    required this.genesisHash,
    required this.genesisHeaderHex,
    ({int height, String blockHash, String headersRoot})? checkpoint,
    int Function()? nowSeconds,
    this.cache,
    this.cacheRun = 100,
    this.maxReorgDepth = 100,
  }) : assert(cacheRun > 0),
       checkpoint = checkpoint ?? kNemberCheckpoint,
       _now =
           nowSeconds ?? (() => DateTime.now().millisecondsSinceEpoch ~/ 1000);

  final String genesisHash;
  final String genesisHeaderHex;
  final ({int height, String blockHash, String headersRoot}) checkpoint;

  /// Optional store for server answers between app starts.
  final NemberProofCache? cache;

  /// Headers are cached in runs of this many. Only full runs are written,
  /// so each run is written once; the last part run is fetched again on the
  /// next app start.
  final int cacheRun;

  /// Block hashes and merkle roots of verified headers above the
  /// checkpoint; index 0 is checkpoint.height + 1.
  final List<String> _hashes = [];
  final List<String> _merkleRoots = [];

  /// Time and difficulty of the blocks: first the [kNemberDgwPastBlocks]
  /// blocks up to and including the checkpoint, then one per verified header
  /// above it. Needed for the difficulty and time rules.
  final List<NemberWork> _work = [];

  /// Raw headers above the last full cached run (only with a cache).
  final List<String> _rawTail = [];

  /// Number of full runs of headers in the cache.
  int _cachedRuns = 0;

  /// True while the verified chain came from the cache and has not yet
  /// been matched with a server.
  bool _fromCache = false;

  final int Function() _now;
  final Mutex _lock = Mutex();

  /// Lowest height whose block was dropped by a reorganisation since the
  /// last [takeReorgHeight], or null.
  int? _reorgFrom;

  /// Proved headers at or below the checkpoint.
  final Map<int, NemberHeaderProof> _old = {};

  /// Transactions already proved: txid -> height.
  final Map<String, int> _provedTxs = {};

  /// Goes up whenever verified blocks are dropped, so a proof that was
  /// being checked across a reorganisation is checked again.
  int _generation = 0;

  /// Most headers asked for at once; ElectrumX allows up to 2016.
  static const int chunk = 2016;

  /// How far back a reorganisation is followed before giving up. The node
  /// itself refuses reorganisations deeper than 60 blocks once it is in sync.
  final int maxReorgDepth;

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

  /// Makes sure the verified chain reaches at least [height]. Unlike
  /// [syncTo] it never moves the tip down, so a check that waited for the
  /// lock cannot undo a newer sync.
  Future<void> syncAtLeast(ElectrumRequest request, int height) =>
      _lock.protect(() async {
        if (_work.isNotEmpty && verifiedHeight >= height) return;
        await _syncTo(request, height);
      });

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
    if (_work.isEmpty && !await _loadFromCache()) {
      await _checkCheckpointBlock(request);
      await _loadWorkBeforeCheckpoint(request);
    }
    // Blocks the server no longer has (reorganisation). The fork point is
    // found first without changing anything, so a server cannot roll the
    // chain back a little on every refresh.
    int keep = verifiedHeight < tipHeight ? verifiedHeight : tipHeight;
    bool matched = false;
    while (keep > checkpoint.height && verifiedHeight - keep <= maxReorgDepth) {
      final h = await _serverHeaders(request, keep, 1);
      if (h.length == kNemberHeaderSize * 2 &&
          _hashFromHex(h) == hashAt(keep)) {
        matched = true;
        break;
      }
      keep--;
    }
    if (matched && keep == tipHeight && tipHeight < verifiedHeight) {
      // The server is behind but on the same chain (for example a backup
      // server a block late): keep the longer verified chain.
      _fromCache = false;
      return;
    }
    if (verifiedHeight - keep > maxReorgDepth) {
      if (_fromCache) {
        // A chain kept from an earlier run that this server does not
        // follow: start again from the checkpoint, as on a first start.
        await _forgetChain(markReorg: true);
        return _syncTo(request, tipHeight);
      }
      throw NemberProofException("reorganisation deeper than allowed");
    }
    while (verifiedHeight > keep) {
      await _dropLast();
    }
    _fromCache = false;
    while (verifiedHeight < tipHeight) {
      final start = verifiedHeight + 1;
      final count = (tipHeight - verifiedHeight).clamp(1, chunk);
      final hex = await _serverHeaders(request, start, count);
      final got = hex.length ~/ (kNemberHeaderSize * 2);
      if (got < 1 || got > count) {
        throw NemberProofException("server did not send its headers");
      }
      _appendRun(start, hex, got);
      await _saveFullRuns();
    }
  }

  /// Checks [count] headers from [start] that follow the verified tip and
  /// adds them. Nothing is added unless all of them pass.
  void _appendRun(int start, String hex, int count) {
    final headers = verifyHeaderRun(
      startHeight: start,
      prevHash: verifiedTipHash,
      hex: hex,
      count: count,
    );
    // The rules look back at most kNemberDgwPastBlocks blocks.
    final work = _work.length > kNemberDgwPastBlocks
        ? _work.sublist(_work.length - kNemberDgwPastBlocks)
        : [..._work];
    for (final h in headers) {
      _checkWork(h, work);
      work.add((time: h.time, bits: h.bits));
    }
    const size = kNemberHeaderSize * 2;
    for (int i = 0; i < headers.length; i++) {
      final h = headers[i];
      _hashes.add(h.hash);
      _merkleRoots.add(h.merkleRoot);
      _work.add((time: h.time, bits: h.bits));
      if (cache != null) _rawTail.add(hex.substring(i * size, (i + 1) * size));
    }
  }

  /// Writes every full run of new headers to the cache.
  Future<void> _saveFullRuns() async {
    final c = cache;
    if (c == null) return;
    while (_rawTail.length >= cacheRun) {
      await c.write(
        "h:$_cachedRuns",
        base64.encode(hexToBytes(_rawTail.sublist(0, cacheRun).join())),
      );
      _rawTail.removeRange(0, cacheRun);
      _cachedRuns++;
    }
  }

  /// The header's difficulty must be exactly what the node's rule gives,
  /// and its time must follow the node's time rules. [work] holds the
  /// blocks before it.
  void _checkWork(NemberHeader h, List<NemberWork> work) {
    final history = work.length > kNemberDgwPastBlocks
        ? work.sublist(work.length - kNemberDgwPastBlocks)
        : work;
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
    final start = checkpoint.height - kNemberDgwPastBlocks + 1;
    final hex = await _serverHeaders(request, start, kNemberDgwPastBlocks);
    _setWorkBeforeCheckpoint(hex);
    await cache?.write("pre", hex);
  }

  void _setWorkBeforeCheckpoint(String hex) {
    const n = kNemberDgwPastBlocks;
    final start = checkpoint.height - n + 1;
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

  String get _cacheId => "${checkpoint.height}:${checkpoint.blockHash}";

  /// Rebuilds the verified chain from cached headers, checking each one
  /// again. Returns false (and empties the cache if it is unusable or made
  /// for another checkpoint) when the server has to be asked instead.
  Future<bool> _loadFromCache() async {
    final c = cache;
    if (c == null) return false;
    if (await c.read("cp") != _cacheId) {
      await c.clear();
      await c.write("cp", _cacheId);
      return false;
    }
    final pre = await c.read("pre");
    if (pre == null) return false;
    try {
      _setWorkBeforeCheckpoint(pre);
      for (int i = 0; ; i++) {
        final hex = _runHex(await c.read("h:$i"));
        if (hex == null) break;
        _appendRun(verifiedHeight + 1, hex, cacheRun);
        _rawTail.clear();
        _cachedRuns = i + 1;
      }
    } catch (_) {
      // Anything wrong with the cache: start from the checkpoint.
      await _forgetChain();
      return false;
    }
    _fromCache = _hashes.isNotEmpty;
    return true;
  }

  /// Hex of a cached run of headers, or null if there is none or it is
  /// not a whole run.
  String? _runHex(String? saved) {
    if (saved == null) return null;
    final Uint8List bytes;
    try {
      bytes = base64.decode(saved);
    } on FormatException {
      return null;
    }
    if (bytes.length != cacheRun * kNemberHeaderSize) return null;
    return bytesToHex(bytes);
  }

  /// Forgets the verified chain and the cached headers (not the cached
  /// proofs, which are checked again whenever they are used). With
  /// [markReorg] every block above the checkpoint counts as dropped.
  Future<void> _forgetChain({bool markReorg = false}) async {
    if (markReorg && _hashes.isNotEmpty) {
      _generation++;
      _provedTxs.removeWhere((_, h) => h > checkpoint.height);
      _markDropped(checkpoint.height + 1);
    }
    final c = cache;
    if (c != null) {
      await c.delete("pre");
      for (int i = 0; i < _cachedRuns; i++) {
        await c.delete("h:$i");
      }
      // Runs after a broken one may still be there.
      for (int i = _cachedRuns; await c.read("h:$i") != null; i++) {
        await c.delete("h:$i");
      }
    }
    _hashes.clear();
    _merkleRoots.clear();
    _work.clear();
    _rawTail.clear();
    _cachedRuns = 0;
    _fromCache = false;
  }

  Future<void> _dropLast() async {
    final c = cache;
    if (c != null && _rawTail.isEmpty && _cachedRuns > 0) {
      // The last block is in the newest cached run: take that run back.
      _cachedRuns--;
      final hex = _runHex(await c.read("h:$_cachedRuns"));
      await c.delete("h:$_cachedRuns");
      const size = kNemberHeaderSize * 2;
      if (hex == null) {
        // Start again from the checkpoint on the next sync.
        _cachedRuns++;
        await _forgetChain(markReorg: true);
        throw NemberProofException("cached headers are missing");
      }
      for (int i = 0; i < cacheRun; i++) {
        _rawTail.add(hex.substring(i * size, (i + 1) * size));
      }
    }
    // Forget proofs of transactions in the dropped block.
    final height = verifiedHeight;
    _generation++;
    _provedTxs.removeWhere((_, h) => h >= height);
    _markDropped(height);
    _hashes.removeLast();
    _merkleRoots.removeLast();
    _work.removeLast();
    if (_rawTail.isNotEmpty) _rawTail.removeLast();
  }

  void _markDropped(int height) {
    final r = _reorgFrom;
    _reorgFrom = r == null || height < r ? height : r;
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
    final key = "o:$height";
    final saved = await cache?.read(key);
    if (saved != null) {
      try {
        return _checkUnderCheckpoint(height, jsonDecode(saved));
      } on NemberProofException {
        // Ask the server instead.
      } on FormatException {
        // Ask the server instead.
      }
    }
    final r = await request("blockchain.block.header", [
      height,
      checkpoint.height,
    ]);
    final proof = _checkUnderCheckpoint(height, r);
    await cache?.write(
      key,
      jsonEncode({
        "header": (r as Map)["header"],
        "branch": r["branch"],
        "root": r["root"],
      }),
    );
    return proof;
  }

  NemberHeaderProof _checkUnderCheckpoint(int height, dynamic r) {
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
    final generation = _generation;
    final merkleRoot = await merkleRootAt(request, height);
    final key = "t:$txid";
    final saved = await cache?.read(key);
    if (saved != null) {
      try {
        final s = jsonDecode(saved);
        if (s is Map && s["block_height"] == height) {
          _checkMerkleReply(txid, height, s, merkleRoot);
          if (generation != _generation) {
            return proveTransaction(request, txid, height);
          }
          _provedTxs[txid] = height;
          return;
        }
      } on NemberProofException {
        // Ask the server instead.
      } on FormatException {
        // Ask the server instead.
      }
    }
    final r = await request("blockchain.transaction.get_merkle", [
      txid,
      height,
    ]);
    if (generation != _generation) {
      // Blocks were dropped while waiting: check against the chain now.
      return proveTransaction(request, txid, height);
    }
    _checkMerkleReply(txid, height, r, merkleRoot);
    _provedTxs[txid] = height;
    await cache?.write(
      key,
      jsonEncode({
        "block_height": height,
        "merkle": (r as Map)["merkle"],
        "pos": r["pos"],
      }),
    );
  }

  void _checkMerkleReply(
    String txid,
    int height,
    dynamic r,
    String merkleRoot,
  ) {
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
      merkleRoot: merkleRoot,
    );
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
