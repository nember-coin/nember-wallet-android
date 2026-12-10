// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../themes/stack_colors.dart';
import '../../utilities/text_styles.dart';
import '../phone_safety.dart';
import '../server_cross_check.dart';
import '../texts.dart';

/// A plain warning box. Only fixed texts are shown, never server text.
class NemberNotice extends StatelessWidget {
  const NemberNotice(this.text, {super.key, this.strong = false});

  final String text;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<StackColors>()!;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: strong ? colors.warningBackground : colors.popupBG,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.warningForeground, width: 1),
      ),
      child: Text(
        text,
        style: STextStyles.label(context).copyWith(
          color: strong ? colors.warningForeground : colors.textDark,
          fontSize: 13,
        ),
      ),
    );
  }
}

/// First start: the risk warning and what the servers can see.
class NemberIntroNotice extends StatelessWidget {
  const NemberIntroNotice({super.key, required this.isDesktop});

  final bool isDesktop;

  @override
  Widget build(BuildContext context) {
    final style = STextStyles.label(context)
        .copyWith(fontSize: isDesktop ? 16 : 12);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(NemberTexts.risk, textAlign: TextAlign.center, style: style),
        const SizedBox(height: 8),
        Text(NemberTexts.privacy, textAlign: TextAlign.center, style: style),
      ],
    );
  }
}

/// Banner shown when the two servers disagree or the phone looks rooted.
/// Shows nothing when all is well.
class NemberStatusBanner extends ConsumerStatefulWidget {
  const NemberStatusBanner({super.key});

  @override
  ConsumerState<NemberStatusBanner> createState() => _NemberStatusBannerState();
}

class _NemberStatusBannerState extends ConsumerState<NemberStatusBanner> {
  bool _rooted = false;

  @override
  void initState() {
    super.initState();
    nemberLooksRooted().then((v) {
      if (mounted && v) setState(() => _rooted = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<NemberCrossCheck?>(
      valueListenable: nemberServerAgreement,
      builder: (context, agreement, _) {
        final disagree = agreement?.state == NemberServerAgreement.disagree;
        if (!disagree && !_rooted) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Column(
            children: [
              if (disagree)
                const NemberNotice(NemberTexts.serversDisagree, strong: true),
              if (disagree && _rooted) const SizedBox(height: 8),
              if (_rooted) const NemberNotice(NemberTexts.rootedPhone),
            ],
          ),
        );
      },
    );
  }
}

/// The whole recipient address, with the first and last six characters
/// highlighted, and a reminder to check all of it.
class NemberAddressText extends StatelessWidget {
  const NemberAddressText(this.address, {super.key});

  final String address;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<StackColors>()!;
    final base = STextStyles.itemSubtitle12(context)
        .copyWith(fontFamily: "monospace", fontSize: 15, height: 1.4);
    final strong = base.copyWith(
      color: colors.accentColorOrange,
      fontWeight: FontWeight.w700,
    );
    const n = 6;
    final List<TextSpan> spans;
    if (address.length <= 2 * n) {
      spans = [TextSpan(text: address, style: strong)];
    } else {
      spans = [
        TextSpan(text: address.substring(0, n), style: strong),
        TextSpan(text: address.substring(n, address.length - n), style: base),
        TextSpan(text: address.substring(address.length - n), style: strong),
      ];
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SelectableText.rich(TextSpan(children: spans)),
        const SizedBox(height: 8),
        Text(
          NemberTexts.checkAddress,
          style: STextStyles.label(context).copyWith(fontSize: 12),
        ),
      ],
    );
  }
}
