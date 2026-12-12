// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.

import 'package:coinlib_flutter/coinlib_flutter.dart' as coinlib;

import '../../../models/isar/models/blockchain_data/address.dart';
import '../../../models/node_model.dart';
import '../../../utilities/amount/amount.dart';
import '../../../utilities/default_nodes.dart';
import '../../../utilities/enums/derive_path_type_enum.dart';
import '../crypto_currency.dart';
import '../interfaces/electrumx_currency_interface.dart';
import '../intermediate/bip39_hd_currency.dart';

/// Nember (NEMB): a Ravencoin-based, GPU-mined proof-of-work coin.
///
/// Legacy P2PKH addresses only, BIP44 path m/44'/1036'/account'/chain/index
/// (SLIP-0044 coin type 1036), the same derivation Nember Core uses, so the
/// same 12 words give the same addresses in both wallets.
class Nember extends Bip39HDCurrency with ElectrumXCurrencyInterface {
  Nember(super.network) {
    _idMain = "nember";
    _uriScheme = "nember";
    switch (network) {
      case CryptoCurrencyNetwork.main:
        _id = _idMain;
        _name = "Nember";
        _ticker = "NEMB";
      case CryptoCurrencyNetwork.test:
        _id = "nemberTestNet";
        _name = "tNember";
        _ticker = "tNEMB";
      default:
        throw Exception("Unsupported network: $network");
    }
  }

  late final String _id;
  @override
  String get identifier => _id;

  late final String _idMain;
  @override
  String get mainNetId => _idMain;

  late final String _name;
  @override
  String get prettyName => _name;

  late final String _uriScheme;
  @override
  String get uriScheme => _uriScheme;

  late final String _ticker;
  @override
  String get ticker => _ticker;

  // No Tor in the first release.
  @override
  bool get torSupport => false;

  @override
  List<DerivePathType> get supportedDerivationPathTypes => [
    DerivePathType.bip44,
  ];

  @override
  String constructDerivePath({
    required DerivePathType derivePathType,
    int account = 0,
    required int chain,
    required int index,
  }) {
    String coinType;

    switch (networkParams.wifPrefix) {
      case 0x96: // nember mainnet wif
        coinType = "1036"; // SLIP-0044, same as Nember Core
        break;
      case 0xc1: // nember testnet wif
        coinType = "1"; // testnet, same as Nember Core
        break;
      default:
        throw Exception("Invalid Nember network wif used!");
    }

    int purpose;
    switch (derivePathType) {
      case DerivePathType.bip44:
        purpose = 44;
        break;

      default:
        throw Exception("DerivePathType $derivePathType not supported");
    }

    return "m/$purpose'/$coinType'/$account'/$chain/$index";
  }

  // Bitcoin Core dust threshold for a P2PKH output at the node's
  // dust relay fee of 3000 favils/kB.
  @override
  Amount get dustLimit =>
      Amount(rawValue: BigInt.from(546), fractionDigits: fractionDigits);

  @override
  String get genesisHash {
    switch (network) {
      case CryptoCurrencyNetwork.main:
        return "00000010b16f7627ed7a7f1459fbffb84426f4aa49f04950940e400309fa2aa1";
      case CryptoCurrencyNetwork.test:
        return "00000074ff21c81acbf69c542b1c7168c983973c9c540d1d65582ce431345772";
      default:
        throw Exception("Unsupported network: $network");
    }
  }

  @override
  ({coinlib.Address address, AddressType addressType}) getAddressForPublicKey({
    required coinlib.ECPublicKey publicKey,
    required DerivePathType derivePathType,
  }) {
    switch (derivePathType) {
      case DerivePathType.bip44:
        final addr = coinlib.P2PKHAddress.fromPublicKey(
          publicKey,
          version: networkParams.p2pkhPrefix,
        );

        return (address: addr, addressType: AddressType.p2pkh);

      default:
        throw Exception("DerivePathType $derivePathType not supported");
    }
  }

  @override
  int get minConfirms => 1;

  // Consensus: coinbase outputs can be spent only after 100 blocks.
  @override
  int get minCoinbaseConfirms => 100;

