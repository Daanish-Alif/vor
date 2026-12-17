"""Render PNG assets for the GitHub README in the VÖR website design.

Fonts: Oxanium and Jura (SIL Open Font License), from github.com/google/fonts.
Expected at ~/.cache/vor/fonts/Oxanium.ttf and ~/.cache/vor/fonts/Jura.ttf.

Run from the repository root:
    python3 tools/readme_art.py
"""

import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

REPO_ROOT = Path(__file__).resolve().parent.parent
FONT_DIR = Path.home() / ".cache" / "vor" / "fonts"
OXANIUM_PATH = FONT_DIR / "Oxanium.ttf"
JURA_PATH = FONT_DIR / "Jura.ttf"

BG = "#0B111B"
PANEL = "#111B2B"
PANEL_BORDER = "#303C4E"
TEXT_PRIMARY = "#EFF3FA"
TEXT_SECONDARY = "#9BAAC0"
LABEL_MUTED = "#91ADDC"
ACCENT = "#4D88FF"


def load_font(path: Path, size: int, weight: int | None = None) -> ImageFont.FreeTypeFont:
    """Load a TTF font and optionally set a variable-font weight axis."""
    font = ImageFont.truetype(str(path), size)
    if weight is not None:
        try:
            font.set_variation_by_axes([weight])
        except Exception:
            pass
    return font


def draw_spaced_text(
    draw: ImageDraw.ImageDraw,
    xy: tuple[int, int],
    text: str,
    font: ImageFont.FreeTypeFont,
    fill: str,
    spacing: int,
) -> int:
    """Draw text character-by-character with extra letter spacing.

    Returns the x-coordinate just past the last character.
    """
    x, y = xy
    for ch in text:
        draw.text((x, y), ch, font=font, fill=fill)
        bbox = font.getbbox(ch)
        x += bbox[2] - bbox[0] + spacing
    return x - spacing  # remove trailing spacing


