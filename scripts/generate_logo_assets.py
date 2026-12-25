"""Generates Iky v2.2.0 vector logo concepts (Orb-i, Wave-i, Halo-i),
comparison sheet (48/96/192/512 px dark, light, monochrome), Android adaptive
vector icons, notification small icon, mipmap PNGs, splash PNGs, and README header.
Uses only Python stdlib + Pillow (supersampled 4x for crisp anti-aliasing).
"""
from __future__ import annotations

import argparse
import math
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
DESIGN_DIR = ROOT / "design"
ALT_DIR = DESIGN_DIR / "logo-alternatives"
RES_DIR = ROOT / "app" / "android" / "app" / "src" / "main" / "res"
DOCS_DIR = ROOT / "docs" / "screenshots"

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
  <circle cx="54" cy="36" r="28" fill="url(#halo)"/>
  <ellipse cx="54" cy="84" rx="13" ry="3.2" fill="#6FE3C8" fill-opacity="0.16"/>
  <rect x="46" y="51" width="16" height="30" rx="8" fill="url(#stem)"/>
  <circle cx="54" cy="34" r="11.5" fill="url(#orb)"/>
  <circle cx="50.5" cy="30.2" r="3.2" fill="#FFFFFF" fill-opacity="0.45"/>
</svg>
"""


def svg_wave_i(size: int = 512) -> str:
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
  </defs>
  <rect width="108" height="108" rx="26" fill="url(#bg)"/>
  <circle cx="54" cy="32" r="10.5" fill="url(#orb)"/>
  <rect x="36" y="55" width="7.5" height="18" rx="3.75" fill="#CED7E8" fill-opacity="0.82"/>
  <rect x="49.5" y="47" width="9" height="34" rx="4.5" fill="#F4F6FA"/>
  <rect x="64.5" y="55" width="7.5" height="18" rx="3.75" fill="#CED7E8" fill-opacity="0.82"/>
</svg>
"""


