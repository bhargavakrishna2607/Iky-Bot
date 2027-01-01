"""Generates the Iky Orb-i vector logo master, Android adaptive vector icons,
notification small icon, mipmap PNGs, and splash PNGs.
Uses only Python stdlib + Pillow (supersampled 4x for crisp anti-aliasing).
"""
from __future__ import annotations

import argparse
from pathlib import Path
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
DESIGN_DIR = ROOT / "design"
RES_DIR = ROOT / "app" / "android" / "app" / "src" / "main" / "res"

MIDNIGHT_TOP = (14, 16, 20)      # #0E1014
MIDNIGHT_BOT = (24, 28, 38)      # #181C26
LAVENDER = (180, 159, 245)       # #B49FF5
MINT = (111, 227, 200)           # #6FE3C8
STEM_TOP = (244, 246, 250)       # #F4F6FA
STEM_BOT = (206, 215, 232)       # #CED7E8


def lerp(a: int, b: int, t: float) -> int:
    return int(round(a + (b - a) * max(0.0, min(1.0, t))))


def lerp_rgb(c1: tuple[int, int, int], c2: tuple[int, int, int], t: float) -> tuple[int, int, int]:
    return (lerp(c1[0], c2[0], t), lerp(c1[1], c2[1], t), lerp(c1[2], c2[2], t))


def svg_orb_i(size: int = 512) -> str:
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="0 0 108 108">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#0E1014"/>
      <stop offset="100%" stop-color="#181C26"/>
    </linearGradient>
    <linearGradient id="orb" x1="0.15" y1="0.1" x2="0.85" y2="0.9">
      <stop offset="0%" stop-color="#B49FF5"/>
      <stop offset="100%" stop-color="#6FE3C8"/>
    </linearGradient>
    <radialGradient id="halo" cx="50%" cy="34%" r="30%">
      <stop offset="0%" stop-color="#8FE8D4" stop-opacity="0.28"/>
      <stop offset="100%" stop-color="#8FE8D4" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="stem" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#F4F6FA"/>
      <stop offset="100%" stop-color="#CED7E8"/>
    </linearGradient>
  </defs>
  <rect width="108" height="108" rx="26" fill="url(#bg)"/>
  <circle cx="54" cy="40" r="22" fill="url(#halo)"/>
  <rect x="48" y="52.5" width="12" height="23.5" rx="6" fill="url(#stem)"/>
  <circle cx="54" cy="39" r="9.2" fill="url(#orb)"/>
  <circle cx="51.2" cy="36.0" r="2.4" fill="#FFFFFF" fill-opacity="0.42"/>
