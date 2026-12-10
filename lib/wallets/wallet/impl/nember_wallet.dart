// Copyright (c) 2026 Nember developers
// Based on dogecoin_wallet.dart from Stack Wallet (GPL-3.0).

import 'package:electrum_adapter/electrum_adapter.dart';
import 'package:isar_community/isar.dart';

import '../../../nember/chain_verifier.dart';
import '../../../nember/header_proofs.dart';
import '../../../nember/server_cross_check.dart';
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
  );

  bool get _nemberProofsOn =>
      cryptoCurrency.network == CryptoCurrencyNetwork.main;

  Future<dynamic> _nemberRequest(String method, [dynamic params]) =>
      electrumXClient.request(
        command: method,
        args: (params as List<dynamic>?) ?? const [],
      );

  Future<void> _nemberCheckTx(
    Map<String, dynamic> tx,
    String txid,
    int? height,
  ) async {
    nemberCheckVerboseTx(tx, txid);
    if (_nemberProofsOn && height != null && height > 0) {
      if (height > _chainVerifier.verifiedHeight) {
        await _chainVerifier.syncTo(_nemberRequest, height);
      }
      await _chainVerifier.proveTransaction(_nemberRequest, txid, height);
    }
  }

  @override
  Future<void> updateChainHeight() async {
    final height = await fetchChainHeight();
    if (_nemberProofsOn) {
      await _chainVerifier.syncTo(_nemberRequest, height);
      await _nemberMaybeCrossCheck();
    }
    await info.updateCachedChainHeight(newHeight: height, isar: mainDB.isar);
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
      other = await ElectrumClient.connect(
        host: nemberOtherServer(electrumXClient.host),
        port: 50002,
        acceptUnverified: false,
        connectionTimeout: const Duration(seconds: 10),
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
    final value = jsonUTXO["value"];
    if (value is! int ||
        nemberOutputSats(tx, jsonUTXO["tx_pos"] as int) != BigInt.from(value)) {
      throw NemberProofException("unspent output value differs");
    }
    return super.parseUTXO(jsonUTXO: jsonUTXO);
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

    // Only parse new txs (not in db yet).
    final List<Map<String, dynamic>> allTransactions = [];
    for (final txHash in allTxHashes) {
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

        // Only tx to list once.
        if (allTransactions.indexWhere(
              (e) => e["txid"] == tx["txid"] as String,
            ) ==
            -1) {
          tx["height"] = txHash["height"];
          allTransactions.add(tx);
        }
      }
    }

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

          final inputTx = await electrumXCachedClient.getTransaction(
            txHash: txid,
            cryptoCurrency: cryptoCurrency,
          );
          // The value spent comes from here, so it must match the raw bytes.
          nemberCheckVerboseTx(inputTx, txid);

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
