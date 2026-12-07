#!/usr/bin/env python3
"""Build the MODELS catalog in src/data.js from live OpenCode Zen sources.

Sources:
  * https://opencode.ai/docs/zen/ — endpoint table (current chat lineup,
    in order) and pricing tables (per-1M input/output, embedding inputs),
    plus the deprecated-models list to exclude.
  * https://models.dev/api.json — context/output limits, modalities, and
    reasoning flags per model (provider "opencode", with a global fallback
    for embedding models that only live under their home provider).

Excludes: image-generation models, System One decision models, free
stealth models, and deprecated models. Re-running this script regenerates
the MODELS array in src/data.js between its markers.

Usage: python3 tools/build_zen_catalog.py
"""
import html as html_lib
import json
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA_JS = os.path.join(ROOT, "src", "data.js")
ZEN_DOCS = "https://opencode.ai/docs/zen/"
MODELS_DEV = "https://models.dev/api.json"

FEATURED_ORDER = [
    "claude-opus-4-5",
    "claude-sonnet-4-5",
    "gpt-5.3-codex",
    "gemini-3.5-flash",
    "deepseek-v4-pro",
    "kimi-k2.6",
]

IMAGE_MODELS = {"gpt-image-2.5-sunburst", "gemini-nano-banana-2.1", "grok-imagine-image-2.0"}
FREE_STEALTH = {"big-pickle"}


def curl_text(url):
    proc = subprocess.run(
        ["curl", "-sSL", "-m", "60", url], capture_output=True, check=False
    )
    if proc.returncode != 0 or not proc.stdout:
        raise SystemExit(f"curl failed for {url}: {proc.stderr.decode()[:200]}")
    return proc.stdout.decode("utf-8", "replace")


def strip_tags(fragment):
    text = re.sub(r"</(td|th|tr|p|li|h\d)>", " ", fragment)
    text = re.sub(r"<[^>]+>", "", text)
    return re.sub(r"\s+", " ", html_lib.unescape(text)).strip()


def parse_tables(page_html):
    """Return list of tables; each table is a list of rows of cell texts."""
    tables = []
    for table_html in re.findall(r"<table[^>]*>(.*?)</table>", page_html, re.S):
        rows = []
        for row_html in re.findall(r"<tr[^>]*>(.*?)</tr>", table_html, re.S):
            cells = [
                strip_tags(cell)
                for cell in re.findall(r"<t[dh][^>]*>(.*?)</t[dh]>", row_html, re.S)
            ]
            if cells:
                rows.append(cells)
        if rows:
            tables.append(rows)
    return tables


def last_money(cell):
    amounts = re.findall(r"\$([0-9]+(?:\.[0-9]+)?)", cell)
    if not amounts:
        return None
    return float(amounts[-1])


def base_name(name):
    """'Claude Sonnet 4.5 (≤ 200K tokens)' -> 'Claude Sonnet 4.5'."""
    name = re.sub(r"\(.*?\)", "", name)
    return re.sub(r"\s+", " ", name).strip()


def family_for(model_id):
    if model_id.startswith("claude-"):
        return "ANTHROPIC"
    if model_id.startswith("gpt-") or model_id.startswith("text-embedding"):
        return "OPENAI"
    if model_id.startswith("gemini-"):
        return "GOOGLE"
    if model_id.startswith("grok-"):
        return "XAI"
    if model_id.startswith("kimi-"):
        return "MOONSHOT"
    if model_id.startswith("deepseek-"):
        return "DEEPSEEK"
    if model_id.startswith("glm-"):
        return "ZHIPU"
    if model_id.startswith("qwen"):
        return "QWEN"
    if model_id.startswith("minimax-"):
        return "MINIMAX"
    if model_id.startswith("mistral-") or model_id.startswith("codestral-"):
        return "MISTRAL"
    if model_id.startswith("muse-"):
        return "META"
    if model_id.startswith("cohere-"):
        return "COHERE"
    if model_id.startswith("voyage"):
        return "VOYAGE"
    if model_id.startswith("bge-"):
        return "BAAI"
    return model_id.split("-")[0].upper()


