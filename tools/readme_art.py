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
    feature_bbox = font_feature.getbbox(
        "High-fidelity local LLM inference · exact weights · 256K context · one NVIDIA GPU"
    )
    feature_bottom = feature_y + feature_bbox[3]

    # --- Compute image height ---
    img_height = feature_bottom + 64

    # --- Right side: expert placement bars ---
    bar_x = 1080
    bar_w = 424
    bar_h = 64
    bar_gap = 18
    bar_radius = 4
    num_bars = 3

    total_bars_height = num_bars * bar_h + (num_bars - 1) * bar_gap
    bars_top = (img_height - total_bars_height) // 2

    # "EXPERT PLACEMENT" label above the bars
    font_bar_label = load_font(OXANIUM_PATH, 20)

    bar_data = [
        (ACCENT, "GPU VRAM · busiest experts"),
        ("#2D5BB8", "SYSTEM RAM · next in line"),
        ("#172438", "NVMe SSD · the long tail"),
    ]

    font_bar_text = load_font(JURA_PATH, 24, weight=500)

    # --- Create image and draw ---
    img = Image.new("RGB", (1600, img_height), BG)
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
        "High-fidelity local LLM inference · exact weights · 256K context · one NVIDIA GPU",
        font=font_feature,
        fill=TEXT_SECONDARY,
    )

    # Expert placement label
    draw_spaced_text(
        draw,
        (bar_x, bars_top - 24 - 20),  # 24 px above first bar, minus label height
        "EXPERT PLACEMENT",
        font_bar_label,
        LABEL_MUTED,
        spacing=4,
    )

    # Expert placement bars
    for i, (fill_color, label) in enumerate(bar_data):
        by = bars_top + i * (bar_h + bar_gap)
        # Draw rounded rectangle
        draw.rounded_rectangle(
            [bar_x, by, bar_x + bar_w, by + bar_h],
            radius=bar_radius,
            fill=fill_color,
            outline=PANEL_BORDER,
        )
        # Label inside bar
        draw.text(
            (bar_x + 20, by + (bar_h - 24) // 2),
            label,
            font=font_bar_text,
            fill=TEXT_PRIMARY,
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
