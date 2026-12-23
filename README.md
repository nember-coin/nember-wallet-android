# Nember Wallet (Android)

A light wallet for **Nember (NEMB)**, the GPU-mineable proof-of-work coin
built for the graphics cards people almost threw away.
*Old cards. Warm homes. Nothing wasted.*

> **Write your 12 words on paper and keep them offline.** Anyone who has them
> can spend your coins. Nobody from Nember will ever ask for your 12 words.

> **Official releases** are only on this repository's
> [Releases](https://github.com/nember-coin/nember-wallet-android/releases)
> page, with a signed SHA-256 list. The signing certificate fingerprint is on
> [nember.org](https://nember.org/docs/android-wallet/#check-the-signature).
> We are not on Google Play: any Nember app there is fake.

This is a fork of [Stack Wallet](https://github.com/cypherstack/stack_wallet)
by Cypher Stack, based on release `build_325`. It is **not affiliated with
or endorsed by Cypher Stack**. The upstream code is on the `upstream`
branch; Nember work is on `nember`. The original README is in
[`docs/README.stack_wallet.md`](docs/README.stack_wallet.md).

## What it does

- One coin only: NEMB. BIP39 12 words (optional passphrase), BIP44 path
  `m/44'/1036'/0'` (SLIP-0044 coin type 1036). The same words give the same
  addresses in Nember Core.
- Talks to the public Electrum servers `electrum.nember.org` and
  `electrum2.nember.org` (port 50002, TLS). You can add your own server.
- Coinbase outputs are spendable only after 100 confirmations, like on the
  node. The fee is never below the server's relay fee.

## The server is not trusted

- Every block header is checked: chain links, EmberPow hash, difficulty
  (DGW) and time rules, from a checkpoint.
- Every transaction is proved with a merkle proof against a checked header,
  and its amounts and addresses are read from the raw bytes, not from the
  server's JSON.
- The two public servers are compared; if they disagree, sending stops.
- A server on another chain (wrong genesis) is refused.
- TLS public key pinning for the official servers, with an offline spare key.
- Server text is shown only as short plain text, never as links or markup.

## Phone protections

- Screenshots are blocked by default; there is no copy button for the
  12 words; copied addresses are cleared from the clipboard after 60 s.
- Taps are ignored when another app draws over the confirm button.
- App data is excluded from Android cloud backup and device transfer.

## Turned off

Swap, buy, gift cards, price feeds, theme downloads, Tor and every other
third-party call are off in the Nember build. The wallet shows no price.

## Building

Builds use the upstream Docker image (see [`Dockerfile`](Dockerfile) and
[`docs/building.md`](docs/building.md)). Inside it:

```sh
cd scripts
./build_app.sh -v 0.0.1 -b 1 -p android -a nember -d -s
./prebuild.sh
cd ..
flutter pub get
flutter build apk --release
```

Tests: `flutter test test/wallets/nember_test.dart test/nember`.

GitHub Actions are turned off for this repository; builds and tests run on
the maintainer's computer.

## Security

Please report security problems privately through GitHub's
*Report a vulnerability* (Security tab), not in public issues. See
[`SECURITY.md`](SECURITY.md).

## License

GPL-3.0, see [`LICENSE`](LICENSE).
Copyright (c) Cypher Stack and the Stack Wallet contributors.
Copyright (c) 2026 Nember developers.