  @override
  coinlib.Network get networkParams {
    switch (network) {
      case CryptoCurrencyNetwork.main:
        return coinlib.Network(
          wifPrefix: 0x96,
          p2pkhPrefix: 0x35,
          p2shPrefix: 0x5c,
          privHDPrefix: 0x0488ade4,
          pubHDPrefix: 0x0488b21e,
          bech32Hrp: "nemb", // unused: Nember has no segwit addresses
          messagePrefix: '\x17Nember Signed Message:\n',
          minFee: BigInt.from(1), // Not used in stack wallet currently
          minOutput: dustLimit.raw, // Not used in stack wallet currently
          feePerKb: BigInt.from(1), // Not used in stack wallet currently
        );
      case CryptoCurrencyNetwork.test:
        return coinlib.Network(
          wifPrefix: 0xc1,
          p2pkhPrefix: 0x41,
          p2shPrefix: 0x7f,
          privHDPrefix: 0x04358394,
          pubHDPrefix: 0x043587cf,
          bech32Hrp: "tnemb", // unused: Nember has no segwit addresses
          messagePrefix: '\x17Nember Signed Message:\n',
          minFee: BigInt.from(1), // Not used in stack wallet currently
          minOutput: dustLimit.raw, // Not used in stack wallet currently
          feePerKb: BigInt.from(1), // Not used in stack wallet currently
        );
      default:
        throw Exception("Unsupported network: $network");
    }
  }

  @override
  bool validateAddress(String address) {
    try {
      // Base58 P2PKH and P2SH only: Nember has no segwit addresses.
      final a = coinlib.Address.fromString(address, networkParams);
      return a is coinlib.P2PKHAddress || a is coinlib.P2SHAddress;
    } catch (_) {
      return false;
    }
  }

  @override
  NodeModel defaultNode({required bool isPrimary}) {
    switch (network) {
      case CryptoCurrencyNetwork.main:
        return NodeModel(
          host: "electrum.nember.org",
          port: 50002,
          name: DefaultNodes.defaultName,
          id: DefaultNodes.buildId(this),
          useSSL: true,
          enabled: true,
          coinName: identifier,
          isFailover: true,
          isDown: false,
          torEnabled: false,
          clearnetEnabled: true,
          isPrimary: isPrimary,
        );

      case CryptoCurrencyNetwork.test:
        // Development builds only: a local test server on the developer's
        // machine, reached from the emulator. Plain TCP: the local server has
        // no certificate, and test coins have no value.
        return NodeModel(
          host: "10.0.2.2", // the emulator's address for the host machine
          port: 51001,
          name: DefaultNodes.defaultName,
          id: DefaultNodes.buildId(this),
          useSSL: false,
          enabled: true,
          coinName: identifier,
          isFailover: true,
          isDown: false,
          torEnabled: false,
          clearnetEnabled: true,
          isPrimary: isPrimary,
        );

      default:
        throw UnimplementedError();
    }
  }

  @override
  int get defaultSeedPhraseLength => 12;

  @override
  int get fractionDigits => 8;

  // Nember never offers buying, selling or prices.
  @override
  bool get hasBuySupport => false;

  @override
  bool get hasMnemonicPassphraseSupport => true;

  @override
  List<int> get possibleMnemonicLengths => [defaultSeedPhraseLength, 24];

  @override
  AddressType get defaultAddressType => defaultDerivePathType.getAddressType();

  @override
  BigInt get satsPerCoin => BigInt.from(100000000);

  @override
  int get targetBlockTimeSeconds => 60;

  @override
  DerivePathType get defaultDerivePathType => DerivePathType.bip44;

  @override
  Uri defaultBlockExplorer(String txid) {
    switch (network) {
      case CryptoCurrencyNetwork.main:
        return Uri.parse("https://explorer.nember.org/tx/$txid");
      default:
        throw Exception(
          "Unsupported network for defaultBlockExplorer(): $network",
        );
    }
  }

  @override
  int get transactionVersion => 1;

  // The node's minimum relay fee: 0.01 NEMB per kB (1 000 000 favils/kB).
  @override
  BigInt get defaultFeeRate => BigInt.from(1000000);
}