def svg_halo_i(size: int = 512) -> str:
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="0 0 108 108">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#0E1014"/>
      <stop offset="100%" stop-color="#181C26"/>
    </linearGradient>
    <linearGradient id="ring" x1="0.1" y1="0.1" x2="0.9" y2="0.9">
      <stop offset="0%" stop-color="#B49FF5"/>
      <stop offset="100%" stop-color="#6FE3C8"/>
    </linearGradient>
    <linearGradient id="stem" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#F4F6FA"/>
      <stop offset="100%" stop-color="#CED7E8"/>
    </linearGradient>
  </defs>
  <rect width="108" height="108" rx="26" fill="url(#bg)"/>
  <circle cx="54" cy="33" r="11.5" fill="none" stroke="url(#ring)" stroke-width="5"/>
  <circle cx="54" cy="33" r="4.2" fill="#F4F6FA"/>
  <rect x="46.5" y="51" width="15" height="29" rx="7.5" fill="url(#stem)"/>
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

    # Draw subtle radial halo for Orb-i (color mode only)
    if not monochrome and concept == "orb-i":
        halo_r = int(rad(28))
        if halo_r > 2:
            halo = Image.new("RGBA", (s, s), (0, 0, 0, 0))
            hd = ImageDraw.Draw(halo)
            cx, cy = px(54), px(35)
            for i in range(18, 0, -1):
                t = i / 18.0
                alpha = int(58 * (1 - t) ** 1.7)
                rr = halo_r * t
                hd.ellipse([cx - rr, cy - rr, cx + rr, cy + rr], fill=(143, 232, 212, alpha))
            img.alpha_composite(halo)
        # Soft ground shadow
        sh = Image.new("RGBA", (s, s), (0, 0, 0, 0))
        sd = ImageDraw.Draw(sh)
        sd.ellipse(
            [px(40), px(81.5), px(68), px(87.5)],
            fill=(111, 227, 200, 42),
        )
        img.alpha_composite(sh)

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
        draw_rounded_bar(46, 51, 62, 81, 8, STEM_TOP, STEM_BOT)
        draw_grad_circle(54, 34, 11.5)
    elif concept == "wave-i":
        draw_rounded_bar(36, 55, 43.5, 73, 3.75, STEM_BOT, STEM_BOT, alpha=210)
        draw_rounded_bar(49.5, 47, 58.5, 81, 4.5, STEM_TOP, STEM_BOT)
        draw_rounded_bar(64.5, 55, 72, 73, 3.75, STEM_BOT, STEM_BOT, alpha=210)
        draw_grad_circle(54, 32, 10.5)
    elif concept == "halo-i":
        draw_rounded_bar(46.5, 51, 61.5, 80, 7.5, STEM_TOP, STEM_BOT)
        if monochrome:
            d.ellipse([px(42.5), px(21.5), px(65.5), px(44.5)], outline=(255, 255, 255, 255), width=max(1, int(rad(5))))
            d.ellipse([px(49.8), px(28.8), px(58.2), px(37.2)], fill=(255, 255, 255, 255))
        else:
            ring = Image.new("RGBA", (s, s), (0, 0, 0, 0))
            rd = ImageDraw.Draw(ring)
            # gradient ring via angular segments
            steps = 72
            for k in range(steps):
                a0 = k * (360 / steps)
                t = 0.5 + 0.5 * math.sin(math.radians(a0 - 45))
                cc = lerp_rgb(LAVENDER, MINT, t)
                rd.arc(
                    [px(42.5), px(21.5), px(65.5), px(44.5)],
                    start=a0, end=a0 + (360 / steps) + 1.5,
                    fill=(*cc, 255), width=max(2, int(rad(5))),
                )
            img.alpha_composite(ring)
            d.ellipse([px(49.8), px(28.8), px(58.2), px(37.2)], fill=(*STEM_TOP, 255))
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

    if concept == "orb-i":
        fg_body = """    <path android:pathData="M54,81m-13,0a13,3 0,1 0,26 0a13,3 0,1 0,-26 0"
        android:fillColor="#296FE3C8"/>
    <path android:pathData="M54,51a8,8 0,0 1,8 8v14a8,8 0,0 1,-16 0v-14a8,8 0,0 1,8 -8z">
        <aapt:attr name="android:fillColor">
            <gradient android:startX="54" android:startY="51" android:endX="54" android:endY="81" android:type="linear">
                <item android:offset="0" android:color="#FFF4F6FA"/>
                <item android:offset="1" android:color="#FFCED7E8"/>
            </gradient>
        </aapt:attr>
    </path>
    <path android:pathData="M54,34m-11.5,0a11.5,11.5 0,1 0,23 0a11.5,11.5 0,1 0,-23 0">
        <aapt:attr name="android:fillColor">
            <gradient android:startX="44" android:startY="24" android:endX="64" android:endY="44" android:type="linear">
                <item android:offset="0" android:color="#FFB49FF5"/>
                <item android:offset="1" android:color="#FF6FE3C8"/>
            </gradient>
        </aapt:attr>
    </path>
    <path android:pathData="M50.5,30.2m-3.2,0a3.2,3.2 0,1 0,6.4 0a3.2,3.2 0,1 0,-6.4 0"
        android:fillColor="#73FFFFFF"/>"""
        mono_body = """    <path android:pathData="M54,51a8,8 0,0 1,8 8v14a8,8 0,0 1,-16 0v-14a8,8 0,0 1,8 -8z" android:fillColor="#FFFFFFFF"/>
    <path android:pathData="M54,34m-11.5,0a11.5,11.5 0,1 0,23 0a11.5,11.5 0,1 0,-23 0" android:fillColor="#FFFFFFFF"/>"""
    elif concept == "wave-i":
        fg_body = """    <path android:pathData="M39.75,55a3.75,3.75 0,0 1,3.75 3.75v10.5a3.75,3.75 0,0 1,-7.5 0v-10.5a3.75,3.75 0,0 1,3.75 -3.75z" android:fillColor="#D2CED7E8"/>
    <path android:pathData="M54,47a4.5,4.5 0,0 1,4.5 4.5v25a4.5,4.5 0,0 1,-9 0v-25a4.5,4.5 0,0 1,4.5 -4.5z" android:fillColor="#FFF4F6FA"/>
    <path android:pathData="M68.25,55a3.75,3.75 0,0 1,3.75 3.75v10.5a3.75,3.75 0,0 1,-7.5 0v-10.5a3.75,3.75 0,0 1,3.75 -3.75z" android:fillColor="#D2CED7E8"/>
    <path android:pathData="M54,32m-10.5,0a10.5,10.5 0,1 0,21 0a10.5,10.5 0,1 0,-21 0">
        <aapt:attr name="android:fillColor">
            <gradient android:startX="44" android:startY="22" android:endX="64" android:endY="42" android:type="linear">
                <item android:offset="0" android:color="#FFB49FF5"/>
                <item android:offset="1" android:color="#FF6FE3C8"/>
            </gradient>
        </aapt:attr>
    </path>"""
        mono_body = """    <path android:pathData="M39.75,55a3.75,3.75 0,0 1,3.75 3.75v10.5a3.75,3.75 0,0 1,-7.5 0v-10.5a3.75,3.75 0,0 1,3.75 -3.75z" android:fillColor="#FFFFFFFF"/>
    <path android:pathData="M54,47a4.5,4.5 0,0 1,4.5 4.5v25a4.5,4.5 0,0 1,-9 0v-25a4.5,4.5 0,0 1,4.5 -4.5z" android:fillColor="#FFFFFFFF"/>
    <path android:pathData="M68.25,55a3.75,3.75 0,0 1,3.75 3.75v10.5a3.75,3.75 0,0 1,-7.5 0v-10.5a3.75,3.75 0,0 1,3.75 -3.75z" android:fillColor="#FFFFFFFF"/>
    <path android:pathData="M54,32m-10.5,0a10.5,10.5 0,1 0,21 0a10.5,10.5 0,1 0,-21 0" android:fillColor="#FFFFFFFF"/>"""
    else:  # halo-i
        fg_body = """    <path android:pathData="M54,51a7.5,7.5 0,0 1,7.5 7.5v14a7.5,7.5 0,0 1,-15 0v-14a7.5,7.5 0,0 1,7.5 -7.5z" android:fillColor="#FFF4F6FA"/>
    <path android:pathData="M54,33m-11.5,0a11.5,11.5 0,1 0,23 0a11.5,11.5 0,1 0,-23 0"
        android:fillColor="#00000000" android:strokeWidth="5">
        <aapt:attr name="android:strokeColor">
            <gradient android:startX="42" android:startY="22" android:endX="66" android:endY="44" android:type="linear">
                <item android:offset="0" android:color="#FFB49FF5"/>
                <item android:offset="1" android:color="#FF6FE3C8"/>
            </gradient>
        </aapt:attr>
    </path>
    <path android:pathData="M54,33m-4.2,0a4.2,4.2 0,1 0,8.4 0a4.2,4.2 0,1 0,-8.4 0" android:fillColor="#FFF4F6FA"/>"""
        mono_body = """    <path android:pathData="M54,51a7.5,7.5 0,0 1,7.5 7.5v14a7.5,7.5 0,0 1,-15 0v-14a7.5,7.5 0,0 1,7.5 -7.5z" android:fillColor="#FFFFFFFF"/>
    <path android:pathData="M54,33m-11.5,0a11.5,11.5 0,1 0,23 0a11.5,11.5 0,1 0,-23 0" android:fillColor="#00000000" android:strokeColor="#FFFFFFFF" android:strokeWidth="5"/>
    <path android:pathData="M54,33m-4.2,0a4.2,4.2 0,1 0,8.4 0a4.2,4.2 0,1 0,-8.4 0" android:fillColor="#FFFFFFFF"/>"""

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

        # Splash PNGs (static match for Android <12 and fallback)
        sp_sz = splash_sizes[dens]
        sp = render_concept(concept, sp_sz, with_bg=False, fg_scale=0.68)
        d_dir.mkdir(parents=True, exist_ok=True)
        sp.save(d_dir / "splash.png")
        sp.save(d_dir / "android12splash.png")

        n_dir = RES_DIR / f"drawable-night-{dens}"
        if n_dir.exists():
            sp.save(n_dir / "android12splash.png")


