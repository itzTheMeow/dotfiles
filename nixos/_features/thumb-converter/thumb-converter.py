#!/usr/bin/env python3
"""thumb-converter - convert YouTube thumbnails into Jellyfin TV posters.

Layout ("blur-fill poster"):
  1. a blurred, darkened, saturated copy of the same image fills the canvas
  2. the sharp original sits full-width with feathered top/bottom edges
     melting into the blur
  3. a soft drop shadow separates the art card from the blur
  4. cinematic top/bottom gradients darken the text zones
  5. posters are either season posters (a single plain season line at the
     bottom, art nudged above center to make room for it) or plain posters
     with a YouTube badge in the top-left corner

Output size: same width as the (letterbox-trimmed) input, height derived
from the 2:3 Jellyfin show/season poster aspect. One output file per input,
named <stem>-out.png, written next to the input (--out overrides).

Font: THUMB2POSTER_FONT (a bold TTF path, set by the feature wrapper) wins,
then common bold sans locations, then Pillow's scalable default.

Requires: Pillow
"""

from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path

from PIL import (
    Image,
    ImageChops,
    ImageDraw,
    ImageEnhance,
    ImageFilter,
    ImageFont,
    ImageOps,
)

try:
    RES = Image.Resampling.LANCZOS
except AttributeError:  # Pillow < 9.1
    RES = Image.LANCZOS

# Jellyfin show/season poster aspect: 2:3
POSTER_ASPECT = 1.5


def lerp_stops(stops, t):
    """Piecewise-linear interpolation over (position, value) stops."""
    stops = sorted(stops)
    for (p0, v0), (p1, v1) in zip(stops, stops[1:]):
        if p0 <= t <= p1:
            return v0 + (v1 - v0) * (t - p0) / (p1 - p0)
    return stops[-1][1]


def vgrad(w, h, stops):
    """Vertical gradient mask (L mode) built from (pos, value) stops."""
    col = Image.new("L", (1, h))
    col.putdata([int(lerp_stops(stops, y / (h - 1))) for y in range(h)])
    return col.resize((w, h))


def _font(path, size):
    """Load a TTF; pin the Bold weight when the file is a variable font."""
    font = ImageFont.truetype(path, size)
    try:
        # axis order is font-specific; wght=700 (Bold) first covers Noto Sans
        font.set_variation_by_axes([700, 100])
    except Exception:
        pass  # static font (or no variation support) - use as-is
    return font


def load_font(size):
    """THUMB2POSTER_FONT first, then common bold sans paths, then the default."""
    env = os.environ.get("THUMB2POSTER_FONT")
    if env and os.path.exists(env):
        return _font(env, size)
    candidates = (
        "/run/current-system/sw/share/fonts/noto/NotoSans.ttf",
        "/usr/share/fonts/truetype/noto/NotoSans-Bold.ttf",
        "/usr/share/fonts/noto/NotoSans.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
        "/usr/share/fonts/dejavu/DejaVuSans-Bold.ttf",
        "/usr/share/fonts/TTF/DejaVuSans-Bold.ttf",
        "C:/Windows/Fonts/arialbd.ttf",
        "C:/Windows/Fonts/arial.ttf",
        "/System/Library/Fonts/Supplemental/Arial Bold.ttf",
        "/System/Library/Fonts/Supplemental/Arial.ttf",
    )
    for p in candidates:
        if os.path.exists(p):
            return _font(p, size)
    try:
        return ImageFont.load_default(size=size)  # scalable, Pillow >= 10.1
    except TypeError:
        return ImageFont.load_default()


def spaced_text(draw, cx, y, text, font, tracking=0):
    """Draw horizontally centered text with per-character tracking + drop shadow."""
    widths = [draw.textlength(c, font=font) for c in text]
    total = sum(widths) + tracking * (len(text) - 1)
    x = cx - total / 2
    for c, w in zip(text, widths):
        draw.text((x + 2, y + 3), c, font=font, fill=(0, 0, 0))
        draw.text((x, y), c, font=font, fill=(255, 255, 255))
        x += w + tracking


