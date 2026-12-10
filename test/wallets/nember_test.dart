// Copyright (c) 2026 Nember developers
//
// The same 12 words must give the same addresses here as in Nember Core.
// The expected addresses were made by Nember Core v4.8.4 (nemberd
// -mnemonic=... [-mnemonicpassphrase=TREZOR], getnewaddress x5 and
// getrawchangeaddress x5) from the public BIP39 test words below.
// Never send coins to these addresses: anyone can spend from them.

import "package:bip39/bip39.dart" as bip39;
import "package:coinlib_flutter/coinlib_flutter.dart" as coinlib;
import "package:flutter_test/flutter_test.dart";
import "package:stackwallet/models/isar/models/blockchain_data/address.dart";
import "package:stackwallet/utilities/enums/derive_path_type_enum.dart";
import "package:stackwallet/wallets/crypto_currency/crypto_currency.dart";

const _words =
    "abandon abandon abandon abandon abandon abandon "
    "abandon abandon abandon abandon abandon about";

const _coreNoPassphrase = (
  receive: [
    "Ngq7gunV8zaeNxgjA6EH15JyN2iCWZJpNF",
    "Ne1ei3GkB3sPbXsrSFMEmU9ioJB7qEUWDZ",
    "NV2W65e4NtfqsoqU5XAVhkmuJV6nndX2w8",
    "NcTc4LrAGBq8GxHMQZPBCi3Bmb6AhXMX6y",
    "NYSxTCASomf9aQJiuo6kquote8w3wSsmu2",
  ],
  change: [
    "NZmNs6xRC46DRTXdUANKSM1y2NM4SK9QUf",
    "NYL4tqGPw4GHHYj22UFYNYQte9waDX99Sa",
    "NgAFccjyJh1x2hK61wRZgAEshZogEFZ8Nr",
    "NMAYXDazWqQcmdidQNee6XtkY4sGSm2mRB",
    "NWncNxM8W4AbzaHzE1XiArEEr8JVAafF4L",
  ],
);

const _corePassphraseTrezor = (
  receive: [
    "NY3j3nJnKtvdv7XxhULRcr4hpCdAxKP3DR",
    "NNrmWp1rhQf3zb76SCfwfhxWcWh1oDicAN",
    "NQLyjTZYqm2wUEMaRDxjjTBZ3CGrbLdbbz",
    "NY4TMBePeapg63LC4KfarT82PAUZonnu9X",
    "NaeoXRUMdRnLgQ8tvP4bEyedMgCb5E7wQs",
  ],
  change: [
    "Nee4yjchE8mZ85D1M7zMmJgXLyEn7G6aMq",
    "Nh5Jm7TFJ5j4QeSRCHjJXaG7dfaxtep9c6",
    "NdCWZBHrwp2zdZb2ZqkvBMjhft3ZZ3Ggps",
    "NS66KTz5PzFvfiiuEx8Gf7EFJ1WCdg54sL",
    "Nf2F3zznPfB6anizvgw47G8aux4nHskJGw",
  ],
);

/// Derives addresses the same way Bip39HDWallet does.
List<String> _derive(Nember coin, String passphrase, int chain) {
  final root = coinlib.HDPrivateKey.fromSeed(
    bip39.mnemonicToSeed(_words, passphrase: passphrase),
  );
  return [
    for (int i = 0; i < 5; i++)
      coin
          .getAddressForPublicKey(
            publicKey: root
                .derivePath(
                  coin.constructDerivePath(
                    derivePathType: DerivePathType.bip44,
                    chain: chain,
                    index: i,
                  ),
                )
                .publicKey,
            derivePathType: DerivePathType.bip44,
          )
          .address
          .toString(),
  ];
}

