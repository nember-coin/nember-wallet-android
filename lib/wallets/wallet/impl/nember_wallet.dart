// Copyright (c) 2026 Nember developers
// Based on dogecoin_wallet.dart from Stack Wallet (GPL-3.0).

import 'package:electrum_adapter/electrum_adapter.dart';
import 'package:isar_community/isar.dart';

import '../../../nember/chain_verifier.dart';
import '../../../nember/header_proofs.dart';
import '../../../nember/hive_proof_cache.dart';
import '../../../nember/pool.dart';
import '../../../nember/server_cross_check.dart';
import '../../../nember/tls_pin.dart';
import '../../../nember/tx_check.dart';

import '../../../models/isar/models/blockchain_data/address.dart';
import '../../../models/input.dart';
import '../../../models/paymint/fee_object_model.dart';
import '../../../models/isar/models/blockchain_data/transaction.dart';
import '../../../models/isar/models/blockchain_data/utxo.dart';
import '../../../models/isar/models/blockchain_data/v2/input_v2.dart';
import '../../../models/isar/models/blockchain_data/v2/output_v2.dart';
import '../../../models/isar/models/blockchain_data/v2/transaction_v2.dart';
import '../../../utilities/amount/amount.dart';
import '../../../utilities/extensions/extensions.dart';
import '../../../utilities/logger.dart';
import '../../crypto_currency/crypto_currency.dart';
import '../../models/tx_data.dart';
import '../../crypto_currency/interfaces/electrumx_currency_interface.dart';
import '../intermediate/bip39_hd_wallet.dart';
import '../wallet_mixin_interfaces/coin_control_interface.dart';
import '../wallet_mixin_interfaces/electrumx_interface.dart';
import '../wallet_mixin_interfaces/extended_keys_interface.dart';

