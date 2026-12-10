// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.

/// Fixed texts shown by Nember Wallet. Kept in one place so they can be
/// reviewed together. No price, profit or exchange talk.
abstract final class NemberTexts {
  static const risk =
      "Experimental software. Nember is new, and any coin it produces may "
      "be worth nothing.";

  static const privacy =
      "The Nember servers see your addresses and your IP address. "
      "They cannot spend your coins.";

  static const seedWarning =
      "Nobody from Nember will ever ask for your 12 words. "
      "Anyone who asks is trying to steal your coins.";

  static const seedOnPaper =
      "Write the words on paper and keep them safe. If you lose them, "
      "nobody can bring your coins back.";

  static const serversDisagree =
      "The two Nember servers show different chains. Sending is paused "
      "until they agree. Check the Nember Discord #announcements.";

  static const rootedPhone =
      "This phone looks rooted or modified. Other apps may be able to read "
      "this wallet. Keep only small amounts here.";

  static const checkAddress =
      "Check the whole address, not only the start and end. Malware can "
      "swap a copied address for a similar one.";

  static const fork =
      "Nember Wallet is a fork of Stack Wallet by Cypher Stack, licensed "
      "under GPL-3.0. It is not affiliated with Cypher Stack.";

  static const website = "https://nember.org";
  static const source = "https://github.com/nember-coin";
  static const discord = "https://discord.gg/vwwNrSMNVs";
  static const upstream = "https://github.com/cypherstack/stack_wallet";
  static const license = "https://www.gnu.org/licenses/gpl-3.0.html";
}
