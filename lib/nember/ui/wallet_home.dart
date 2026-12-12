// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.

// The Nember wallet home screen: a balance card with the B1 coin, big
// Send and Receive buttons, and a friendlier empty transaction list.
// No price, swap or buy: Nember does not talk about price.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../notifications/show_flush_bar.dart';
import '../../pages/receive_view/receive_view.dart';
import '../../pages/send_view/send_view.dart';
import '../../pages/wallet_view/sub_widgets/wallet_refresh_button.dart';
import '../../providers/wallet/wallet_balance_toggle_state_provider.dart';
import '../../services/event_bus/events/global/wallet_sync_status_changed_event.dart';
import '../../themes/stack_colors.dart';
import '../../utilities/amount/amount_formatter.dart';
import '../../utilities/assets.dart';
import '../../utilities/clipboard_interface.dart';
import '../../utilities/enums/wallet_balance_toggle_state.dart';
import '../../wallets/crypto_currency/crypto_currency.dart';
import '../../wallets/isar/providers/wallet_info_provider.dart';

// Brand colours (CLAUDE.md "Bränd").
const kNemberCoal = Color(0xFF14161A);
const kNemberSlate = Color(0xFF2A2E35);
const kNemberEmber = Color(0xFFFF6A2B);
const kNemberAmber = Color(0xFFF5A524);
const kNemberSnow = Color(0xFFF2EFEA);
const kNemberGreen = Color(0xFF5BD68A);

const kNemberCoinImage = "assets/images/nember_coin.png";

TextStyle nemberHeading({
  double size = 16,
  FontWeight weight = FontWeight.w500,
  Color color = kNemberSnow,
}) => GoogleFonts.spaceGrotesk(
  fontSize: size,
  fontWeight: weight,
  color: color,
  letterSpacing: 0.2,
);

TextStyle nemberBody({
  double size = 14,
  FontWeight weight = FontWeight.w400,
  Color color = kNemberSnow,
}) => GoogleFonts.inter(fontSize: size, fontWeight: weight, color: color);

/// "N1ab2c…8A9B": enough to recognise, short enough for the chip.
String nemberShortAddress(String address) {
  if (address.length <= 14) return address;
  return "${address.substring(0, 6)}…${address.substring(address.length - 4)}";
}

/// The big balance card on the wallet home screen.
class NemberBalanceCard extends ConsumerWidget {
  const NemberBalanceCard({
    super.key,
    required this.walletId,
    required this.initialSyncStatus,
  });

  final String walletId;
  final WalletSyncStatus initialSyncStatus;

  static const double _radius = 24;
  static const double _coinSize = 76;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final coin = ref.watch(pWalletCoin(walletId));
    final balance = ref.watch(pWalletBalance(walletId));
    final viewOnly = ref.watch(pWalletInfo(walletId)).isViewOnly;
    final address = ref.watch(pWalletReceivingAddress(walletId));

