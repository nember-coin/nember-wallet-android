// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.

import 'package:flutter_test/flutter_test.dart';
import 'package:stackwallet/nember/ui/wallet_home.dart';

void main() {
  test('short address keeps the start and the last four characters', () {
    expect(
      nemberShortAddress('NQ1abcdefghijklmnopqrstuvwxyz8A9B'),
      'NQ1abc…8A9B',
    );
  });

  test('short addresses are shown whole', () {
    expect(nemberShortAddress(''), '');
    expect(nemberShortAddress('N1234567890ab'), 'N1234567890ab');
  });
}