class NemberWallet<T extends ElectrumXCurrencyInterface>
    extends Bip39HDWallet<T>
    with ElectrumXInterface<T>, ExtendedKeysInterface<T>, CoinControlInterface {
  NemberWallet(CryptoCurrencyNetwork network) : super(Nember(network) as T);

  // ===========================================================================
  // Nember: do not take the server's word for it.
  //
  // Before the wallet uses what a server says, the block headers from the
  // built-in checkpoint to the tip are checked (link and EmberPow), every
  // confirmed transaction is proved to be in its block (merkle proof), and
  // the JSON of every transaction is checked against its raw bytes.
  // The checkpoint is for the main network only.

  late final NemberChainVerifier _chainVerifier = NemberChainVerifier(
    genesisHash: cryptoCurrency.genesisHash,
    genesisHeaderHex: "",
    // Headers and proofs are kept between app starts and checked again
    // when read back (see chain_verifier.dart).
    cache: _nemberProofsOn
        ? NemberHiveProofCache(nemberProofBoxName(walletId))
        : null,
  );

  bool get _nemberProofsOn =>
      cryptoCurrency.network == CryptoCurrencyNetwork.main;

  Future<dynamic> _nemberRequest(String method, [dynamic params]) =>
      electrumXClient.request(
        command: method,
        args: (params as List<dynamic>?) ?? const [],
      );

  /// Checks [tx] against its raw bytes and rewrites what the wallet reads
  /// from them (see tx_check.dart).
  void _nemberClean(Map<String, dynamic> tx, String txid) =>
      nemberCheckVerboseTx(
        tx,
        txid,
        p2pkhPrefix: cryptoCurrency.networkParams.p2pkhPrefix,
        p2shPrefix: cryptoCurrency.networkParams.p2shPrefix,
      );

  /// Checks [tx] and proves it is in the block at [height]. Returns the
  /// height the wallet may use: [height] once proved, 0 (unconfirmed) for a
  /// block above the chain verified in this refresh, which is proved on a
  /// later refresh. Headers are never fetched past that chain here, so a
  /// server cannot add blocks the second-server check has not seen.
  Future<int?> _nemberCheckTx(
    Map<String, dynamic> tx,
    String txid,
    int? height,
  ) async {
    _nemberClean(tx, txid);
    if (!_nemberProofsOn) return height;
    // Block hash and time only from the proved header.
    tx.remove("blockhash");
    tx.remove("blocktime");
    tx.remove("time");
    if (height == null || height <= 0) return height;
    if (height > _chainVerifier.verifiedHeight) return 0;
    await _chainVerifier.proveTransaction(_nemberRequest, txid, height);
    final block = await _chainVerifier.blockAt(_nemberRequest, height);
    tx["blockhash"] = block.hash;
    tx["blocktime"] = block.time;
    return height;
  }

  @override
  Future<void> updateChainHeight() async {
    int height = await fetchChainHeight();
    _nemberSpent = null;
    if (_nemberProofsOn) {
      await _nemberLoadAgreed();
      await _chainVerifier.syncTo(_nemberRequest, height);
      // Confirmations count only from headers the wallet has checked.
      height = _chainVerifier.verifiedHeight;
      await _nemberForgetDroppedBlocks();
      await _nemberMaybeCrossCheck();
      height = _nemberConfirmedHeight(height);
    }
    await info.updateCachedChainHeight(newHeight: height, isar: mainDB.isar);
  }

  /// Highest block the other public server has shown with the same hash.
  /// Kept in the proof cache so that confirmations do not drop to zero on
  /// the next start; it only counts while the verified chain still has
  /// that hash, so a changed cache cannot add trust.
  ({int height, String hash})? _nemberAgreed;
  bool _nemberAgreedLoaded = false;

  /// Result of this wallet's last second-server check.
  NemberServerAgreement? _nemberAgreement;

  Future<void> _nemberLoadAgreed() async {
    if (_nemberAgreedLoaded) return;
    _nemberAgreedLoaded = true;
    final s = await _chainVerifier.cache?.read("agreed");
    final parts = s?.split(":");
    final h = parts?.length == 2 ? int.tryParse(parts![0]) : null;
    if (h != null) _nemberAgreed = (height: h, hash: parts![1]);
  }

  Future<void> _nemberSetAgreed(int height, String hash) async {
    _nemberAgreed = (height: height, hash: hash);
    await _chainVerifier.cache?.write("agreed", "$height:$hash");
  }

  /// Height that confirmations count from. EmberPow headers are checked
  /// without the DAG, so a lying server could make fake headers cheaply;
  /// the other server's word is what makes a block count. Blocks above the
  /// last height both servers agree on stay unconfirmed. Only when the
  /// other server cannot be reached while connected to an official server
  /// is the wallet's own verified chain used alone.
  int _nemberConfirmedHeight(int verified) {
    final a = _nemberAgreed;
    final agreed = a != null && _chainVerifier.hashAt(a.height) == a.hash
        ? a.height
        : _chainVerifier.checkpoint.height;
    final state = _nemberAgreement;
    if (state == NemberServerAgreement.agree ||
        state == NemberServerAgreement.disagree ||
        !kNemberPublicServers.contains(electrumXClient.host)) {
      return agreed < verified ? agreed : verified;
    }
    return verified;
  }

  /// After a reorganisation, stored transactions from dropped blocks are
  /// marked unconfirmed so that the next refresh proves them again.
  Future<void> _nemberForgetDroppedBlocks() async {
    final from = _chainVerifier.takeReorgHeight();
    if (from == null) return;
    final a = _nemberAgreed;
    if (a != null && from <= a.height) {
      final hash = _chainVerifier.hashAt(from - 1);
      if (hash != null) await _nemberSetAgreed(from - 1, hash);
    }
    final txs = await mainDB.isar.transactionV2s
        .where()
        .walletIdEqualTo(walletId)
        .filter()
        .heightGreaterThan(from - 1)
        .findAll();
    if (txs.isEmpty) return;
    Logging.instance.w(
      "Nember: ${txs.length} transactions were in dropped blocks",
    );
    await mainDB.updateOrPutTransactionV2s([
      for (final t in txs) t.copyWith(height: -1),
    ]);
  }

  /// Outpoints spent by confirmed transactions stored in this wallet
  /// ("txid:vout"): proved, and at or below the height both servers agree
  /// on. Others are left out, so a server cannot use them to lock real
  /// coins (a blocked UTXO stays frozen).
  Set<String>? _nemberSpent;

  Future<Set<String>> _nemberSpentOutpoints() async {
    if (_nemberSpent != null) return _nemberSpent!;
    final txs = await mainDB.isar.transactionV2s
        .where()
        .walletIdEqualTo(walletId)
        .filter()
        .heightBetween(1, info.cachedChainHeight)
        .findAll();
    return _nemberSpent = {
      for (final t in txs)
        for (final i in t.inputs)
          if (i.outpoint != null) "${i.outpoint!.txid}:${i.outpoint!.vout}",
    };
  }

  DateTime? _nemberLastCrossCheck;

  /// Asks the other public server for its tip when the verified chain has
  /// grown past the last agreed block (at most every 50 s, about one block)
  /// and otherwise every 10 minutes. Only headers are asked for. Never
  /// fails the refresh: if the other server cannot be reached the result is
  /// "unknown".
  Future<void> _nemberMaybeCrossCheck() async {
    final now = DateTime.now();
    final last = _nemberLastCrossCheck;
    final grown = _chainVerifier.verifiedHeight > (_nemberAgreed?.height ?? -1);
    if (last != null &&
        now.difference(last) <
            (grown
                ? const Duration(seconds: 50)
                : const Duration(minutes: 10))) {
      return;
    }
    _nemberLastCrossCheck = now;
    ElectrumClient? other;
    NemberCrossCheck result;
    try {
      final otherHost = nemberOtherServer(electrumXClient.host);
      other = ElectrumClient(
        await nemberConnect(
          otherHost,
          port: 50002,
          useSSL: true,
          timeout: const Duration(seconds: 10),
        ),
        otherHost,
        50002,
        true,
        null,
      );
      final o = other;
      result = await nemberCrossCheck(
        other: (method, [params]) =>
            o.request(method, params).timeout(const Duration(seconds: 20)),
        coin: cryptoCurrency as Nember,
        ourHeight: _chainVerifier.verifiedHeight,
        ourHashAt: _chainVerifier.hashAt,
      );
    } catch (e) {
      Logging.instance.w("Nember: second server check failed: $e");
      result = const NemberCrossCheck(
        NemberServerAgreement.unknown,
        "the other server could not be reached",
      );
    } finally {
      await other?.close().catchError((_) {});
    }
    if (result.state == NemberServerAgreement.disagree) {
      Logging.instance.w("Nember: servers disagree: ${result.reason}");
    }
    final h = result.height;
    final hash = h == null ? null : _chainVerifier.hashAt(h);
    if (hash != null) await _nemberSetAgreed(h!, hash);
    _nemberAgreement = result.state;
    nemberServerAgreement.value = result;
  }

  @override
  Future<UTXO> parseUTXO({required Map<String, dynamic> jsonUTXO}) async {
    final txid = jsonUTXO["tx_hash"] as String;
    final tx = await electrumXCachedClient.getTransaction(
      txHash: txid,
      verbose: true,
      cryptoCurrency: cryptoCurrency,
    );
    final height = await _nemberCheckTx(tx, txid, jsonUTXO["height"] as int?);
    final pos = jsonUTXO["tx_pos"];
    final value = jsonUTXO["value"];
    if (pos is! int ||
        value is! int ||
        nemberOutputSats(tx, pos) != BigInt.from(value)) {
      throw NemberProofException("unspent output value differs");
    }
    // The output must pay one of this wallet's addresses (the address is
    // worked out from the script, not taken from the server).
    final owner =
        ((tx["vout"] as List)[pos] as Map)["scriptPubKey"]["addresses"] as List;
    final mine = (await fetchAddressesForElectrumXScan())
        .map((a) => a.value)
        .toSet();
    if (owner.length != 1 || !mine.contains(owner.single)) {
      throw NemberProofException("unspent output is not this wallet's");
    }
    // Built only from the checked transaction: the coinbase flag, owner
    // address, block hash and time never come from the server's JSON.
    final vin = tx["vin"] as List;
    final utxo = UTXO(
      walletId: walletId,
      txid: txid,
      vout: pos,
      value: value,
      name: "",
      isBlocked: false,
      blockedReason: null,
      isCoinbase: vin.any((e) => (e as Map)["coinbase"] != null),
      blockHash: tx["blockhash"] as String?,
      blockHeight: height,
      blockTime: tx["blocktime"] as int?,
      address: owner.single as String,
    );
    // A server can list an output that a transaction of this wallet has
    // already spent; never offer it for spending.
    if ((await _nemberSpentOutpoints()).contains("$txid:$pos")) {
      return utxo.copyWith(
        isBlocked: true,
        blockedReason: "Already spent by a transaction in this wallet.",
      );
    }
    return utxo;
  }

  /// Sending is paused while the two public servers show different chains.
  void _nemberCheckSendAllowed() {
    if (_nemberProofsOn &&
        nemberServerAgreement.value?.state == NemberServerAgreement.disagree) {
      throw Exception(
        "Sending is paused: the two Nember servers show different chains. "
        "Please try again later.",
      );
    }
  }

  @override
  Future<TxData> prepareSend({required TxData txData}) {
    _nemberCheckSendAllowed();
    return super.prepareSend(txData: txData);
  }

  /// Same as the upstream confirmSend, but the server's reply must be the
  /// id of the transaction the wallet built; anything else is an error and
  /// no coins are marked as used.
  @override
  Future<TxData> confirmSend({required TxData txData}) async {
    _nemberCheckSendAllowed();
    final expected = nemberTxid(txData.raw!);
    final reply = await electrumXClient.broadcastTransaction(
      rawTx: txData.raw!,
    );
    if (reply.toLowerCase() != expected) {
      throw Exception(
        "The server gave an unexpected reply. The payment may not have "
        "been sent: check the transaction list before trying again.",
      );
    }
    txData = txData.copyWith(
      usedUTXOs: txData.usedUTXOs!
          .map(
            (e) => e is StandardInput
                ? StandardInput(
                    e.utxo.copyWith(used: true),
                    derivePathType: e.derivePathType,
                  )
                : e,
          )
          .toList(),
      txHash: expected,
      txid: expected,
    );
    await mainDB.putUTXOs(
      txData.usedUTXOs!.whereType<StandardInput>().map((e) => e.utxo).toList(),
    );
    return await updateSentCachedTxData(txData: txData);
  }

  // 0.1 NEMB/kB, 10x the node's minimum relay fee.
  @override
  int get maximumFeerate => 10000000;

  @override
  Future<FeeObject> get fees async {
    final f = await super.fees;
    BigInt floor = cryptoCurrency.defaultFeeRate;
    try {
      final relay = Amount.fromDecimal(
        await electrumXClient.relayFee(),
        fractionDigits: cryptoCurrency.fractionDigits,
      ).raw;
      if (relay > floor) floor = relay;
    } catch (e) {
      Logging.instance.w("Nember: relay fee not available: $e");
    }
    final cap = BigInt.from(maximumFeerate);
    if (floor > cap) floor = cap;
    return FeeObject(
      numberOfBlocksFast: f.numberOfBlocksFast,
      numberOfBlocksAverage: f.numberOfBlocksAverage,
      numberOfBlocksSlow: f.numberOfBlocksSlow,
      fast: nemberClampFeeRate(f.fast, floor, cap),
      medium: nemberClampFeeRate(f.medium, floor, cap),
      slow: nemberClampFeeRate(f.slow, floor, cap),
    );
  }

  @override
  int get isarTransactionVersion => 2;

  @override
  FilterOperation? get changeAddressFilterOperation =>
      FilterGroup.and(standardChangeAddressFilters);

  @override
  FilterOperation? get receivingAddressFilterOperation =>
      FilterGroup.and(standardReceivingAddressFilters);

  // ===========================================================================

  @override
  Future<List<Address>> fetchAddressesForElectrumXScan() async {
    final allAddresses = await mainDB
        .getAddresses(walletId)
        .filter()
        .not()
        .group(
          (q) => q
              .typeEqualTo(AddressType.nonWallet)
              .or()
              .subTypeEqualTo(AddressSubType.nonWallet),
        )
        .findAll();
    return allAddresses;
  }

  // ===========================================================================

  @override
  Future<void> updateTransactions() async {
    // Get all addresses.
    final List<Address> allAddressesOld =
        await fetchAddressesForElectrumXScan();

    // Separate receiving and change addresses.
    final Set<String> receivingAddresses = allAddressesOld
        .where((e) => e.subType == AddressSubType.receiving)
        .map((e) => e.value)
        .toSet();
    final Set<String> changeAddresses = allAddressesOld
        .where((e) => e.subType == AddressSubType.change)
        .map((e) => e.value)
        .toSet();

    // Remove duplicates.
    final allAddressesSet = {...receivingAddresses, ...changeAddresses};

    // Fetch history from ElectrumX.
    final List<Map<String, dynamic>> allTxHashes = await fetchHistory(
      allAddressesSet,
    );

    // Nember: an unconfirmed incoming transaction the server no longer
    // lists was dropped or replaced, or was never real: forget it. The
    // wallet's own sends are kept (their coins stay marked as used), so a
    // server cannot hide a payment that is still waiting.
    final listed = {for (final t in allTxHashes) t["tx_hash"] as String};
    final gone =
        (await mainDB.isar.transactionV2s
                .where()
                .walletIdEqualTo(walletId)
                .filter()
                .heightIsNull()
                .or()
                .heightLessThan(1)
                .findAll())
            .where(
              (t) =>
                  t.type == TransactionType.incoming &&
                  !listed.contains(t.txid),
            )
            .map((t) => t.id)
            .toList();
    if (gone.isNotEmpty) {
      await mainDB.isar.writeTxn(
        () => mainDB.isar.transactionV2s.deleteAll(gone),
      );
    }

    // Only parse new txs (not in db yet). Nember: several at once.
    final fetched = await nemberInParallel(allTxHashes, (txHash) async {
      // Check for duplicates by searching for tx by tx_hash in db.
      final storedTx = await mainDB.isar.transactionV2s
          .where()
          .txidWalletIdEqualTo(txHash["tx_hash"] as String, walletId)
          .findFirst();

      if (storedTx == null ||
          storedTx.height == null ||
          (storedTx.height != null && storedTx.height! <= 0)) {
        // Tx not in db yet.
        final tx = await electrumXCachedClient.getTransaction(
          txHash: txHash["tx_hash"] as String,
          verbose: true,
          cryptoCurrency: cryptoCurrency,
        );

        tx["height"] = await _nemberCheckTx(
          tx,
          txHash["tx_hash"] as String,
          txHash["height"] as int?,
        );
        return tx;
      }
      return null;
    });

    final List<Map<String, dynamic>> allTransactions = [];
    for (int i = 0; i < allTxHashes.length; i++) {
      final tx = fetched[i];
      if (tx == null) continue;
      // Only tx to list once.
      if (allTransactions.indexWhere(
            (e) => e["txid"] == tx["txid"] as String,
          ) ==
          -1) {
        allTransactions.add(tx);
      }
    }

    // Nember: fetch the transactions whose outputs are spent, several at
    // once. The value and address spent come from their raw bytes.
    final spentTxids = <String>{
      for (final tx in allTransactions)
        for (final vin in tx["vin"] as List)
          if ((vin as Map)["coinbase"] == null) vin["txid"] as String,
    }.toList();
    final spentTxList = await nemberInParallel(spentTxids, (txid) async {
      final inputTx = await electrumXCachedClient.getTransaction(
        txHash: txid,
        cryptoCurrency: cryptoCurrency,
      );
      _nemberClean(inputTx, txid);
      return inputTx;
    });
    final spentTxs = {
      for (int i = 0; i < spentTxids.length; i++) spentTxids[i]: spentTxList[i],
    };

    // Parse all new txs.
    final List<TransactionV2> txns = [];
    for (final txData in allTransactions) {
      bool wasSentFromThisWallet = false;
      // Set to true if any inputs were detected as owned by this wallet.

      bool wasReceivedInThisWallet = false;
      // Set to true if any outputs were detected as owned by this wallet.

      // Parse inputs.
      BigInt amountReceivedInThisWallet = BigInt.zero;
      BigInt changeAmountReceivedInThisWallet = BigInt.zero;
      final List<InputV2> inputs = [];
      for (final jsonInput in txData["vin"] as List) {
        final map = Map<String, dynamic>.from(jsonInput as Map);

        final List<String> addresses = [];
        String valueStringSats = "0";
        OutpointV2? outpoint;

        final coinbase = map["coinbase"] as String?;

        if (coinbase == null) {
          // Not a coinbase (ie a typical input).
          final txid = map["txid"] as String;
          final vout = map["vout"] as int;

          // Fetched and checked above.
          final inputTx = spentTxs[txid]!;

          final prevOutJson = Map<String, dynamic>.from(
            (inputTx["vout"] as List).firstWhere((e) => e["n"] == vout) as Map,
          );

          final prevOut = OutputV2.fromElectrumXJson(
            prevOutJson,
            decimalPlaces: cryptoCurrency.fractionDigits,
            isFullAmountNotSats: true,
            walletOwns: false, // Doesn't matter here as this is not saved.
          );

          outpoint = OutpointV2.isarCantDoRequiredInDefaultConstructor(
            txid: txid,
            vout: vout,
          );
          valueStringSats = prevOut.valueStringSats;
          addresses.addAll(prevOut.addresses);
        }

        InputV2 input = InputV2.isarCantDoRequiredInDefaultConstructor(
          scriptSigHex: map["scriptSig"]?["hex"] as String?,
          scriptSigAsm: map["scriptSig"]?["asm"] as String?,
          sequence: map["sequence"] as int?,
          outpoint: outpoint,
          valueStringSats: valueStringSats,
          addresses: addresses,
          witness: map["witness"] as String?,
          coinbase: coinbase,
          innerRedeemScriptAsm: map["innerRedeemscriptAsm"] as String?,
          // Need addresses before we can know if the wallet owns this input.
          walletOwns: false,
        );

        // Check if input was from this wallet.
        if (allAddressesSet.intersection(input.addresses.toSet()).isNotEmpty) {
          wasSentFromThisWallet = true;
          input = input.copyWith(walletOwns: true);
        }

        inputs.add(input);
      }

      // Parse outputs.
      final List<OutputV2> outputs = [];
      for (final outputJson in txData["vout"] as List) {
        OutputV2 output = OutputV2.fromElectrumXJson(
          Map<String, dynamic>.from(outputJson as Map),
          decimalPlaces: cryptoCurrency.fractionDigits,
          isFullAmountNotSats: true,
          // Need addresses before we can know if the wallet owns this input.
          walletOwns: false,
        );

        // If output was to my wallet, add value to amount received.
        if (receivingAddresses
            .intersection(output.addresses.toSet())
            .isNotEmpty) {
          wasReceivedInThisWallet = true;
          amountReceivedInThisWallet += output.value;
          output = output.copyWith(walletOwns: true);
        } else if (changeAddresses
            .intersection(output.addresses.toSet())
            .isNotEmpty) {
          wasReceivedInThisWallet = true;
          changeAmountReceivedInThisWallet += output.value;
          output = output.copyWith(walletOwns: true);
        }

        outputs.add(output);
      }

      final totalOut = outputs
          .map((e) => e.value)
          .fold(BigInt.zero, (value, element) => value + element);

      TransactionType type;
      const TransactionSubType subType = TransactionSubType.none;

      // At least one input was owned by this wallet.
      if (wasSentFromThisWallet) {
        type = TransactionType.outgoing;

        if (wasReceivedInThisWallet) {
          if (changeAmountReceivedInThisWallet + amountReceivedInThisWallet ==
              totalOut) {
            // Definitely sent all to self.
            type = TransactionType.sentToSelf;
          } else if (amountReceivedInThisWallet == BigInt.zero) {
            // Most likely just a typical send, do nothing here yet.
          }

          // Nember has no special outputs (assets are disabled).
          // This is where we would check for them.
          // Nothing to check here.
        }
      } else if (wasReceivedInThisWallet) {
        // Only found outputs owned by this wallet.
        type = TransactionType.incoming;
      } else {
        Logging.instance.e("Unexpected tx found (ignoring it)");
        Logging.instance.d("Unexpected tx found (ignoring it): $txData");
        continue;
      }

      final tx = TransactionV2(
        walletId: walletId,
        blockHash: txData["blockhash"] as String?,
        hash: txData["hash"] as String,
        txid: txData["txid"] as String,
        height: txData["height"] as int?,
        version: txData["version"] as int,
        timestamp:
            txData["blocktime"] as int? ??
            DateTime.timestamp().millisecondsSinceEpoch ~/ 1000,
        inputs: List.unmodifiable(inputs),
        outputs: List.unmodifiable(outputs),
        type: type,
        subType: subType,
        otherData: null,
      );

      txns.add(tx);
    }

    await mainDB.updateOrPutTransactionV2s(txns);
  }

  @override
  Future<({String? blockedReason, bool blocked, String? utxoLabel})>
  checkBlockUTXO(
    Map<String, dynamic> jsonUTXO,
    String? scriptPubKeyHex,
    Map<String, dynamic> jsonTX,
    String? utxoOwnerAddress,
  ) async {
    bool blocked = false;
    String? blockedReason;

    // check for bip47 notification
    final outputs = jsonTX["vout"] as List;
    for (final output in outputs) {
      final List<String>? scriptChunks =
          (output['scriptPubKey']?['asm'] as String?)?.split(" ");
      if (scriptChunks?.length == 2 && scriptChunks?[0] == "OP_RETURN") {
        final blindedPaymentCode = scriptChunks![1];
        final bytes = blindedPaymentCode.toUint8ListFromHex;

        // https://en.bitcoin.it/wiki/BIP_0047#Sending
        if (bytes.length == 80 && bytes.first == 1) {
          blocked = true;
          blockedReason =
              "Paynym notification output. Incautious "
              "handling of outputs from notification transactions "
              "may cause unintended loss of privacy.";
          break;
        }
      }
    }

    return (blockedReason: blockedReason, blocked: blocked, utxoLabel: null);
  }

  // The wallet only spends P2PKH outputs with compressed keys: about
  // 148 bytes per input, 34 per output and 10 for the rest.
  @override
  Amount roughFeeEstimate(
    int inputCount,
    int outputCount,
    BigInt feeRatePerKB,
  ) {
    return Amount(
      rawValue: BigInt.from(
        nemberTxSizeEstimate(inputCount, outputCount) *
            (feeRatePerKB.toInt() / 1000).ceil(),
      ),
      fractionDigits: cryptoCurrency.fractionDigits,
    );
  }

  // The shared estimate walks the UTXOs unsorted, while the real send
  // sorts them first, so the preview could count more inputs than the
  // transaction uses. Pick inputs in the same order as the real send.
  @override
  Future<Amount> estimateFeeFor(Amount amount, BigInt feeRate) async {
    final available = info.cachedBalance.spendable;
    if (amount <= Amount.zero || amount >= available) {
      return super.estimateFeeFor(amount, feeRate);
    }
    final height = info.cachedChainHeight;
    final utxos = (await mainDB.getUTXOs(walletId).findAll())
        .where(
          (e) =>
              !e.isBlocked &&
              e.isConfirmed(
                height,
                cryptoCurrency.minConfirms,
                cryptoCurrency.minCoinbaseConfirms,
              ),
        )
        .map((e) => (value: e.value, blockTime: e.blockTime))
        .toList();
    final fee = nemberPreviewFee(
      coins: utxos,
      amount: amount.raw,
      height: height,
      feeFor: (inputs, outputs) =>
          roughFeeEstimate(inputs, outputs, feeRate).raw,
      dust: cryptoCurrency.dustLimit.raw,
    );
    if (fee == null) return super.estimateFeeFor(amount, feeRate);
    return Amount(rawValue: fee, fractionDigits: cryptoCurrency.fractionDigits);
  }

  // Blocks come every 60 s, so refresh more often than the shared 150 s:
  // a sent transaction then shows its first confirmation without a tap.
  @override
  Duration get periodicRefreshInterval => const Duration(seconds: 60);

  @override
  int estimateTxFee({required int vSize, required BigInt feeRatePerKB}) {
    return (feeRatePerKB * BigInt.from(vSize) ~/ BigInt.from(1000)).toInt();
  }
}

