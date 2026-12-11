#!/usr/bin/env python3
# Copyright (c) 2026 Nember developers
# Licensed under GPL-3.0, like the rest of this fork of Stack Wallet.
#
# Builds the Nember theme (asset_sources/default_themes/nember/light.zip)
# from the upstream dark theme: Nember colours, the Nember coin as coin icon
# and app mark. The theme keeps the id "light" because the app installs that
# slot when theme selection is off; it is a dark theme.
#
# The balance card uses a dark card image (charcoal with an ember glow
# and faint fins, like the coin) instead of a flat colour; its source is
# asset_sources/other/wallet_card/nember/card.svg.
#
# Usage: python3 tool/nember_theme.py <coin-svg> <card-png> <out-zip>

import json
import sys
import zipfile

SRC = "asset_sources/default_themes/stack_wallet/dark.zip"

# Nember brand colours.
CHARCOAL = "0xFF14161A"
SLATE = "0xFF2A2E35"
SLATE_LIGHT = "0xFF343940"
PANEL = "0xFF22262D"
EMBER = "0xFFFF6A2B"
EMBER_DIM = "0xFF7A3A20"
EMBER_DARK = "0xFF5A3020"
AMBER = "0xFFF5A524"
SNOW = "0xFFF2EFEA"
FROST = "0xFF8FB8D8"

# Upstream value -> Nember value, applied to every colour.
SWAP = {
    "0xFF4C86E9": EMBER,  # accent blue
    "0xFF38517C": EMBER_DIM,
    "0xFF314265": EMBER_DARK,
    "0xFFC1D9FF": "0xFF5A4A40",
    "0xFFC9DDFF": "0xFFFFD2B8",
    "0xFFADC7EC": "0xFF8A5A40",
    "0xFF2A2D34": CHARCOAL,
    "0xFF111215": "0xFF0C0D10",
    "0xFF3E4148": SLATE,
    "0xFF444E5C": SLATE,
    "0xFF484B51": SLATE,
    "0xFF444953": SLATE,
    "0xFF4C5360": SLATE_LIGHT,
    "0xFF333942": PANEL,
    "0xFF3B3F46": "0xFF24282E",
    "0xFFF7D65D": AMBER,
    "0xFFF3F3F3": SNOW,
}

# Text on the ember buttons is dark for contrast.
DARK_ON_EMBER = [
    "button_text_primary",
    "numpad_text_default",
    "step_indicator_icon_text",
    "step_indicator_icon_number",
    "checkbox_icon_checked",
]


def main(coin_svg: str, card_png: str, out: str) -> None:
    src = zipfile.ZipFile(SRC)
    theme = json.loads(src.read("theme.json"))
    theme["name"] = "Nember"
    theme["id"] = "light"
    theme["brightness"] = "dark"

    colors = theme["colors"]
    for k, v in list(colors.items()):
        if isinstance(v, str):
            colors[k] = SWAP.get(v.upper().replace("0X", "0x"), v)
    for k in DARK_ON_EMBER:
        colors[k] = CHARCOAL
    colors["button_text_borderless"] = EMBER
    colors["custom_text_button_enabled_text"] = FROST
    colors["accent_color_orange"] = EMBER
    colors["warning_foreground"] = AMBER
    colors["warning_background"] = "0xFF33261A"
    # Balance card: light text on the dark card image; the coin colour is
    # only the fallback under it, so keep it dark too.
    colors["coin"] = {"nember": SLATE}
    colors["text_favorite"] = SNOW
    # Disabled primary buttons read as inactive, not as washed-out ember.
    colors["button_back_primary_disabled"] = SLATE
    colors["button_back_border_disabled"] = SLATE
    colors["button_text_primary_disabled"] = "0xFF6E6D6B"
    colors["button_text_disabled"] = "0xFF6E6D6B"
    # Quieter surfaces, one step apart.
    colors["popup_bg"] = "0xFF21242A"
    colors["text_field_default_bg"] = "0xFF1F2227"
    colors["text_field_active_bg"] = SLATE
    colors["bottom_nav_back"] = "0xFF1B1E23"

    coin = "svg/coin_icons/nember.svg"
    card = "png/cards/nember.png"
    assets = theme["assets"]
    for key in ("stack", "stack_icon", "coin_placeholder"):
        assets[key] = coin
    assets["coins"] = {
        "icons": {"nember": coin},
        "images": {"nember": coin},
        "secondaries": {"nember": coin},
        "cards": {"nember": card},
    }
    # Drop upstream per-coin keys (old theme format).
    for k in list(assets):
        if k.endswith("_image") or k.endswith("_image_secondary"):
            del assets[k]
        elif isinstance(assets[k], str) and "coin_icons/" in assets[k] and k != "coin_placeholder" and k not in ("stack", "stack_icon"):
            del assets[k]

    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        for name in src.namelist():
            if name == "theme.json" or "/coin_icons/" in name:
                continue
            if name in ("assets/svg/stack.svg", "assets/svg/stack-icon1.svg"):
                continue
            z.writestr(src.getinfo(name), src.read(name))
        z.write(coin_svg, "assets/" + coin)
        z.write(card_png, "assets/" + card)
        z.writestr("theme.json", json.dumps(theme, indent=1))


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2], sys.argv[3])
