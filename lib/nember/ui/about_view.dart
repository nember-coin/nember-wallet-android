// Copyright (c) 2026 Nember developers
// Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app_config.dart';
import '../../themes/stack_colors.dart';
import '../../utilities/git_status.dart';
import '../../utilities/text_styles.dart';
import '../../widgets/background.dart';
import '../../widgets/custom_buttons/app_bar_icon_button.dart';
import '../../widgets/custom_buttons/blue_text_button.dart';
import '../../widgets/rounded_white_container.dart';
import '../texts.dart';
import 'notices.dart';

/// About page of Nember Wallet: version, risk warning, official links and
/// the credit to the Stack Wallet authors (GPL-3.0).
class NemberAboutView extends StatelessWidget {
  const NemberAboutView({super.key});

  @override
  Widget build(BuildContext context) {
    return Background(
      child: Scaffold(
        backgroundColor: Theme.of(context).extension<StackColors>()!.background,
        appBar: AppBar(
          leading: AppBarBackButton(
            onPressed: () => Navigator.of(context).pop(),
          ),
          title: Text("About", style: STextStyles.navBarTitle(context)),
        ),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Text(
                    AppConfig.appName,
                    style: STextStyles.pageTitleH2(context),
                  ),
                ),
                const SizedBox(height: 4),
                Center(
                  child: Text(
                    AppConfig.shortDescriptionText,
                    style: STextStyles.itemSubtitle(context),
                  ),
                ),
                const SizedBox(height: 16),
                const NemberNotice(NemberTexts.risk, strong: true),
                const SizedBox(height: 12),
                FutureBuilder<PackageInfo>(
                  future: PackageInfo.fromPlatform(),
                  builder: (context, snap) {
                    final info = snap.data;
                    return _Item(
                      title: "Version",
                      value: info == null
                          ? ""
                          : "${info.version} (${info.buildNumber})",
                    );
                  },
                ),
                const SizedBox(height: 12),
                _Item(title: "Build commit", value: GitStatus.appCommitHash),
                const SizedBox(height: 12),
                const _Item(title: "Privacy", value: NemberTexts.privacy),
                const SizedBox(height: 12),
                const _Link(title: "Website", url: NemberTexts.website),
                const SizedBox(height: 12),
                const _Link(title: "Source code", url: NemberTexts.source),
                const SizedBox(height: 12),
                const _Link(title: "Community", url: NemberTexts.discord),
                const SizedBox(height: 12),
                RoundedWhiteContainer(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        "Credits and license",
                        style: STextStyles.titleBold12(context),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        NemberTexts.fork,
                        style: STextStyles.itemSubtitle(context),
                      ),
                      const SizedBox(height: 8),
                      CustomTextButton(
                        text: NemberTexts.upstream,
                        onTap: () => _open(NemberTexts.upstream),
                      ),
                      const SizedBox(height: 8),
                      CustomTextButton(
                        text: "GNU GPL-3.0",
                        onTap: () => _open(NemberTexts.license),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

void _open(String url) {
  launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
}

class _Item extends StatelessWidget {
  const _Item({required this.title, required this.value});

  final String title;
  final String value;

  @override
  Widget build(BuildContext context) {
    return RoundedWhiteContainer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: STextStyles.titleBold12(context)),
          const SizedBox(height: 4),
          SelectableText(value, style: STextStyles.itemSubtitle(context)),
        ],
      ),
    );
  }
}

class _Link extends StatelessWidget {
  const _Link({required this.title, required this.url});

  final String title;
  final String url;

  @override
  Widget build(BuildContext context) {
    return RoundedWhiteContainer(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: STextStyles.titleBold12(context)),
          const SizedBox(height: 4),
          CustomTextButton(text: url, onTap: () => _open(url)),
        ],
      ),
    );
  }
}