def crop_black_bars(img, threshold=16, min_run=4):
    """Trim letterbox bars (hqdefault.jpg has them; maxresdefault usually not)."""
    g = img.convert("L")
    w, h = g.size
    px = g.load()
    step = max(1, w // 64)

    def row_dark(y):
        return all(px[x, y] < threshold for x in range(0, w, step))

    top = 0
    while top < h // 3 and row_dark(top):
        top += 1
    bot = h
    while bot > 2 * h // 3 and row_dark(bot - 1):
        bot -= 1
    if top >= min_run or (h - bot) >= min_run:
        return img.crop((0, top, w, bot))
    return img


def draw_youtube_badge(canvas, W):
    """Classic red YouTube play badge in the top-left corner."""
    lw = max(24, int(W * 0.18))
    lh = int(lw * 0.7)
    radius = int(lh * 0.23)  # matches the real badge's corner curvature
    x0, y0 = int(W * 0.02), int(W * 0.02)  # tucked into the corner

    # soft drop shadow for separation from busy thumbnails
    shadow = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle(
        [x0 + 2, y0 + 3, x0 + lw + 2, y0 + lh + 3], radius, fill=(0, 0, 0, 120)
    )
    canvas = Image.alpha_composite(
        canvas, shadow.filter(ImageFilter.GaussianBlur(max(2, W // 300)))
    )

    badge = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    d = ImageDraw.Draw(badge)
    d.rounded_rectangle([x0, y0, x0 + lw, y0 + lh], radius, fill=(255, 0, 0, 255))
    tw, th = int(lh * 0.32), int(lh * 0.42)
    cx, cy = x0 + lw / 2 + lw * 0.02, y0 + lh / 2
    d.polygon(
        [(cx - tw / 2, cy - th / 2), (cx - tw / 2, cy + th / 2), (cx + tw / 2, cy)],
        fill=(255, 255, 255, 255),
    )
    return Image.alpha_composite(canvas, badge)


def make_poster(src, out_path, season=None, plain=False, blur_scale=0.052, feather=30):
    """Render one poster. `season` is the bottom line text; `plain` = no badge either."""
    img = ImageOps.exif_transpose(src).convert("RGB")
    img = crop_black_bars(img)
    iw, ih = img.size
    W = iw
    H = round(iw * POSTER_ASPECT)

    # 1) blurred, darkened, saturated cover background
    s = max(W / iw, H / ih) * 1.12
    bw, bh = int(iw * s), int(ih * s)
    bg = img.resize((bw, bh), RES)
    bg = bg.filter(ImageFilter.GaussianBlur(radius=W * blur_scale))
    bg = ImageEnhance.Brightness(bg).enhance(0.58)
    bg = ImageEnhance.Color(bg).enhance(1.25)
    x0, y0 = (bw - W) // 2, (bh - H) // 2
    canvas = bg.crop((x0, y0, x0 + W, y0 + H)).convert("RGBA")

    # 2) sharp artwork; full-width for landscape sources, fit-to-height for portrait
    #    season posters sit slightly above center to leave room for the text
    if ih > iw:
        sw = int(iw * (H * 0.92) / ih)
        sh = int(ih * sw / iw)
        ix, iy = (W - sw) // 2, int(H * 0.04)
    else:
        sw, sh, ix = W, int(ih * W / iw), 0
        iy = int((H - sh) * 0.44) if season else (H - sh) // 2
    art = img.resize((sw, sh), RES)
    art = ImageEnhance.Contrast(art).enhance(1.03)
    art = ImageEnhance.Color(art).enhance(1.06)

    # 3) soft drop shadow behind the art card
    shadow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rectangle(
        [ix - 10, iy + 12, ix + sw + 10, iy + sh + 20], fill=(0, 0, 0, 110)
    )
    shadow = shadow.filter(ImageFilter.GaussianBlur(30))
    canvas = Image.alpha_composite(canvas, shadow)

    # feather the top/bottom edges of the art into the blur
    # (max 1 keeps the gradient stops distinct even for --feather 0)
    feather = max(1, min(feather, sh // 4))
    mask = vgrad(sw, sh, [(0, 0), (feather / sh, 255), (1 - feather / sh, 255), (1, 0)])
    canvas.paste(art, (ix, iy), mask)

    # 4) cinematic top/bottom gradients
    top = vgrad(W, H, [(0, 130), (0.40, 0), (1, 0)])
    bot = vgrad(W, H, [(0, 0), (0.55, 0), (0.8, 90), (1, 165)])
    black = Image.new("RGBA", (W, H), (0, 0, 0, 255))
    black.putalpha(ImageChops.lighter(top, bot))
    canvas = Image.alpha_composite(canvas, black)

    # 5) season line at the bottom, or the YouTube badge for non-season posters
    #    (--plain wins: no text and no badge)
    if plain:
        pass
    elif season:
        size = int(H * 0.045)
        draw = ImageDraw.Draw(canvas)
        spaced_text(
            draw,
            W / 2,
            H - int(H * 0.1) - size,
            season,
            load_font(size),
            tracking=int(size * 0.08),
        )
    else:
        canvas = draw_youtube_badge(canvas, W)

    canvas.convert("RGB").save(out_path)


def collect_inputs(paths):
    files = []
    for p in map(Path, paths):
        if p.is_dir():
            files += sorted(
                q
                for q in p.iterdir()
                if q.suffix.lower() in (".jpg", ".jpeg", ".png", ".webp")
                # never reprocess our own outputs (e.g. when --out is also an input)
                and not q.name.endswith("-out.png")
            )
        elif p.is_file():
            files.append(p)
        else:
            print(f"skip: {p} (not found)")
    return files


def main(argv=None):
    ap = argparse.ArgumentParser(
        description="Convert YouTube thumbnails into Jellyfin TV posters (2:3, blur-fill).",
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    ap.add_argument("inputs", nargs="+", help="image files and/or directories")
    ap.add_argument("--out", help="output directory (default: alongside each input)")
    ap.add_argument(
        "--season", help="single season line at the bottom, e.g. 'season 1'"
    )
    ap.add_argument(
        "--plain", action="store_true", help="no season text and no YouTube badge"
    )
    ap.add_argument(
        "--blur-strength",
        type=float,
        default=0.052,
        help="background blur radius as fraction of width (default 0.052)",
    )
    ap.add_argument("--feather", type=int, default=30, help="art edge feather in px")
    args = ap.parse_args(argv)

    outdir = Path(args.out) if args.out else None

    ok = 0
    stems = set()  # one output file per (dir, stem): same-stem inputs are duplicates
    for p in collect_inputs(args.inputs):
        outdir = Path(args.out) if args.out else p.parent
        if (str(outdir), p.stem) in stems:
            print(
                f"skip: {p} ({outdir / f'{p.stem}-out.png'} already generated from another input)"
            )
            continue
        try:
            with Image.open(p) as src:
                src.load()
        except Exception as e:
            print(f"skip: {p} ({e})")
            continue
        if src.height > src.width:
            print(f"note: {p.name} is portrait; art will be fit-to-height")
        outdir.mkdir(parents=True, exist_ok=True)
        out = outdir / f"{p.stem}-out.png"
        try:
            make_poster(
                src,
                out,
                season=args.season,
                plain=args.plain,
                blur_scale=args.blur_strength,
                feather=args.feather,
            )
        except Exception as e:
            print(f"skip: {p} ({e})")
            continue
        stems.add(p.stem)
        print(f"OK  {out}")
        ok += 1
    if not ok:
        print("no posters were generated")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
