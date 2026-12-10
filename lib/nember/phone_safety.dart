// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.
//
// Phone-side protections of Nember Wallet.

import 'dart:io';

import 'package:flutter/services.dart';

/// The 12 words are never put on the clipboard: other apps can read it,
/// and clipboard history and sync keep it. Write the words on paper.
const bool kNemberAllowSeedCopy = false;

/// Anything the app copies (addresses, txids) is removed from the
/// clipboard after this time, if it is still there.
const Duration kNemberClipboardClearAfter = Duration(seconds: 60);

const _channel = MethodChannel("org.nember.wallet/clipboard");

/// A hint that the phone is rooted, for a warning only: the app still
/// works. False when unknown.
Future<bool> nemberLooksRooted() async {
  if (!Platform.isAndroid) return false;
  try {
    return await _channel.invokeMethod<bool>("looksRooted") ?? false;
  } catch (_) {
    return false;
  }
}
