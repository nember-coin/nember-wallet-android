// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.

import "package:flutter/material.dart";
import "package:flutter_riverpod/flutter_riverpod.dart";
import "package:flutter_test/flutter_test.dart";
import "package:stackwallet/app_config.dart";
import "package:stackwallet/widgets/loading_indicator.dart";

void main() {
  testWidgets("Nember shows its coin and a spinner while loading", (
    tester,
  ) async {
    expect(AppConfig.isNember, isTrue);
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: Scaffold(body: LoadingIndicator(width: 80, height: 80)),
        ),
      ),
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    final image = tester.widget<Image>(find.byType(Image));
    expect(
      (image.image as AssetImage).assetName,
      "assets/images/nember_coin.png",
    );
  });
}