</svg>
"""


def render_concept(
    concept: str,
    size: int,
    *,
    with_bg: bool = True,
    monochrome: bool = False,
    rounded: bool = True,
    bg_override: tuple[int, int, int, int] | None = None,
    fg_scale: float = 1.0,
) -> Image.Image:
    ss = 4 if size <= 192 else 2
    s = size * ss
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)

    if with_bg:
        bg_layer = Image.new("RGBA", (s, s), (0, 0, 0, 0))
        bd = ImageDraw.Draw(bg_layer)
        if bg_override is not None:
            bd.rectangle([0, 0, s, s], fill=bg_override)
        else:
            for y in range(s):
                c = lerp_rgb(MIDNIGHT_TOP, MIDNIGHT_BOT, y / max(1, s - 1))
                bd.line([(0, y), (s, y)], fill=(*c, 255))
        if rounded:
            mask = Image.new("L", (s, s), 0)
            md = ImageDraw.Draw(mask)
            r = int(s * (26 / 108))
            md.rounded_rectangle([0, 0, s - 1, s - 1], radius=r, fill=255)
            img.paste(bg_layer, (0, 0), mask)
        else:
            img.alpha_composite(bg_layer)

    def px(v: float) -> float:
        return s * 0.5 + (v - 54.0) * (s / 108.0) * fg_scale

    def rad(v: float) -> float:
        return v * (s / 108.0) * fg_scale

    # Keep Orb-i clean and flat without fuzzy neon halo or floating shadow oval.
    # (Matches the crisp Android adaptive vector and Flutter IkyLogo painter.)

    # Stem helper
    def draw_rounded_bar(x0, y0, x1, y1, r, top_col, bot_col, alpha=255):
        if monochrome:
            d.rounded_rectangle([px(x0), px(y0), px(x1), px(y1)], radius=rad(r), fill=(255, 255, 255, 255))
            return
        bar = Image.new("RGBA", (s, s), (0, 0, 0, 0))
        y_top, y_bot = int(px(y0)), int(px(y1))
        x_l, x_r = int(px(x0)), int(px(x1))
        bd = ImageDraw.Draw(bar)
        for yy in range(max(0, y_top), min(s, y_bot + 1)):
            t = (yy - y_top) / max(1, y_bot - y_top)
            cc = lerp_rgb(top_col, bot_col, t)
            bd.line([(x_l, yy), (x_r, yy)], fill=(*cc, alpha))
        mask = Image.new("L", (s, s), 0)
        ImageDraw.Draw(mask).rounded_rectangle(
            [px(x0), px(y0), px(x1), px(y1)], radius=rad(r), fill=255
        )
        img.paste(bar, (0, 0), mask)

    def draw_grad_circle(cx_v, cy_v, r_v):
        if monochrome:
            d.ellipse(
                [px(cx_v - r_v), px(cy_v - r_v), px(cx_v + r_v), px(cy_v + r_v)],
                fill=(255, 255, 255, 255),
            )
            return
        circ = Image.new("RGBA", (s, s), (0, 0, 0, 0))
        x_l, x_r = int(px(cx_v - r_v)), int(px(cx_v + r_v))
        y_t, y_b = int(px(cy_v - r_v)), int(px(cy_v + r_v))
        cd = ImageDraw.Draw(circ)
        span = max(1, (x_r - x_l) + (y_b - y_t))
        for yy in range(max(0, y_t), min(s, y_b + 1)):
            t = (yy - y_t) / max(1, y_b - y_t)
            c_left = lerp_rgb(LAVENDER, lerp_rgb(LAVENDER, MINT, 0.5), t)
            c_right = lerp_rgb(lerp_rgb(LAVENDER, MINT, 0.5), MINT, t)
            for xx in range(max(0, x_l), min(s, x_r + 1), 2):
                tx = (xx - x_l) / max(1, x_r - x_l)
                cc = lerp_rgb(c_left, c_right, tx)
                cd.line([(xx, yy), (min(x_r, xx + 1), yy)], fill=(*cc, 255))
        mask = Image.new("L", (s, s), 0)
        ImageDraw.Draw(mask).ellipse(
            [px(cx_v - r_v), px(cy_v - r_v), px(cx_v + r_v), px(cy_v + r_v)],
            fill=255,
        )
        img.paste(circ, (0, 0), mask)
        # subtle top-left specular highlight
        hl = Image.new("RGBA", (s, s), (0, 0, 0, 0))
        ImageDraw.Draw(hl).ellipse(
            [px(cx_v - r_v * 0.58), px(cy_v - r_v * 0.60), px(cx_v - r_v * 0.02), px(cy_v - r_v * 0.06)],
            fill=(255, 255, 255, 112),
        )
        img.alpha_composite(hl)

    if concept == "orb-i":
        draw_rounded_bar(48, 52.5, 60, 76, 6, STEM_TOP, STEM_BOT)
        draw_grad_circle(54, 39, 9.2)
    else:
        raise ValueError(f"Unknown concept: {concept}")

    return img.resize((size, size), Image.Resampling.LANCZOS)


def write_android_vectors(concept: str) -> None:
    drawable_dir = RES_DIR / "drawable"
    drawable_dir.mkdir(parents=True, exist_ok=True)

    # Background vector (midnight vertical gradient)
    (drawable_dir / "ic_launcher_background.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:aapt="http://schemas.android.com/aapt"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <path android:pathData="M0,0h108v108h-108z">
        <aapt:attr name="android:fillColor">
            <gradient
                android:startX="0"
                android:startY="0"
                android:endX="0"
                android:endY="108"
                android:type="linear">
                <item android:offset="0" android:color="#FF0E1014"/>
                <item android:offset="1" android:color="#FF181C26"/>
            </gradient>
        </aapt:attr>
    </path>
</vector>
""",
        encoding="utf-8",
    )

    if concept != "orb-i":
        raise ValueError(f"Unknown concept: {concept}")
    fg_body = """    <path android:pathData="M54,52.5a6,6 0,0 1,6 6v11.5a6,6 0,0 1,-12 0v-11.5a6,6 0,0 1,6 -6z">
        <aapt:attr name="android:fillColor">
            <gradient android:startX="54" android:startY="52.5" android:endX="54" android:endY="76" android:type="linear">
                <item android:offset="0" android:color="#FFF4F6FA"/>
                <item android:offset="1" android:color="#FFCED7E8"/>
            </gradient>
        </aapt:attr>
    </path>
    <path android:pathData="M54,39m-9.2,0a9.2,9.2 0,1 0,18.4 0a9.2,9.2 0,1 0,-18.4 0">
        <aapt:attr name="android:fillColor">
            <gradient android:startX="46" android:startY="31" android:endX="62" android:endY="47" android:type="linear">
                <item android:offset="0" android:color="#FFB49FF5"/>
                <item android:offset="1" android:color="#FF6FE3C8"/>
            </gradient>
        </aapt:attr>
    </path>
    <path android:pathData="M51.2,36.0m-2.4,0a2.4,2.4 0,1 0,4.8 0a2.4,2.4 0,1 0,-4.8 0"
        android:fillColor="#6BFFFFFF"/>"""
    mono_body = """    <path android:pathData="M54,52.5a6,6 0,0 1,6 6v11.5a6,6 0,0 1,-12 0v-11.5a6,6 0,0 1,6 -6z" android:fillColor="#FFFFFFFF"/>
    <path android:pathData="M54,39m-9.2,0a9.2,9.2 0,1 0,18.4 0a9.2,9.2 0,1 0,-18.4 0" android:fillColor="#FFFFFFFF"/>"""

    (drawable_dir / "ic_launcher_foreground.xml").write_text(
        f"""<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:aapt="http://schemas.android.com/aapt"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
{fg_body}
</vector>
""",
        encoding="utf-8",
    )

    (drawable_dir / "ic_launcher_monochrome.xml").write_text(
        f"""<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
{mono_body}
</vector>
""",
        encoding="utf-8",
    )

    # Notification small icon (pure white monochrome 24dp vector)
    (drawable_dir / "ic_stat_iky.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="24dp"
    android:height="24dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <path android:pathData="M54,51a9.5,9.5 0,0 1,9.5 9.5v16a9.5,9.5 0,0 1,-19 0v-16a9.5,9.5 0,0 1,9.5 -9.5z" android:fillColor="#FFFFFFFF"/>
    <path android:pathData="M54,32m-13.5,0a13.5,13.5 0,1 0,27 0a13.5,13.5 0,1 0,-27 0" android:fillColor="#FFFFFFFF"/>
</vector>
""",
        encoding="utf-8",
    )

    # Update adaptive icon XML to point directly at vector background/foreground/monochrome
    anydpi = RES_DIR / "mipmap-anydpi-v26"
    anydpi.mkdir(parents=True, exist_ok=True)
    (anydpi / "ic_launcher.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
  <background android:drawable="@drawable/ic_launcher_background"/>
  <foreground android:drawable="@drawable/ic_launcher_foreground"/>
  <monochrome android:drawable="@drawable/ic_launcher_monochrome"/>
</adaptive-icon>
""",
        encoding="utf-8",
    )

    # Update legacy colors.xml to midnight #0E1014
    (RES_DIR / "values" / "colors.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="ic_launcher_background">#0E1014</color>
</resources>
""",
        encoding="utf-8",
    )


def write_android_pngs(concept: str) -> None:
    # Remove duplicate density PNG foreground/monochrome files (replaced by vector XML)
    densities = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}
    splash_sizes = {"mdpi": 192, "hdpi": 288, "xhdpi": 384, "xxhdpi": 576, "xxxhdpi": 768}

    for dens, px_sz in densities.items():
        d_dir = RES_DIR / f"drawable-{dens}"
        for stale in ("ic_launcher_foreground.png", "ic_launcher_monochrome.png"):
            p = d_dir / stale
            if p.exists():
                p.unlink()
        # Legacy mipmap launcher icon
        m_dir = RES_DIR / f"mipmap-{dens}"
        m_dir.mkdir(parents=True, exist_ok=True)
        render_concept(concept, px_sz, with_bg=True, rounded=True).save(m_dir / "ic_launcher.png")

        # Splash PNGs (refined compact scale for Android <12 and fallback)
        sp_sz = splash_sizes[dens]
        sp = render_concept(concept, sp_sz, with_bg=False, fg_scale=0.44)
        d_dir.mkdir(parents=True, exist_ok=True)
        sp.save(d_dir / "splash.png")
        sp.save(d_dir / "android12splash.png")

        n_dir = RES_DIR / f"drawable-night-{dens}"
        if n_dir.exists():
            sp.save(n_dir / "android12splash.png")


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Generate Iky Orb-i SVG master and Android icon/splash assets."
    )
    parser.add_argument("--concept", choices=["orb-i"], default="orb-i")
    args = parser.parse_args()

    DESIGN_DIR.mkdir(parents=True, exist_ok=True)
    (DESIGN_DIR / "iky_orb_i.svg").write_text(svg_orb_i(), encoding="utf-8")

    write_android_vectors(args.concept)
    write_android_pngs(args.concept)
    print(f"Applied logo concept '{args.concept}' across SVG master, Android vectors, mipmaps, and splash.")


if __name__ == "__main__":
    main()