def build_comparison_sheet() -> None:
    sizes = [48, 96, 192, 512]
    concepts = [("orb-i", "A: Orb-i (Chosen)"), ("wave-i", "B: Wave-i"), ("halo-i", "C: Halo-i")]
    W, H = 1880, 1180
    sheet = Image.new("RGBA", (W, H), (242, 244, 248, 255))
    draw = ImageDraw.Draw(sheet)
    try:
        font = ImageFont.truetype("C:/Windows/Fonts/segoeui.ttf", 22)
        title_font = ImageFont.truetype("C:/Windows/Fonts/segoeuib.ttf", 30)
    except Exception:
        font = ImageFont.load_default()
        title_font = font

    draw.text((40, 28), "Iky v2.2.0 Logo Concepts — 48 / 96 / 192 / 512 px (Dark, Light, Monochrome)", fill=(16, 18, 24, 255), font=title_font)

    for row, (cid, label) in enumerate(concepts):
        ry = 98 + row * 350
        # Row header
        draw.text((40, ry), label, fill=(20, 22, 30, 255), font=title_font)
        # Dark tile strip
        draw.rounded_rectangle([40, ry + 48, 940, ry + 320], radius=24, fill=(14, 16, 20, 255))
        # Light tile strip
        draw.rounded_rectangle([960, ry + 48, 1540, ry + 320], radius=24, fill=(255, 255, 255, 255), outline=(220, 224, 232, 255), width=2)
        # Monochrome strip
        draw.rounded_rectangle([1560, ry + 48, 1840, ry + 320], radius=24, fill=(32, 38, 52, 255))

        x = 68
        for sz in sizes:
            disp = min(sz, 220)
            ico = render_concept(cid, disp, with_bg=True, rounded=True)
            sheet.alpha_composite(ico, (x, ry + 184 - disp // 2))
            draw.text((x, ry + 286), f"{sz}px", fill=(180, 188, 202, 255), font=font)
            x += disp + 28

        lx = 988
        for sz in [48, 96, 192]:
            ico = render_concept(cid, sz, with_bg=True, rounded=True)
            sheet.alpha_composite(ico, (lx, ry + 184 - sz // 2))
            draw.text((lx, ry + 286), f"{sz}px", fill=(85, 92, 108, 255), font=font)
            lx += sz + 42

        mono = render_concept(cid, 160, with_bg=False, monochrome=True)
        sheet.alpha_composite(mono, (1620, ry + 104))
        draw.text((1640, ry + 286), "Mono", fill=(190, 200, 218, 255), font=font)

    DESIGN_DIR.mkdir(parents=True, exist_ok=True)
    sheet.save(DESIGN_DIR / "logo_comparison.png")


def build_readme_header(concept: str) -> None:
    W, H = 1280, 320
    img = Image.new("RGBA", (W, H), (*MIDNIGHT_TOP, 255))
    d = ImageDraw.Draw(img)
    for y in range(H):
        c = lerp_rgb((12, 14, 18), (22, 26, 38), y / H)
        d.line([(0, y), (W, y)], fill=(*c, 255))
    # Subtle ambient glow behind icon
    glow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    for i in range(24, 0, -1):
        t = i / 24.0
        r = 210 * t
        gd.ellipse([210 - r, 160 - r, 210 + r, 160 + r], fill=(138, 202, 224, int(22 * (1 - t) ** 1.6)))
    img.alpha_composite(glow)
    ico = render_concept(concept, 176, with_bg=True, rounded=True)
    img.alpha_composite(ico, (122, 72))
    try:
        big = ImageFont.truetype("C:/Windows/Fonts/segoeuib.ttf", 84)
        sub = ImageFont.truetype("C:/Windows/Fonts/segoeui.ttf", 30)
    except Exception:
        big = ImageFont.load_default()
        sub = big
    d.text((342, 92), "Iky", fill=(246, 248, 252, 255), font=big)
    d.text((346, 194), "Private, standalone Android AI assistant.", fill=(180, 190, 208, 255), font=sub)
    DOCS_DIR.mkdir(parents=True, exist_ok=True)
    img.save(DOCS_DIR / "iky_header.png")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--concept", choices=["orb-i", "wave-i", "halo-i"], default="orb-i")
    parser.add_argument("--sheet-only", action="store_true")
    args = parser.parse_args()

    DESIGN_DIR.mkdir(parents=True, exist_ok=True)
    ALT_DIR.mkdir(parents=True, exist_ok=True)

    # Always write all 3 SVG sources
    svgs = {"orb-i": svg_orb_i(), "wave-i": svg_wave_i(), "halo-i": svg_halo_i()}
    (DESIGN_DIR / f"iky_{args.concept.replace('-', '_')}.svg").write_text(svgs[args.concept], encoding="utf-8")
    for name, body in svgs.items():
        if name != args.concept:
            (ALT_DIR / f"{name.replace('-', '_')}.svg").write_text(body, encoding="utf-8")

    build_comparison_sheet()
    if args.sheet_only:
        print("Generated comparison sheet and SVGs.")
        return

    write_android_vectors(args.concept)
    write_android_pngs(args.concept)
    build_readme_header(args.concept)
    print(f"Applied logo concept '{args.concept}' across Android vectors, mipmaps, splash, and README header.")


if __name__ == "__main__":
    main()