    final showAvailable =
        ref.watch(walletBalanceToggleStateProvider) ==
        WalletBalanceToggleState.available;
    final amount = showAvailable ? balance.spendable : balance.total;
    final number = ref
        .watch(pAmountFormatter(coin))
        .format(amount, withUnitName: false);

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(_radius),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [kNemberSlate, Color(0xFF1C1F24), kNemberCoal],
          stops: [0.0, 0.55, 1.0],
        ),
        border: Border.all(color: kNemberEmber.withOpacity(0.30)),
        boxShadow: [
          BoxShadow(
            color: kNemberEmber.withOpacity(0.12),
            blurRadius: 30,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(_radius),
        child: Stack(
          children: [
            const Positioned.fill(
              child: CustomPaint(
                painter: _HeatLinesPainter(
                  center: Offset(-(14 + _coinSize / 2), 14 + _coinSize / 2),
                ),
              ),
            ),
            Positioned(
              top: 14,
              right: 14,
              child: Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: kNemberEmber.withOpacity(0.45),
                      blurRadius: 34,
                      spreadRadius: 2,
                    ),
                  ],
                ),
                child: Image.asset(
                  kNemberCoinImage,
                  width: _coinSize,
                  height: _coinSize,
                  filterQuality: FilterQuality.high,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _NetworkPill(network: coin.network),
                  const SizedBox(height: 14),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      final state = ref.read(
                        walletBalanceToggleStateProvider.notifier,
                      );
                      state.state =
                          state.state == WalletBalanceToggleState.available
                          ? WalletBalanceToggleState.full
                          : WalletBalanceToggleState.available;
                    },
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          showAvailable ? "Available balance" : "Full balance",
                          style: nemberBody(
                            size: 14,
                            weight: FontWeight.w500,
                            color: kNemberSnow.withOpacity(0.72),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Icon(
                          Icons.swap_vert_rounded,
                          size: 16,
                          color: kNemberSnow.withOpacity(0.55),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        SelectableText(
                          number,
                          style: nemberHeading(
                            size: 36,
                            weight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          coin.ticker,
                          style: nemberHeading(size: 18, color: kNemberAmber),
                        ),
                      ],
                    ),
                  ),
                  if (viewOnly)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        "View only",
                        style: nemberBody(
                          size: 12,
                          color: kNemberSnow.withOpacity(0.6),
                        ),
                      ),
                    ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            Flexible(child: _AddressChip(address: address)),
                            const SizedBox(width: 8),
                            _CircleButton(
                              tooltip: "Show receive QR code",
                              onTap: () => Navigator.of(context).pushNamed(
                                ReceiveView.routeName,
                                arguments: walletId,
                              ),
                              child: SvgPicture.asset(
                                Assets.svg.qrcode,
                                width: 16,
                                height: 16,
                                color: kNemberSnow,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      WalletRefreshButton(
                        walletId: walletId,
                        initialSyncStatus: initialSyncStatus,
                        overrideIconColor: kNemberSnow,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NetworkPill extends StatelessWidget {
  const _NetworkPill({required this.network});

  final CryptoCurrencyNetwork network;

  @override
  Widget build(BuildContext context) {
    final main = network == CryptoCurrencyNetwork.main;
    final color = main ? kNemberGreen : kNemberAmber;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withOpacity(0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            main ? "NEMB Mainnet" : "NEMB Testnet",
            style: nemberBody(size: 12, weight: FontWeight.w600, color: color),
          ),
        ],
      ),
    );
  }
}

class _AddressChip extends StatelessWidget {
  const _AddressChip({required this.address});

  final String address;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: "Copy receiving address",
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: address.isEmpty
            ? null
            : () async {
                await HapticFeedback.lightImpact();
                await const ClipboardWrapper().setData(
                  ClipboardData(text: address),
                );
                if (context.mounted) {
                  await showFloatingFlushBar(
                    type: FlushBarType.info,
                    message: "Address copied",
                    iconAsset: Assets.svg.copy,
                    context: context,
                  );
                }
              },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: Colors.black.withOpacity(0.25),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: kNemberSnow.withOpacity(0.14)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  nemberShortAddress(address),
                  overflow: TextOverflow.ellipsis,
                  style: nemberBody(
                    size: 13,
                    weight: FontWeight.w500,
                    color: kNemberSnow.withOpacity(0.9),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SvgPicture.asset(
                Assets.svg.copy,
                width: 13,
                height: 13,
                color: kNemberSnow.withOpacity(0.75),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CircleButton extends StatelessWidget {
  const _CircleButton({
    required this.tooltip,
    required this.onTap,
    required this.child,
  });

  final String tooltip;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Container(
          width: 38,
          height: 38,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Colors.black.withOpacity(0.25),
            shape: BoxShape.circle,
            border: Border.all(color: kNemberSnow.withOpacity(0.14)),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Thin rings around the coin, like heat rising from a warm card, and a
/// soft ember glow behind it. [center] with a negative dx is measured from
/// the right edge.
class _HeatLinesPainter extends CustomPainter {
  const _HeatLinesPainter({required this.center});

  final Offset center;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(
      center.dx < 0 ? size.width + center.dx : center.dx,
      center.dy,
    );

    final glow = Paint()
      ..shader = RadialGradient(
        colors: [
          kNemberEmber.withOpacity(0.30),
          kNemberEmber.withOpacity(0.08),
          kNemberEmber.withOpacity(0.0),
        ],
        stops: const [0.0, 0.45, 1.0],
      ).createShader(Rect.fromCircle(center: c, radius: size.width * 0.55));
    canvas.drawCircle(c, size.width * 0.55, glow);

    final maxR = math.sqrt(size.width * size.width + size.height * size.height);
    const first = 52.0;
    const step = 11.0;
    var i = 0;
    for (var r = first; r < maxR; r += step, i++) {
      final t = (r - first) / (maxR - first);
      final opacity = (0.26 * (1 - t) * (1 - t)).clamp(0.0, 1.0);
      if (opacity < 0.01) break;
      final ring = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = i.isEven ? 0.9 : 0.5
        ..color = (i % 3 == 0 ? kNemberAmber : kNemberEmber).withOpacity(
          opacity,
        );
      canvas.drawCircle(c, r, ring);
    }
  }

  @override
  bool shouldRepaint(covariant _HeatLinesPainter old) => old.center != center;
}

/// Big Send and Receive buttons under the balance card.
class NemberActionButtons extends ConsumerWidget {
  const NemberActionButtons({super.key, required this.walletId});

  final String walletId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final coin = ref.watch(pWalletCoin(walletId));
    final viewOnly = ref.watch(pWalletInfo(walletId)).isViewOnly;
    return Row(
      children: [
        if (!viewOnly) ...[
          Expanded(
            child: _ActionTile(
              label: "Send",
              icon: Assets.svg.arrowUpRight,
              onTap: () => Navigator.of(context).pushNamed(
                SendView.routeName,
                arguments: (walletId: walletId, coin: coin),
              ),
            ),
          ),
          const SizedBox(width: 12),
        ],
        Expanded(
          child: _ActionTile(
            label: "Receive",
            icon: Assets.svg.arrowDownLeft,
            onTap: () =>
                Navigator.of(context)
                    .pushNamed(ReceiveView.routeName, arguments: walletId),
          ),
        ),
      ],
    );
  }
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.label,
    required this.icon,
    required this.onTap,
  });

  final String label;
  final String icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<StackColors>()!;
    return Material(
      color: colors.popupBG,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Container(
          height: 64,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: kNemberEmber.withOpacity(0.18)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 32,
                height: 32,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: kNemberEmber.withOpacity(0.14),
                  shape: BoxShape.circle,
                ),
                child: SvgPicture.asset(
                  icon,
                  width: 13,
                  height: 13,
                  color: kNemberEmber,
                ),
              ),
              const SizedBox(width: 12),
              Text(
                label,
                style: nemberHeading(size: 17, color: colors.textDark),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Icon for the floating bottom bar, in the same style as upstream's.
class NemberNavIcon extends StatelessWidget {
  const NemberNavIcon({super.key, required this.asset});

  final String asset;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<StackColors>()!;
    return Container(
      decoration: BoxDecoration(
        color: colors.bottomNavIconIcon.withOpacity(0.4),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Padding(
        padding: const EdgeInsets.all(6.0),
        child: SvgPicture.asset(
          asset,
          width: 12,
          height: 12,
          color: colors.bottomNavIconIcon,
        ),
      ),
    );
  }
}

/// Shown when the wallet has no transactions yet.
class NemberNoTransactions extends StatelessWidget {
  const NemberNoTransactions({super.key, this.walletId});

  /// When given, a "Receive NEMB" button is shown.
  final String? walletId;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<StackColors>()!;
    return SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 96),
        child: Column(
          children: [
            Container(
              width: 76,
              height: 76,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: kNemberEmber.withOpacity(0.10),
                border: Border.all(color: kNemberEmber.withOpacity(0.25)),
              ),
              child: const Icon(
                Icons.receipt_long_rounded,
                size: 34,
                color: kNemberEmber,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              "No transactions yet",
              textAlign: TextAlign.center,
              style: nemberHeading(
                size: 19,
                weight: FontWeight.w700,
                color: colors.textDark,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              "Your history will appear here once you receive or send NEMB.",
              textAlign: TextAlign.center,
              style: nemberBody(size: 13, color: colors.textSubtitle1),
            ),
            if (walletId != null) ...[
              const SizedBox(height: 18),
              TextButton(
                style: TextButton.styleFrom(
                  backgroundColor: kNemberEmber,
                  foregroundColor: kNemberCoal,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: () =>
                    Navigator.of(context)
                        .pushNamed(ReceiveView.routeName, arguments: walletId),
                child: Text(
                  "Receive NEMB",
                  style: nemberHeading(
                    size: 15,
                    weight: FontWeight.w700,
                    color: kNemberCoal,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
