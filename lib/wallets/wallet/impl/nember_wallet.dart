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

  Future<void> _nemberCheckTx(
    Map<String, dynamic> tx,
    String txid,
    int? height,
  ) async {
    _nemberClean(tx, txid);
    if (!_nemberProofsOn) return;
    // Block hash and time only from the proved header.
    tx.remove("blockhash");
    tx.remove("blocktime");
    tx.remove("time");
    if (height != null && height > 0) {
      if (height > _chainVerifier.verifiedHeight) {
        await _chainVerifier.syncAtLeast(_nemberRequest, height);
      }
      await _chainVerifier.proveTransaction(_nemberRequest, txid, height);
      final block = await _chainVerifier.blockAt(_nemberRequest, height);
      tx["blockhash"] = block.hash;
      tx["blocktime"] = block.time;
    }
  }

  @override
  Future<void> updateChainHeight() async {
    int height = await fetchChainHeight();
    _nemberSpent = null;
    if (_nemberProofsOn) {
      await _chainVerifier.syncTo(_nemberRequest, height);
      // Confirmations count only from headers the wallet has checked.
      height = _chainVerifier.verifiedHeight;
      await _nemberForgetDroppedBlocks();
      await _nemberMaybeCrossCheck();
    }
    await info.updateCachedChainHeight(newHeight: height, isar: mainDB.isar);
  }

  /// After a reorganisation, stored transactions from dropped blocks are
  /// marked unconfirmed so that the next refresh proves them again.
  Future<void> _nemberForgetDroppedBlocks() async {
    final from = _chainVerifier.takeReorgHeight();
    if (from == null) return;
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

  /// Outpoints spent by transactions stored in this wallet ("txid:vout").
  Set<String>? _nemberSpent;

  Future<Set<String>> _nemberSpentOutpoints() async {
    if (_nemberSpent != null) return _nemberSpent!;
    final txs = await mainDB.isar.transactionV2s
        .where()
        .walletIdEqualTo(walletId)
        .findAll();
    return _nemberSpent = {
      for (final t in txs)
        for (final i in t.inputs)
          if (i.outpoint != null) "${i.outpoint!.txid}:${i.outpoint!.vout}",
    };
  }

  DateTime? _nemberLastCrossCheck;

  /// Asks the other public server for its tip at most every 10 minutes.
  /// Never fails the refresh: if the other server cannot be reached the
  /// result is "unknown".
  Future<void> _nemberMaybeCrossCheck() async {
    final now = DateTime.now();
    if (_nemberLastCrossCheck != null &&
        now.difference(_nemberLastCrossCheck!) < const Duration(minutes: 10)) {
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
    await _nemberCheckTx(tx, txid, jsonUTXO["height"] as int?);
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
    final utxo = await super.parseUTXO(jsonUTXO: jsonUTXO);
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

  @override
  Future<TxData> confirmSend({required TxData txData}) {
    _nemberCheckSendAllowed();
    return super.confirmSend(txData: txData);
  }

  @override
  int get maximumFeerate => 2500000; // 1000x default value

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

        await _nemberCheckTx(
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
        tx["height"] = allTxHashes[i]["height"];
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

  @override
  Amount roughFeeEstimate(
    int inputCount,
    int outputCount,
    BigInt feeRatePerKB,
  ) {
    return Amount(
      rawValue: BigInt.from(
        ((181 * inputCount) + (34 * outputCount) + 10) *
            (feeRatePerKB.toInt() / 1000).ceil(),
      ),
      fractionDigits: cryptoCurrency.fractionDigits,
    );
  }

  @override
  int estimateTxFee({required int vSize, required BigInt feeRatePerKB}) {
    return (feeRatePerKB * BigInt.from(vSize) ~/ BigInt.from(1000)).toInt();
  }
}