void main() {
  setUpAll(coinlib.loadCoinlib);

  final mainnet = Nember(CryptoCurrencyNetwork.main);
  final testnet = Nember(CryptoCurrencyNetwork.test);

  test("derivation path is m/44'/1036'/0'/chain/index", () {
    expect(
      mainnet.constructDerivePath(
        derivePathType: DerivePathType.bip44,
        chain: 0,
        index: 7,
      ),
      "m/44'/1036'/0'/0/7",
    );
    expect(
      testnet.constructDerivePath(
        derivePathType: DerivePathType.bip44,
        chain: 1,
        index: 0,
      ),
      "m/44'/1'/0'/1/0",
    );
  });

  test("same words give the same addresses as Nember Core", () {
    expect(_derive(mainnet, "", 0), _coreNoPassphrase.receive);
    expect(_derive(mainnet, "", 1), _coreNoPassphrase.change);
  });

  test("same words and passphrase give the same addresses as Nember Core", () {
    expect(_derive(mainnet, "TREZOR", 0), _corePassphraseTrezor.receive);
    expect(_derive(mainnet, "TREZOR", 1), _corePassphraseTrezor.change);
  });

  test("accepts Nember addresses, rejects other coins", () {
    const p2pkh = "Ngq7gunV8zaeNxgjA6EH15JyN2iCWZJpNF";
    expect(mainnet.validateAddress(p2pkh), isTrue);
    expect(mainnet.getAddressType(p2pkh), AddressType.p2pkh);

    // A P2SH ("e...") address made from version byte 92.
    final p2sh = coinlib.P2SHAddress.fromHash(
      coinlib.hexToBytes("00" * 20),
      version: mainnet.networkParams.p2shPrefix,
    ).toString();
    expect(p2sh.startsWith("e"), isTrue);
    expect(mainnet.validateAddress(p2sh), isTrue);
    expect(mainnet.getAddressType(p2sh), AddressType.p2sh);

    // Ravencoin, Bitcoin and Nember testnet addresses are not mainnet NEMB.
    expect(
      mainnet.validateAddress("RAbbmqjCCMa5ddW3ZQNXGU1bEfZcZnhDcQ"),
      isFalse,
    );
    expect(
      mainnet.validateAddress("1BvBMSEYstWetqTFn5Au4m4GFg7xJaNVN2"),
      isFalse,
    );
    expect(
      mainnet.validateAddress("bc1qc5ymmsay89r6gr4fy2kklvrkuvzyln4shdvjhf"),
      isFalse,
    );
    final testAddr = _deriveTestnetFirst(testnet);
    expect(testAddr.startsWith("T"), isTrue);
    expect(testnet.validateAddress(testAddr), isTrue);
    expect(mainnet.validateAddress(testAddr), isFalse);
  });

  test("consensus numbers", () {
    expect(mainnet.minCoinbaseConfirms, 100);
    expect(mainnet.fractionDigits, 8);
    expect(mainnet.targetBlockTimeSeconds, 60);
    expect(mainnet.dustLimit.raw, BigInt.from(546));
    // Not below the node's minimum relay fee of 0.01 NEMB/kB.
    expect(mainnet.defaultFeeRate >= BigInt.from(1000000), isTrue);
    expect(
      mainnet.genesisHash,
      "00000010b16f7627ed7a7f1459fbffb84426f4aa49f04950940e400309fa2aa1",
    );
    expect(mainnet.hasBuySupport, isFalse);
    expect(mainnet.torSupport, isFalse);
  });

  test("default server is electrum.nember.org over TLS", () {
    final node = mainnet.defaultNode(isPrimary: true);
    expect(node.host, "electrum.nember.org");
    expect(node.port, 50002);
    expect(node.useSSL, isTrue);
  });
}

String _deriveTestnetFirst(Nember testnet) {
  final root = coinlib.HDPrivateKey.fromSeed(bip39.mnemonicToSeed(_words));
  return testnet
      .getAddressForPublicKey(
        publicKey: root
            .derivePath(
              testnet.constructDerivePath(
                derivePathType: DerivePathType.bip44,
                chain: 0,
                index: 0,
              ),
            )
            .publicKey,
        derivePathType: DerivePathType.bip44,
      )
      .address
      .toString();
}
