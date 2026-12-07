#!/usr/bin/env python3
"""Harvest free-license sci-fi photography candidates from Unsplash's public API.

Uses curl for both the API query and the image download: the API rejects
urllib's TLS/header signature but accepts curl.
"""
import json
import os
import subprocess
import urllib.parse

QUERIES = [
    ("datacenter", "dark data center server room corridor"),
    ("datacenter2", "server racks dark room"),
    ("supercomputer", "supercomputer data center blue light"),
    ("fiber", "fiber optic light strands dark"),
    ("network", "abstract network nodes connections dark blue"),
    ("rack", "server rack hardware close up dark"),
    ("brutalist", "brutalist concrete architecture dark fog"),
    ("control", "control room monitors dark"),
    ("corridor", "dark empty corridor industrial architecture"),
    ("gpu", "computer graphics card hardware macro dark"),
    ("tunnel", "light tunnel dark abstract"),
    ("lab", "research laboratory dark futuristic"),
    ("industrial", "industrial plant night lights long exposure"),
    ("lights", "light bokeh dark background abstract"),
    ("silhouette", "silhouette person dark light beam"),
    ("haze", "smoke fog light beam dark room"),
]

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "tools", "candidates")
os.makedirs(OUT, exist_ok=True)


def curl_json(url):
    proc = subprocess.run(
        ["curl", "-sS", "-m", "40", "-H", "Accept: application/json", url],
        capture_output=True,
        check=False,
    )
    if proc.returncode != 0 or not proc.stdout:
        return None
    try:
        return json.loads(proc.stdout.decode("utf-8", "replace"))
    except json.JSONDecodeError:
        return None


def curl_file(url, path):
    proc = subprocess.run(
        ["curl", "-sS", "-L", "-m", "60", "-o", path, "-w", "%{http_code}", url],
        capture_output=True,
        check=False,
    )
    return proc.stdout.decode().strip() == "200"


manifest = {}
for key, query in QUERIES:
    api = (
        "https://unsplash.com/napi/search/photos?query="
        + urllib.parse.quote(query)
        + "&per_page=12&orientation=landscape"
    )
    data = curl_json(api)
    if not data:
        print(f"FAIL {key}: no response")
        continue

    saved = []
    for item in data.get("results", []):
        photo_id = item.get("id")
        raw = (item.get("urls") or {}).get("raw")
        if not photo_id or not raw:
            continue
        dl = raw + ("&" if "?" in raw else "?") + "w=1920&q=80&fm=jpg"
        path = os.path.join(OUT, f"{key}__{photo_id}.jpg")
        if not curl_file(dl, path):
            continue
        if os.path.getsize(path) < 25000:
            os.remove(path)
            continue
        saved.append(
            {
                "file": os.path.basename(path),
                "id": photo_id,
                "desc": (item.get("alt_description") or item.get("description") or "")[:120],
                "user": (item.get("user") or {}).get("name"),
                "link": (item.get("links") or {}).get("html"),
            }
        )
    manifest[key] = saved
    print(f"{key}: {len(saved)} saved")

with open(os.path.join(OUT, "manifest.json"), "w") as fh:
    json.dump(manifest, fh, indent=1)
print("TOTAL", sum(len(v) for v in manifest.values()))
