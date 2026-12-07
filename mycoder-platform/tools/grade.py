#!/usr/bin/env python3
"""
myCoder — unified cinematic grade.

Applies ONE art direction across every photographic backdrop so that images
sourced from different photographers read as frames from the same film:

  * deep graphite blacks (never pure #000)
  * teal-cyan shadow bias, restrained amber highlight bias
  * selective saturation (greens/magentas pulled back)
  * filmic S-curve with a crushed toe
  * soft vignette + fine grain

Usage: python3 tools/grade.py
"""
import json
import os

import numpy as np
from PIL import Image, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CAND = os.path.join(ROOT, "tools", "candidates")
OUT = os.path.join(ROOT, "public", "assets", "media")
os.makedirs(OUT, exist_ok=True)

W, H = 1920, 1080

# section -> candidate filename
PICKS = {
    "hero-poster": "supercomputer__DO1u-d9W6Tk.jpg",
    "models": "datacenter2__tlM7c3eYTys.jpg",
    "gateway": "datacenter2__fpuzyrkUtKE.jpg",
    "pricing": "network__NT52yr60WJI.jpg",
    "ecosystem": "control__gt4q9UOXZVg.jpg",
    "access": "brutalist__wRLft1h9Okk.jpg",
    "gateway-alt": "datacenter2__dx76EucBxaQ.jpg",
    "access-alt": "supercomputer__sTv38REYWg8.jpg",
}


def to_float(img):
    return np.asarray(img.convert("RGB"), dtype=np.float32) / 255.0


def srgb_curve(x, gamma=1.0, lift=0.0, gain=1.0):
    """Filmic S-curve: crushed toe, controlled shoulder."""
    x = np.clip(x, 0.0, 1.0)
    x = np.clip((x - 0.5) * gain + 0.5, 0.0, 1.0)
    # Smoothstep-based contrast around mid grey.
    x = x * x * (3.0 - 2.0 * x)
    # Shoulder roll-off so highlights never blow to flat white.
    x = np.where(x > 0.72, 0.72 + (x - 0.72) / (1.0 + (x - 0.72) * 2.6), x)
    x = np.clip(x, 0.0, 1.0)
    return np.clip(x ** gamma + lift, 0.0, 1.0)


def grade(img):
    """Cinematic teal-shadow / amber-highlight grade."""
    a = to_float(img)

    # --- 1. Luminance -------------------------------------------------
    lum = (
        a[..., 0] * 0.2126 + a[..., 1] * 0.7152 + a[..., 2] * 0.0722
    )[..., None]

    # --- 2. Split toning ------------------------------------------------
    # Shadows drift teal-cyan, highlights drift warm amber.
    shadow_w = np.clip(1.0 - lum * 1.75, 0.0, 1.0)
    high_w = np.clip((lum - 0.55) * 2.1, 0.0, 1.0)

    a[..., 0] += shadow_w[..., 0] * 0.010 + high_w[..., 0] * 0.052
    a[..., 1] += shadow_w[..., 0] * 0.030 + high_w[..., 0] * 0.020
    a[..., 2] += shadow_w[..., 0] * 0.046 - high_w[..., 0] * 0.028

    # --- 3. Selective saturation ---------------------------------------
    # Pull greens and magentas back; keep the cyan/amber axis alive.
    r, g, b = a[..., 0], a[..., 1], a[..., 2]
    green_excess = np.clip(g - (r + b) * 0.5, 0.0, None)[..., None]
    magenta_excess = np.clip((r + b) * 0.5 - g, 0.0, None)[..., None]
    a[..., 1] -= green_excess[..., 0] * 0.34
    a[..., 0] -= magenta_excess[..., 0] * 0.22
    a[..., 2] -= magenta_excess[..., 0] * 0.18

    # Global saturation trim — film, not poster.
    lum = (
        a[..., 0] * 0.2126 + a[..., 1] * 0.7152 + a[..., 2] * 0.0722
    )[..., None]
    a = lum + (a - lum) * 0.62

    # --- 3b. Blue dominance suppression ---------------------------------
    # Sources are heavily blue-cast; pull the blue channel toward neutral
    # wherever it runs far ahead of the other two. Keeps the graphite
    # reading and leaves cyan as an accent rather than a colour wash.
    r, g, b = a[..., 0], a[..., 1], a[..., 2]
    blue_excess = np.clip(b - np.maximum(r, g), 0.0, None)
    a[..., 2] -= blue_excess * 0.46
    a[..., 0] += blue_excess * 0.055
    a[..., 1] += blue_excess * 0.020

    # --- 4. Filmic curve + black crush ----------------------------------
    a = srgb_curve(a, gamma=1.04, gain=1.14)
    # Lift the absolute floor just off zero — deep graphite, not dead black.
    a = a * 0.962 + 0.019

    # --- 5. Gentle S-curve on luminance for extra snap -------------------
    lum = (
        a[..., 0] * 0.2126 + a[..., 1] * 0.7152 + a[..., 2] * 0.0722
    )[..., None]
    a = lum + (a - lum) * 1.05
    a = np.clip(a, 0.0, 1.0)

    return Image.fromarray((a * 255.0).astype(np.uint8), "RGB")


