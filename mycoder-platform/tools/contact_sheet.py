#!/usr/bin/env python3
"""Build contact sheets so candidate photos can be reviewed visually."""
import json
import os
import sys

from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# MYCODER_CANDIDATES / MYCODER_SHEETS point the same tool at the light-theme
# pool (tools/candidates-light -> tools/sheets-light); defaults unchanged.
CAND = os.environ.get("MYCODER_CANDIDATES", os.path.join(ROOT, "tools", "candidates"))
OUT = os.environ.get("MYCODER_SHEETS", os.path.join(ROOT, "tools", "sheets"))
os.makedirs(OUT, exist_ok=True)

manifest = json.load(open(os.path.join(CAND, "manifest.json")))

groups = sys.argv[1:] or list(manifest.keys())

COLS, CW, CH, PAD, LABEL = 5, 380, 214, 8, 22

for group in groups:
    items = manifest.get(group, [])
    if not items:
        continue
    rows = (len(items) + COLS - 1) // COLS
    W = COLS * (CW + PAD) + PAD
    H = rows * (CH + PAD + LABEL) + PAD

    sheet = Image.new("RGB", (W, H), (14, 16, 20))
    draw = ImageDraw.Draw(sheet)

    for idx, item in enumerate(items):
        path = os.path.join(CAND, item["file"])
        try:
            img = Image.open(path).convert("RGB")
        except Exception:
            continue
        img.thumbnail((CW, CH), Image.LANCZOS)
        cx = PAD + (idx % COLS) * (CW + PAD)
        cy = PAD + (idx // COLS) * (CH + PAD + LABEL)
        sheet.paste(img, (cx, cy))
        draw.text((cx + 2, cy + CH + 4), f"{idx}:{item['id'][:8]}", fill=(150, 160, 175))

    out = os.path.join(OUT, f"{group}.jpg")
    sheet.save(out, quality=82)
    print(out, len(items))