/// Keeps a fee rate (favils per kB) from the server between [floor] (the
/// node's minimum relay fee, or the server's relay fee if higher) and [cap].
BigInt nemberClampFeeRate(BigInt rate, BigInt floor, BigInt cap) {
  final low = floor > cap ? cap : floor;
  if (rate < low) return low;
  if (rate > cap) return cap;
  return rate;
}

/// Rough size in bytes of a P2PKH transaction with compressed keys.
int nemberTxSizeEstimate(int inputCount, int outputCount) =>
    148 * inputCount + 34 * outputCount + 10;

typedef NemberCoin = ({int value, int? blockTime});

/// Same order as the real coin selection in the shared send code.
List<NemberCoin> nemberSortLikeSend(List<NemberCoin> coins, int height) => [
  ...coins,
]..sort((a, b) => (b.blockTime ?? height).compareTo(a.blockTime ?? height));

/// How many inputs the send would take for [amount], in that order. Like
/// the send, it stops as soon as the coins reach the amount; coins for the
/// fee are added by [nemberPreviewFee].
int nemberInputCountFor(List<NemberCoin> coins, BigInt amount, int height) {
  BigInt running = BigInt.zero;
  int count = 0;
  for (final c in nemberSortLikeSend(coins, height)) {
    if (running >= amount) break;
    running += BigInt.from(c.value);
    count++;
  }
  return count;
}

/// The fee the send would pay for [amount], or null if the coins cannot
/// cover it. Follows the shared send: take coins newest first until the
/// amount is covered; if they cannot also pay the fee, take more coins for
/// amount + fee and try again. A change output is added only when what is
/// left after the fee is more than [dust]; otherwise the rest is the fee.
BigInt? nemberPreviewFee({
  required List<NemberCoin> coins,
  required BigInt amount,
  required int height,
  required BigInt Function(int inputs, int outputs) feeFor,
  required BigInt dust,
}) {
  final sorted = nemberSortLikeSend(coins, height);
  BigInt target = amount;
  BigInt picked = BigInt.zero;
  int count = 0;
  while (true) {
    while (picked < target && count < sorted.length) {
      picked += BigInt.from(sorted[count].value);
      count++;
    }
    final leftover = picked - amount;
    final two = feeFor(count, 2);
    if (leftover - two > dust) return two;
    final one = feeFor(count, 1);
    if (leftover >= one) return leftover;
    if (count >= sorted.length) return null;
    target = amount + one;
  }
}
