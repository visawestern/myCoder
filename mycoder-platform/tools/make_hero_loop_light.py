#!/usr/bin/env python3
"""
myCoder — cinematic LIGHT hero loop (light-theme counterpart of make_hero_loop.py).

Renders a seamless, silent, slow push-through of the hero still with:
  * a continuous dolly-zoom (frame-to-frame resample, seamless loop)
  * drifting volumetric light shafts
  * a slow horizontal light sweep
  * fine film grain

Frames are written as PNG, then encoded to MP4 (H.264) and WebM (VP9) by
ffmpeg so the browser can pick whichever it decodes fastest.
"""
import os
import shutil
import subprocess
import sys

import numpy as np
from PIL import Image, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MEDIA = os.path.join(ROOT, "public", "assets", "media")
SRC = os.path.join(MEDIA, "hero-poster-light.jpg")
TMP = os.path.join(ROOT, "tools", ".frames")

W, H = 1920, 1080
FPS = 24
SECONDS = 8
FRAMES = FPS * SECONDS

os.makedirs(TMP, exist_ok=True)

base = Image.open(SRC).convert("RGB")
base_np = np.asarray(base, dtype=np.float32) / 255.0
rng = np.random.default_rng(4242)

# ---- Pre-render the light-shaft field once, then scroll it --------------
# Build a soft angular-shaft texture; scrolling it vertically and
# cross-fading two offsets keeps the loop seamless.
sh_y, sh_x = np.mgrid[0:H, 0:W].astype(np.float32)
shaft = np.zeros((H, W), dtype=np.float32)

for angle, width, strength in [(-0.42, 0.10, 0.55), (-0.30, 0.055, 0.42), (-0.55, 0.075, 0.34)]:
    u = sh_x * np.cos(angle) + sh_y * np.sin(angle)
    band = np.exp(-((u / (W * width)) ** 2))
    band *= np.clip(1.0 - (sh_y / H) * 0.72, 0.0, 1.0)  # fall off toward the floor
    shaft += band * strength

shaft_img = Image.fromarray((np.clip(shaft, 0, 1) * 255).astype(np.uint8), "L")
shaft_img = shaft_img.filter(ImageFilter.GaussianBlur(radius=26))
shaft_np = np.asarray(shaft_img, dtype=np.float32) / 255.0

# ---- Per-frame render ---------------------------------------------------
print(f"rendering {FRAMES} frames at {W}x{H}…")

prev = None
for i in range(FRAMES):
    t = i / FRAMES  # 0..1 around the loop

    # Seamless dolly: zoom out and back using a cosine window so the
    # first and last frames are identical in scale.
    phase = t * 2.0 * np.pi
    zoom = 1.085 + 0.045 * np.cos(phase)

    sw, sh = int(W * zoom), int(H * zoom)
    resized = Image.fromarray((base_np * 255).astype(np.uint8), "RGB").resize(
        (sw, sh), Image.LANCZOS
    )
    # Pan slightly left-to-right, also periodic.
    dx = int((sw - W) * 0.5 + np.sin(phase) * (sw - W) * 0.22)
    dy = int((sh - H) * 0.5 + (1 - np.cos(phase)) * (sh - H) * 0.10)
    frame = resized.crop((dx, dy, dx + W, dy + H))

    a = np.asarray(frame, dtype=np.float32) / 255.0

    # Light shafts scroll upward; wrap with modulo so the loop is seamless.
    scroll = int(t * H)
    shafts = np.roll(shaft_np, -scroll, axis=0)
    a += shafts[..., None] * np.array([0.028, 0.055, 0.065], dtype=np.float32)

    # Horizontal light sweep — periodic, peaks at the loop midpoint.
    sweep_pos = t
    xs = np.linspace(0, 1, W, dtype=np.float32)[None, :]
    sweep = np.exp(-(((xs - sweep_pos) / 0.13) ** 2)) * (0.30 + 0.70 * np.sin(phase) ** 2)
    a += sweep[..., None] * np.array([0.016, 0.033, 0.042], dtype=np.float32)

    # Subtle overall breathing exposure.
    a *= 1.0 + 0.035 * np.sin(phase)

    # Grain.
    n = rng.normal(0.0, 1.0, (H, W, 1)).astype(np.float32)
    a += n * 0.010

    # Vignette.
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    r = np.sqrt(((xx - W / 2) / (W / 2)) ** 2 + ((yy - H / 2) / (H / 2)) ** 2)
    a *= np.clip(1.0 - 0.18 * np.clip(r - 0.32, 0, None) ** 1.7, 0, 1)[..., None]

    a = np.clip(a, 0.0, 1.0)
    Image.fromarray((a * 255).astype(np.uint8), "RGB").save(
        os.path.join(TMP, f"f{i:04d}.png"), optimize=False, compress_level=1
    )

    if i % 24 == 0:
        print(f"  frame {i}/{FRAMES}")

# ---- Encode -------------------------------------------------------------
mp4 = os.path.join(MEDIA, "hero-loop-light.mp4")
webm = os.path.join(MEDIA, "hero-loop-light.webm")

cmd_mp4 = [
    "ffmpeg", "-y", "-loglevel", "error",
    "-framerate", str(FPS),
    "-i", os.path.join(TMP, "f%04d.png"),
    "-c:v", "libx264", "-preset", "slow", "-crf", "26",
    "-pix_fmt", "yuv420p", "-movflags", "+faststart",
    "-an", mp4,
]
print("encoding mp4…")
subprocess.run(cmd_mp4, check=True)

cmd_webm = [
    "ffmpeg", "-y", "-loglevel", "error",
    "-framerate", str(FPS),
    "-i", os.path.join(TMP, "f%04d.png"),
    "-c:v", "libvpx-vp9", "-crf", "34", "-b:v", "0",
    "-row-mt", "1", "-pix_fmt", "yuv420p", "-an", webm,
]
print("encoding webm…")
subprocess.run(cmd_webm, check=True)

shutil.rmtree(TMP, ignore_errors=True)

for path in (mp4, webm):
    size = os.path.getsize(path) / 1024.0
    print(f"{os.path.basename(path)}  {size:.0f} KB")