def crop_fill(img, w, h, focus=0.5):
    """Crop to the target aspect and resize, biased toward a focal height."""
    sw, sh = img.size
    scale = max(w / sw, h / sh)
    nw, nh = int(round(sw * scale)), int(round(sh * scale))
    img = img.resize((nw, nh), Image.LANCZOS)
    left = (nw - w) // 2
    top = int((nh - h) * focus)
    top = max(0, min(top, nh - h))
    return img.crop((left, top, left + w, top + h))


def vignette(img, strength=0.55):
    w, h = img.size
    yy, xx = np.mgrid[0:h, 0:w]
    cx, cy = w / 2.0, h / 2.0
    r = np.sqrt(((xx - cx) / cx) ** 2 + ((yy - cy) / cy) ** 2)
    mask = np.clip(1.0 - strength * np.clip(r - 0.34, 0.0, None) ** 1.7, 0.0, 1.0)
    a = to_float(img) * mask[..., None]
    return Image.fromarray((a * 255.0).astype(np.uint8), "RGB")


def grain(img, amount=3.4):
    a = to_float(img)
    rng = np.random.default_rng(20261207)
    n = rng.normal(0.0, 1.0, a.shape[:2])[..., None]
    # Grain is strongest in the mid-tones, like real film.
    lum = a.mean(axis=2, keepdims=True)
    weight = (1.0 - np.abs(lum - 0.45) * 1.6).clip(0.25, 1.0)
    a = np.clip(a + n * (amount / 255.0) * weight, 0.0, 1.0)
    return Image.fromarray((a * 255.0).astype(np.uint8), "RGB")


def sharpen(img):
    return img.filter(ImageFilter.UnsharpMask(radius=1.6, percent=52, threshold=3))


manifest = json.load(open(os.path.join(CAND, "manifest.json")))
by_file = {}
for group, items in manifest.items():
    for item in items:
        by_file[item["file"]] = item

credits = []
for name, filename in PICKS.items():
    src = os.path.join(CAND, filename)
    if not os.path.exists(src):
        print(f"MISSING {name} -> {filename}")
        continue

    img = Image.open(src).convert("RGB")
    img = crop_fill(img, W, H, focus=0.42)
    img = grade(img)
    img = vignette(img, strength=0.5)
    img = grain(img, amount=3.2)
    img = sharpen(img)

    out = os.path.join(OUT, f"{name}.jpg")
    img.save(out, "JPEG", quality=84, optimize=True, progressive=True)
    kb = os.path.getsize(out) / 1024.0
    print(f"{name}.jpg  {kb:.0f} KB  <- {filename}")

    meta = by_file.get(filename, {})
    credits.append(
        {
            "file": f"{name}.jpg",
            "unsplash_id": meta.get("id"),
            "photographer": meta.get("user"),
            "source": meta.get("link"),
            "description": meta.get("desc"),
        }
    )

with open(os.path.join(ROOT, "public", "assets", "CREDITS.json"), "w") as fh:
    json.dump(
        {
            "note": (
                "Backdrop photography from Unsplash, licensed under the Unsplash "
                "License. Graded and cropped locally to a single cinematic "
                "art direction. Photographer links below."
            ),
            "images": credits,
        },
        fh,
        indent=1,
    )
print("credits written")
