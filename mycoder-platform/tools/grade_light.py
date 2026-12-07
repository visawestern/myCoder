#!/usr/bin/env python3
"""
myCoder — unified LIGHT grade for backdrop photography.

Light-theme counterpart of grade.py: same crop/grain/sharpen helpers and
art-direction discipline, inverted for the sci-fi light theme:
  * shadows lifted toward a cool glacial fog (never grey mud)
  * gentle exposure lift with a soft shoulder (highlights stay paper-white)
  * saturation trimmed, green cast pulled back toward cyan
  * barely-there vignette + fine grain

Picks were selected by visual review of contact sheets built from
tools/candidates-light (see tools/harvest_light_photos.py).

Usage: python3 tools/grade_light.py
"""
import json
import os

import numpy as np
from PIL import Image, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CAND = os.path.join(ROOT, "tools", "candidates-light")
OUT = os.path.join(ROOT, "public", "assets", "media")
os.makedirs(OUT, exist_ok=True)

W, H = 1920, 1080

# section -> (candidate filename, vertical crop focus 0..1)
PICKS = {
    # First picks (SqKuG1bvE1I, _ov9HrXs9ms) turned out to be watermarked
    # Unsplash+ images and were rejected after full-size review.
    "hero-poster-light": ("hero__ocCm2Q6YvZY.jpg", 0.5),
    "models-light": ("datacenter2__lVZjvw-u9V8.jpg", 0.45),
    # Cables close-up (_MauPmUJJ08) rejected: printed cable text reads
    # through the scrim and distracts behind the heading.
    "gateway-light": ("hero__LCJ9iOli-uE.jpg", 0.5),
    "pricing-light": ("network__pkP-McsKqvc.jpg", 0.62),
    "ecosystem-light": ("lab__kE0JmtbvXxM.jpg", 0.45),
    "access-light": ("architecture__A4TtfFo_qRw.jpg", 0.5),
}


def to_float(img):
    return np.asarray(img.convert("RGB"), dtype=np.float32) / 255.0


def grade_light(img):
    """Bright, cool, calm grade for the light theme."""
    a = to_float(img)

    # --- 1. Lift shadows toward glacial fog -------------------------------
    lum = (a[..., 0] * 0.2126 + a[..., 1] * 0.7152 + a[..., 2] * 0.0722)[..., None]
    fog = np.array([0.93, 0.96, 1.0], dtype=np.float32)
    shadow_w = (np.clip(1.0 - lum * 1.6, 0.0, 1.0) ** 1.5) * 0.38
    a = a * (1.0 - shadow_w) + fog * shadow_w

    # --- 2. Exposure lift + soft shoulder ---------------------------------
    a = a * 1.04 + 0.03
    a = np.where(a > 0.82, 0.82 + (a - 0.82) * 0.55, a)

    # --- 3. Saturation trim + green-cast suppression ----------------------
    lum = (a[..., 0] * 0.2126 + a[..., 1] * 0.7152 + a[..., 2] * 0.0722)[..., None]
    a = lum + (a - lum) * 0.8
    r, g, b = a[..., 0], a[..., 1], a[..., 2]
    green_excess = np.clip(g - np.maximum(r, b), 0.0, None)
    a[..., 1] -= green_excess * 0.35

    # --- 4. Cool balance + gentle curve -----------------------------------
    a[..., 0] *= 0.99
    a[..., 2] *= 1.04
    a = np.clip(a, 0.0, 1.0) ** 0.96

    return Image.fromarray((np.clip(a, 0.0, 1.0) * 255.0).astype(np.uint8), "RGB")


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


def vignette(img, strength=0.12):
    w, h = img.size
    yy, xx = np.mgrid[0:h, 0:w]
    cx, cy = w / 2.0, h / 2.0
    r = np.sqrt(((xx - cx) / cx) ** 2 + ((yy - cy) / cy) ** 2)
    mask = np.clip(1.0 - strength * np.clip(r - 0.34, 0.0, None) ** 1.7, 0.0, 1.0)
    a = to_float(img) * mask[..., None]
    return Image.fromarray((a * 255.0).astype(np.uint8), "RGB")


def grain(img, amount=2.0):
    a = to_float(img)
    rng = np.random.default_rng(20261207)
    n = rng.normal(0.0, 1.0, a.shape[:2])[..., None]
    lum = a.mean(axis=2, keepdims=True)
    weight = (1.0 - np.abs(lum - 0.55) * 1.6).clip(0.25, 1.0)
    a = np.clip(a + n * (amount / 255.0) * weight, 0.0, 1.0)
    return Image.fromarray((a * 255.0).astype(np.uint8), "RGB")


def sharpen(img):
    return img.filter(ImageFilter.UnsharpMask(radius=1.6, percent=40, threshold=3))


manifest = json.load(open(os.path.join(CAND, "manifest.json")))
by_file = {}
for group, items in manifest.items():
    for item in items:
        by_file[item["file"]] = item

credits_path = os.path.join(ROOT, "public", "assets", "CREDITS.json")
credits_doc = json.load(open(credits_path))
credits = [c for c in credits_doc.get("images", []) if not c["file"].endswith("-light.jpg")]

for name, (filename, focus) in PICKS.items():
    src = os.path.join(CAND, filename)
    if not os.path.exists(src):
        print(f"MISSING {name} -> {filename}")
        continue

    img = Image.open(src).convert("RGB")
    img = crop_fill(img, W, H, focus=focus)
    img = grade_light(img)
    img = vignette(img, strength=0.12)
    img = grain(img, amount=2.0)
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

credits_doc["images"] = credits
if "Light-theme" not in credits_doc.get("note", ""):
    credits_doc["note"] = (
        credits_doc.get("note", "")
        + " Light-theme *-light.jpg backdrops use the same license; graded bright with"
        " tools/grade_light.py."
    )
with open(credits_path, "w") as fh:
    json.dump(credits_doc, fh, indent=1)
print("credits written")