def tier_for(model_id, input_rate):
    if any(k in model_id for k in ("codex", "coder", "build")):
        return "specialist"
    if any(k in model_id for k in ("flash", "lite", "nano", "mini", "haiku")):
        return "fast"
    if input_rate is not None and input_rate >= 4:
        return "flagship"
    return "balanced"


def main():
    docs_html = curl_text(ZEN_DOCS)
    tables = parse_tables(docs_html)

    endpoints = []  # (name, id) in docs order
    chat_prices = {}  # base name -> (input, output)
    embed_prices = {}  # base name -> input
    deprecated_names = set()

    for rows in tables:
        header = [c.lower() for c in rows[0]]
        if "model id" in header:
            for name, model_id in ((r[0], r[1]) for r in rows[1:] if len(r) >= 2):
                endpoints.append((name, model_id))
        elif header[:2] == ["model", "input"] and len(header) == 2:
            for r in rows[1:]:
                price = last_money(r[1]) if len(r) >= 2 else None
                if price is not None:
                    embed_prices[base_name(r[0])] = price
        elif header[:3] == ["model", "input", "output"]:
            for r in rows[1:]:
                if len(r) < 3 or "(>" in r[0]:
                    continue  # skip higher-context tier rows
                inp, out = last_money(r[1]), last_money(r[2])
                if inp is not None and out is not None:
                    chat_prices[base_name(r[0])] = (inp, out)
        elif header[:2] == ["model", "deprecation date"]:
            deprecated_names = {base_name(r[0]) for r in rows[1:] if r}

    if not endpoints:
        raise SystemExit("no endpoints table parsed from Zen docs")

    models_dev = json.loads(curl_text(MODELS_DEV))
    zen_models = models_dev.get("opencode", {}).get("models", {})
    global_index = {}
    for provider in models_dev.values():
        for mid, m in (provider.get("models") or {}).items():
            global_index.setdefault(mid, m)

    def meta_for(model_id):
        return zen_models.get(model_id) or global_index.get(model_id) or {}

    entries = []
    skipped = []
    for name, model_id in endpoints:
        if model_id in IMAGE_MODELS or model_id.endswith("-decision") or model_id.startswith("jev-"):
            skipped.append((model_id, "not-chat"))
            continue
        if (
            re.search(r"free", model_id, re.I)
            or re.search(r"free", name, re.I)
            or model_id in FREE_STEALTH
        ):
            skipped.append((model_id, "free"))
            continue
        if base_name(name) in deprecated_names:
            skipped.append((model_id, "deprecated"))
            continue

        meta = meta_for(model_id)
        limits = meta.get("limit") or {}
        context = limits.get("context")
        output = limits.get("output")
        modalities_in = (meta.get("modalities") or {}).get("input") or ["text"]
        is_embedding = "embedding" in model_id or model_id in embed_prices or "embed" in model_id

        if is_embedding:
            input_rate = embed_prices.get(base_name(name))
            output_rate = 0
            if input_rate is None:
                cost = meta.get("cost") or {}
                input_rate = cost.get("input")
        else:
            prices = chat_prices.get(base_name(name))
            if prices:
                input_rate, output_rate = prices
            else:
                cost = meta.get("cost") or {}
                input_rate, output_rate = cost.get("input"), cost.get("output")

        if input_rate is None or output_rate is None:
            skipped.append((model_id, "no-price"))
            continue

        family = family_for(model_id)
        tier = tier_for(model_id, input_rate)
        if is_embedding:
            tier = "specialist"

        caps = []
        if meta.get("reasoning"):
            caps.append("reasoning")
        coding_families = {"ANTHROPIC", "OPENAI", "DEEPSEEK", "ZHIPU", "MOONSHOT", "QWEN", "XAI", "GOOGLE"}
        if not is_embedding and (
            any(k in model_id for k in ("codex", "coder", "code", "build"))
            or family in coding_families
        ):
            caps.append("code")
        if "image" in modalities_in:
            caps.append("vision")
        if tier == "fast":
            caps.append("fast")
        if context and context >= 400_000:
            caps.append("longctx")
        if is_embedding:
            caps = []

        cap_tags = {
            "reasoning": "Reasoning",
            "code": "Code",
            "vision": "Vision",
            "fast": "Fast",
            "longctx": "Long context",
        }
        tags = [cap_tags[c] for c in caps]
        if is_embedding:
            tags = ["Embeddings", "Search"]
        elif context:
            ctx_tag = "1M ctx" if context >= 1_000_000 else f"{round(context / 1000)}K ctx"
            if ctx_tag not in tags:
                tags.append(ctx_tag)
        tags = tags[:4]

        mod_labels = {
            "text": "Text",
            "image": "Image",
            "video": "Video",
            "audio": "Audio",
            "pdf": "PDF",
        }
        modalities = [mod_labels.get(m, m.title()) for m in modalities_in]

        latency = {"flagship": "1.5 s", "specialist": "1.1 s", "balanced": "0.9 s", "fast": "0.4 s"}[tier]
        ctx_fmt = f"{context:,}" if context else "—"
        desc = f"{name} via OpenCode Zen with {ctx_fmt} token context."
        if is_embedding:
            desc = f"{name} via OpenCode Zen for semantic search and retrieval."

        entries.append(
            {
                "id": model_id,
                "name": meta.get("name") or name,
                "family": family,
                "tier": tier,
                "desc": desc,
                "context": ctx_fmt,
                "output": "—" if is_embedding else (f"{output:,}" if output else "—"),
                "inputRate": input_rate,
                "outputRate": output_rate,
                "latency": latency,
                "modalities": modalities,
                "caps": caps,
                "tags": tags,
                "featured": model_id in FEATURED_ORDER,
            }
        )

    featured = [e for e in entries if e["id"] in FEATURED_ORDER]
    featured.sort(key=lambda e: FEATURED_ORDER.index(e["id"]))
    rest = [e for e in entries if e["id"] not in FEATURED_ORDER]
    ordered = featured + rest

    def js_num(v):
        return ("%.10f" % v).rstrip("0").rstrip(".") if isinstance(v, float) else str(v)

    def js_str(s):
        return json.dumps(s, ensure_ascii=False)

    lines = ["export const MODELS = ["]
    for e in ordered:
        lines.append("  {")
        lines.append(f"    id: {js_str(e['id'])},")
        lines.append(f"    name: {js_str(e['name'])},")
        lines.append(f"    family: {js_str(e['family'])},")
        lines.append(f"    tier: {js_str(e['tier'])},")
        if e["featured"]:
            lines.append("    featured: true,")
        lines.append(f"    desc: {js_str(e['desc'])},")
        lines.append(f"    context: {js_str(e['context'])},")
        lines.append(f"    output: {js_str(e['output'])},")
        lines.append(f"    inputRate: {js_num(e['inputRate'])},")
        lines.append(f"    outputRate: {js_num(e['outputRate'])},")
        lines.append(f"    latency: {js_str(e['latency'])},")
        lines.append("    modalities: [" + ", ".join(js_str(m) for m in e["modalities"]) + "],")
        lines.append("    caps: [" + ", ".join(js_str(c) for c in e["caps"]) + "],")
        lines.append("    tags: [" + ", ".join(js_str(t) for t in e["tags"]) + "],")
        lines.append("  },")
    lines.append("];")

    src = open(DATA_JS).read()
    start = src.index("export const MODELS = [")
    end = src.index("\n];", start) + len("\n];")
    src = src[:start] + "\n".join(lines) + src[end:]
    open(DATA_JS, "w").write(src)

    print(f"wrote {len(ordered)} models ({len(featured)} featured) to src/data.js")
    for model_id, why in skipped:
        print(f"  skipped {model_id} ({why})")


if __name__ == "__main__":
    main()
