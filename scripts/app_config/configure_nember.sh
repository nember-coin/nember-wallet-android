#!/usr/bin/env bash

set -x -e

# Configure files for Nember Wallet (fork of Stack Wallet, not affiliated).
# Copyright (c) 2026 Nember developers

export NEW_NAME="Nember Wallet"
export NEW_APP_ID="org.nember.wallet"
export NEW_APP_ID_CAMEL="org.nember.wallet"
export NEW_APP_ID_SNAKE="org.nember.wallet"
export NEW_BASIC_NAME="nember_wallet"

# Dart imports use package:stackwallet, so the package name stays.
NEW_PUBSPEC_NAME="stackwallet"
PUBSPEC_FILE="${APP_PROJECT_ROOT_DIR}/pubspec.yaml"

sed -i.bak \
  -e "s/name: PLACEHOLDER/name: ${NEW_PUBSPEC_NAME}/g" \
  -e "s/description: PLACEHOLDER/description: ${NEW_NAME}/g" \
  "${PUBSPEC_FILE}"
rm -f "${PUBSPEC_FILE}.bak"

# No optional native libraries: Nember needs none of them.
dart "${APP_PROJECT_ROOT_DIR}/tool/process_pubspec_deps.dart" "${PUBSPEC_FILE}"

dart "${APP_PROJECT_ROOT_DIR}/tool/gen_interfaces.dart" \
      "${APP_PROJECT_ROOT_DIR}/tool/wl_templates" \
      "${APP_PROJECT_ROOT_DIR}/lib/wl_gen/generated"

pushd "${APP_PROJECT_ROOT_DIR}"
BUILT_COMMIT_HASH=$(git log -1 --pretty=format:"%H")
popd

# The test network is only in development builds (NEMBER_TESTNET=1).
TESTNET_COIN=""
if [[ "${NEMBER_TESTNET:-0}" == "1" ]]; then
  TESTNET_COIN="  Nember(CryptoCurrencyNetwork.test),"
fi

APP_CONFIG_DART_FILE="${APP_PROJECT_ROOT_DIR}/lib/app_config.g.dart"
rm -f "$APP_CONFIG_DART_FILE"
cat << EOF2 > "$APP_CONFIG_DART_FILE"
// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'app_config.dart';

const _prefix = "Nember";
const _separator = " ";
const _suffix = "Wallet";
const _emptyWalletsMessage =
    "You do not have a wallet yet. Create a new one, or restore one with your 12 words.";
const _appDataDirName = "nemberwallet";
const _shortDescriptionText = "Old cards. Warm homes. Nothing wasted.";
const _commitHash = "$BUILT_COMMIT_HASH";

const _mwebdExeHash = "";

// No swap, buy, shops, Tor or theme downloads: the wallet only talks to
// the Nember servers.
const Set<AppFeature> _features = {};

const ({String light, String dark})? _appIconAsset = (
  light: "assets/in_app_logo_icons/nember-icon_light.svg",
  dark: "assets/in_app_logo_icons/nember-icon_dark.svg",
);

final List<CryptoCurrency> _supportedCoins = List.unmodifiable([
  Nember(CryptoCurrencyNetwork.main),
${TESTNET_COIN}
]);

final List<EthContract> _defaultEthTokens = [];

// Unused: swap is off.
final ({String from, String fromFuzzyNet, String to, String toFuzzyNet})
_swapDefaults = (
  from: "NEMB",
  fromFuzzyNet: "nemb",
  to: "NEMB",
  toFuzzyNet: "nemb",
);

EOF2