def render_banner(output_path: Path) -> None:
    """Render the README banner."""
    left_pad = 96

    # --- Top label line ---
    font_label = load_font(OXANIUM_PATH, 26, weight=600)
    label_y = 60
    label_bbox = font_label.getbbox("OPEN SOURCE · ALPHA v0.1.0-alpha.3")
    label_bottom = label_y + label_bbox[3]

    # --- Wordmark "VÖR" ---
    font_wordmark = load_font(OXANIUM_PATH, 210, weight=700)
    wordmark = "VÖR"
    wm_bbox = font_wordmark.getbbox(wordmark)
    wm_draw_y = 128 - wm_bbox[1]  # top of bbox (including umlaut dots) at y=128
    wm_right = left_pad + wm_bbox[2]
    wm_bottom = wm_draw_y + wm_bbox[3]  # baseline (bottom of glyphs)

    # --- Tagline ---
    font_tagline = load_font(JURA_PATH, 44, weight=500)
    tagline_y = wm_bottom + 56
    tagline_bbox = font_tagline.getbbox("Computation optimized for maximum fidelity.")
    tagline_bottom = tagline_y + tagline_bbox[3]

    # --- Feature line ---
    font_feature = load_font(JURA_PATH, 26, weight=500)
    feature_y = tagline_y + 64
    feature_text = "High-fidelity local LLM inference · exact weights · up to 1M context · NVIDIA GPU"
    feature_bbox = font_feature.getbbox(feature_text)
    feature_bottom = feature_y + feature_bbox[3]

    # --- Compute image height ---
    img_height = feature_bottom + 64

    # --- Right side: expert placement panel ---
    bar_h = 92
    bar_gap = 18
    bar_radius = 4
    num_bars = 3
    bar_pad_left = 16

    font_bar_label = load_font(OXANIUM_PATH, 20)
    panel_title = "EXPERT PLACEMENT · RANKED BY MEASURED ROUTING"

    font_bar_title = load_font(OXANIUM_PATH, 24, weight=700)
    font_bar_sub = load_font(JURA_PATH, 20, weight=500)
    font_footnote = load_font(JURA_PATH, 18)

    bar_data = [
        (ACCENT, "GPU VRAM", "most-routed experts + the live 32K-token window", TEXT_PRIMARY),
        ("#2D5BB8", "SYSTEM RAM", "next by rank, computed in place on the CPU", TEXT_PRIMARY),
        ("#172438", "NVMe SSD", "the rare tail, read only when the router picks it", TEXT_SECONDARY),
    ]

    footnote_text = "Two rankings: general use picks the GPU set, coding orders RAM and SSD."

    # Measure panel width from longest text + 32 px padding
    panel_title_w = font_bar_label.getlength(panel_title) + (len(panel_title) - 1) * 3
    bar_text_w = max(
        font_bar_title.getlength(title)
        for _, title, _, _ in bar_data
    )
    bar_sub_w = max(
        font_bar_sub.getlength(sub)
        for _, _, sub, _ in bar_data
    )
    footnote_w = font_footnote.getlength(footnote_text)
    bar_w = int(max(panel_title_w, bar_text_w + 32, bar_sub_w + 32, footnote_w))

    # Layout: left column at x=96; panel left = max(1132, widest left text + 48);
    # image width = panel left + panel width + 96
    left_max_right = max(wm_right, left_pad + font_tagline.getlength("Computation optimized for maximum fidelity."), left_pad + font_feature.getlength(feature_text))
    bar_x = max(1132, int(left_max_right) + 48)
    img_width = bar_x + bar_w + 96

    # Vertical layout: title + 24px gap + bars + 14px + footnote
    title_h = 20
    total_panel_h = title_h + 24 + num_bars * bar_h + (num_bars - 1) * bar_gap + 14 + 18
    panel_top = (img_height - total_panel_h) // 2
    bars_top = panel_top + title_h + 24

    # --- Create image and draw ---
    img = Image.new("RGB", (img_width, img_height), BG)
    draw = ImageDraw.Draw(img)

    # Top label line
    draw_spaced_text(
        draw,
        (left_pad, label_y),
        "OPEN SOURCE · ALPHA v0.1.0-alpha.3",
        font_label,
        LABEL_MUTED,
        spacing=6,
    )

    # Wordmark
    draw.text((left_pad, wm_draw_y), wordmark, font=font_wordmark, fill=TEXT_PRIMARY)

    # Accent square: 40×40, bottom aligned with wordmark baseline, 14 px gap
    sq_x = wm_right + 14
    sq_y = wm_bottom - 40
    draw.rectangle([sq_x, sq_y, sq_x + 40, sq_y + 40], fill=ACCENT)

    # Tagline
    draw.text(
        (left_pad, tagline_y),
        "Computation optimized for maximum fidelity.",
        font=font_tagline,
        fill=ACCENT,
    )

    # Feature line
    draw.text(
        (left_pad, feature_y),
        feature_text,
        font=font_feature,
        fill=TEXT_SECONDARY,
    )

    # Expert placement label
    draw_spaced_text(
        draw,
        (bar_x, panel_top),
        panel_title,
        font_bar_label,
        LABEL_MUTED,
        spacing=3,
    )

    # Expert placement bars
    for i, (fill_color, title, sub, sub_color) in enumerate(bar_data):
        by = bars_top + i * (bar_h + bar_gap)
        draw.rounded_rectangle(
            [bar_x, by, bar_x + bar_w, by + bar_h],
            radius=bar_radius,
            fill=fill_color,
            outline=PANEL_BORDER,
        )
        # Two lines vertically centred with 6 px between them
        line1_h = 24
        line2_h = 20
        total_text_h = line1_h + 6 + line2_h
        text_top = by + (bar_h - total_text_h) // 2
        draw.text(
            (bar_x + bar_pad_left, text_top),
            title,
            font=font_bar_title,
            fill=TEXT_PRIMARY,
        )
        draw.text(
            (bar_x + bar_pad_left, text_top + line1_h + 6),
            sub,
            font=font_bar_sub,
            fill=sub_color,
        )

    # Footnote
    last_bar_bottom = bars_top + num_bars * bar_h + (num_bars - 1) * bar_gap
    draw.text(
        (bar_x, last_bar_bottom + 14),
        footnote_text,
        font=font_footnote,
        fill=LABEL_MUTED,
    )

    img.save(str(output_path), optimize=True)


def render_divider(output_path: Path) -> None:
    """Render the 1600×8 README divider."""
    img = Image.new("RGBA", (1600, 8), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)

    # 2 px line vertically centred (y=3 to y=5)
    draw.rectangle([0, 3, 1600, 5], fill=PANEL_BORDER)

    # 120×8 accent segment at the left edge
    draw.rectangle([0, 0, 120, 8], fill=ACCENT)

    img.save(str(output_path), optimize=True)


def main() -> None:
    # Validate fonts
    for path, name in [(OXANIUM_PATH, "Oxanium"), (JURA_PATH, "Jura")]:
        if not path.exists():
            print(
                f"Error: {name} font not found at {path}\n"
                f"Please place {name}.ttf in {FONT_DIR}",
                file=sys.stderr,
            )
            sys.exit(1)

    assets_dir = REPO_ROOT / "docs" / "assets"
    assets_dir.mkdir(parents=True, exist_ok=True)

    banner_path = assets_dir / "readme-banner.png"
    divider_path = assets_dir / "readme-divider.png"

    render_banner(banner_path)
    render_divider(divider_path)

    for p in [banner_path, divider_path]:
        size_kb = p.stat().st_size / 1024
        print(f"{p.relative_to(REPO_ROOT)}  ({size_kb:.1f} KB)")


if __name__ == "__main__":
    main()
