//! Regenerates the embedded myCoder model catalog from the LiveLLM public
//! model explorer and rate card.
//!
//! The explorer ships a JSON payload (`#ms-data`) with every model, its live
//! price and its capability keywords; the pricing page carries the context
//! window per model id. This tool is pure Rust, no interpreter.
//!
//! Usage (from the workspace root):
//!   cargo run -p catalog-sync
//!   cargo run -p catalog-sync -- --out path.json --extra extra.json

use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

use anyhow::{Context, Result};
use mycoder_catalog::{Catalog, Model, PriceTier};
use regex::Regex;
use serde::Deserialize;
use serde_json::Value;

const MODELS_PAGE: &str = "https://livellmapi.com/models/";
const PRICING_PAGE: &str = "https://livellmapi.com/pricing/";
const OPENROUTER_MODELS: &str = "https://openrouter.ai/api/v1/models";
const COMPETITOR_RATE_CARD: &str = "https://opencode.ai/docs/zen/";
pub const DEFAULT_OUT: &str = "crates/catalog/data/catalog.json";
pub const DEFAULT_EXTRA: &str = "crates/catalog/data/extra_models.json";
/// LiveLLM's prompt cache reads are billed at 0.1x the input rate.
const CACHED_READ_FACTOR: f64 = 0.1;

/// Popularity-aware resale margin. The explorer is ranked, so the top of the
/// list is what people actually reach for: keep those sharp. The long tail is
/// not worth discounting, so it carries a higher margin.
pub fn markup_percent(rank: usize) -> f64 {
    if rank < 40 {
        8.0
    } else if rank < 150 {
        12.0
    } else {
        16.0
    }
}

fn marked_up(rate: f64, percent: f64) -> f64 {
    let value = rate * (1.0 + percent / 100.0);
    (value * 1_000_000.0).round() / 1_000_000.0
}

fn fetch(url: &str) -> Result<String> {
    let mut response = ureq::get(url)
        .call()
        .with_context(|| format!("GET {url}"))?;
    response
        .body_mut()
        .read_to_string()
        .with_context(|| format!("read body of {url}"))
}

pub fn arg_value(args: &[String], flag: &str) -> Option<String> {
    args.iter()
        .position(|a| a == flag)
        .and_then(|i| args.get(i + 1))
        .cloned()
}
fn unescape_html(input: &str) -> String {
    let mut out = input
        .replace("&amp;", "&")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&apos;", "'")
        .replace("&nbsp;", " ");

    let re = Regex::new(r"&#(x?[0-9a-fA-F]+);").unwrap();
    out = re
        .replace_all(&out, |caps: &regex::Captures| {
            let raw = &caps[1];
            let code = match raw.strip_prefix('x').or_else(|| raw.strip_prefix('X')) {
                Some(hex) => u32::from_str_radix(hex, 16).ok(),
                None => raw.parse::<u32>().ok(),
            };
            code.and_then(char::from_u32)
                .map(String::from)
                .unwrap_or_else(|| caps[0].to_string())
        })
        .into_owned();
    out
}

fn strip_tags(fragment: &str) -> String {
    let block = Regex::new(r"</(?:td|th|tr|p|li|h\d|div|span|a)>").unwrap();
    let tag = Regex::new(r"<[^>]+>").unwrap();
    let spaced = block.replace_all(fragment, " ");
    let plain = tag.replace_all(&spaced, "");
    let unescaped = unescape_html(&plain);
    unescaped.split_whitespace().collect::<Vec<_>>().join(" ")
}

type Table = Vec<Vec<String>>;

fn parse_tables(html: &str) -> Vec<Table> {
    let table_re = Regex::new(r"(?s)<table[^>]*>(.*?)</table>").unwrap();
    let row_re = Regex::new(r"(?s)<tr[^>]*>(.*?)</tr>").unwrap();
    let cell_re = Regex::new(r"(?s)<t[dh][^>]*>(.*?)</t[dh]>").unwrap();

    let mut tables = Vec::new();
    for table_caps in table_re.captures_iter(html) {
        let mut rows = Vec::new();
        for row_caps in row_re.captures_iter(&table_caps[1]) {
            let cells: Vec<String> = cell_re
                .captures_iter(&row_caps[1])
                .map(|c| strip_tags(&c[1]))
                .collect();
            if !cells.is_empty() {
                rows.push(cells);
            }
        }
        if !rows.is_empty() {
            tables.push(rows);
        }
    }
    tables
}

fn last_money(cell: &str) -> Option<f64> {
    let re = Regex::new(r"\$([0-9]+(?:\.[0-9]+)?)").unwrap();
    re.captures_iter(cell)
        .last()
        .and_then(|c| c[1].parse().ok())
}

fn base_name(name: &str) -> String {
    let re = Regex::new(r"\(.*?\)").unwrap();
    let stripped = re.replace_all(name, "");
    stripped.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// JSON payload embedded by the model explorer.
#[derive(Debug, Deserialize)]
struct ExplorerModel {
    /// Display name.
    n: String,
    /// Link, `/models/{id}`.
    h: String,
    /// Search keywords: category, provider, capabilities.
    k: String,
    /// Price string, `$in / $out` or a single `$rate`.
    p: String,
    /// Non-empty category label for non-chat models.
    #[serde(default)]
    c: String,
    #[serde(default)]
    l: String,
}

fn extract_ms_data(html: &str) -> Result<String> {
    let re = Regex::new(r#"(?s)<script type="application/json" id="ms-data">(.*?)</script>"#)
        .unwrap();
    let caps = re
        .captures(html)
        .ok_or_else(|| anyhow::anyhow!("ms-data payload not found"))?;
    Ok(caps[1].to_string())
}

fn model_id(href: &str) -> String {
    href.trim_start_matches("/models/").trim_matches('/').to_string()
}

/// All money amounts in a price string, in order.
fn money_values(text: &str) -> Vec<f64> {
    let re = Regex::new(r"\$([0-9]+(?:\.[0-9]+)?)").unwrap();
    re.captures_iter(text)
        .filter_map(|c| c[1].parse::<f64>().ok())
        .collect()
}

/// Input and output rate from a `$in / $out` or single-rate string.
fn split_rates(text: &str) -> Option<(f64, f64)> {
    let values = money_values(text);
    match values.as_slice() {
        [only] => Some((*only, 0.0)),
        [input, output, ..] => Some((*input, *output)),
        [] => None,
    }
}

fn parse_context(text: &str) -> Option<u64> {
    let re = Regex::new(r"^([0-9]+(?:\.[0-9]+)?)([KM])$").unwrap();
    let caps = re.captures(text.trim())?;
    let amount: f64 = caps[1].parse().ok()?;
    let multiplier = if &caps[2] == "K" { 1_000.0 } else { 1_000_000.0 };
    Some((amount * multiplier).round() as u64)
}

/// First table after a marker, context windows parsed from the second cell.
fn contexts_from_table(html: &str, marker: &str, out: &mut HashMap<String, u64>) {
    let Some(start) = html.find(marker) else {
        return;
    };
    let rest = &html[start..];
    let Some(table_at) = rest.find("<table") else {
        return;
    };
    let table = &rest[table_at..];
    let Some(end) = table.find("</table>") else {
        return;
    };
    let table = &table[..end];

    let row_re = Regex::new(r"(?s)<tr[^>]*>(.*?)</tr>").unwrap();
    let cell_re = Regex::new(r"(?s)<t[dh][^>]*>(.*?)</t[dh]>").unwrap();
    let id_re = Regex::new(r#"/models/([A-Za-z0-9._-]+)"#).unwrap();

    for row in row_re.captures_iter(table) {
        let row_html = &row[1];
        let Some(id) = id_re.captures(row_html).map(|c| c[1].to_string()) else {
            continue;
        };
        let cells: Vec<String> = cell_re
            .captures_iter(row_html)
            .map(|c| strip_tags(&c[1]))
            .collect();
        if let Some(context) = cells.get(1).and_then(|cell| parse_context(cell)) {
            out.entry(id).or_insert(context);
        }
    }
}

/// Provider logo file -> family key.
fn family_for(logo: &str, id: &str) -> String {
    let file = logo.rsplit('/').next().unwrap_or("");
    let slug = file
        .split('.')
        .next()
        .unwrap_or("")
        .to_lowercase();
    let family = match slug.as_str() {
        "googlegemini" | "google" => "google",
        "mistralai" => "mistral",
        "xai" => "xai",
        "zhipu" | "z-ai" => "zhipu",
        "meta" => "meta",
        "amazon" => "amazon",
        "openai" => "openai",
        "anthropic" => "anthropic",
        "qwen" => "qwen",
        "deepseek" => "deepseek",
        "cohere" => "cohere",
        "voyage" => "voyage",
        "baai" => "baai",
        "nvidia" => "nvidia",
        "microsoft" => "microsoft",
        "bytedance" => "bytedance",
        "perplexity" => "perplexity",
        "elevenlabs" => "elevenlabs",
        "huggingface" => "huggingface",
        "" => id.split('-').next().unwrap_or("unknown"),
        other => other,
    };
    family.to_uppercase()
}

/// Lowest margin we will ever take: payment processing is the floor.
const FEE_FLOOR_PERCENT: f64 = 6.0;
/// When a competitor is the ceiling, sit just under it.
const UNDERCUT: f64 = 0.99;

fn norm_id(id: &str) -> String {
    id.chars()
        .filter(|c| c.is_ascii_alphanumeric())
        .map(|c| c.to_ascii_lowercase())
        .collect()
}

fn median(values: &[f64]) -> Option<f64> {
    if values.is_empty() {
        return None;
    }
    let mut sorted = values.to_vec();
    sorted.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
    let mid = sorted.len() / 2;
    Some(if sorted.len() % 2 == 1 {
        sorted[mid]
    } else {
        (sorted[mid - 1] + sorted[mid]) / 2.0
    })
}

/// Direct competitor rates, keyed by normalised model id.
#[derive(Default)]
struct CompetitorPrices {
    opencode_in: HashMap<String, f64>,
    opencode_out: HashMap<String, f64>,
    openrouter_in: HashMap<String, Vec<f64>>,
    openrouter_out: HashMap<String, Vec<f64>>,
}

impl CompetitorPrices {
    fn ceiling(&self, id: &str, input: bool) -> Option<f64> {
        let key = norm_id(id);
        let (openrouter, exact) = if input {
            (&self.openrouter_in, self.opencode_in.get(&key).copied())
        } else {
            (&self.openrouter_out, self.opencode_out.get(&key).copied())
        };
        let routed = openrouter.get(&key).and_then(|values| median(values));
        let representative = match (exact, routed) {
            (Some(a), Some(b)) => a.min(b),
            (Some(a), None) => a,
            (None, Some(b)) => b,
            (None, None) => return None,
        };
        Some(representative * UNDERCUT)
    }

    fn matched(&self) -> usize {
        let mut ids: HashSet<&String> = self.opencode_in.keys().collect();
        ids.extend(self.openrouter_in.keys());
        ids.len()
    }
}

/// Final rate: the popularity margin, pulled down to undercut a competitor,
/// but never below the payment-fee floor.
fn capped_up(raw: f64, percent: f64, ceiling: Option<f64>) -> f64 {
    let marked = marked_up(raw, percent);
    let floor = marked_up(raw, FEE_FLOOR_PERCENT);
    match ceiling {
        Some(cap) => marked.min(cap.max(floor)),
        None => marked,
    }
}

fn collect_openrouter(json: &Value, prices: &mut CompetitorPrices) {
    let Some(data) = json.get("data").and_then(Value::as_array) else {
        return;
    };
    let to_million = |value: Option<&Value>| {
        value
            .and_then(Value::as_str)
            .and_then(|s| s.parse::<f64>().ok())
            .map(|n| n * 1_000_000.0)
    };
    for item in data {
        let id = item.get("id").and_then(Value::as_str).unwrap_or_default();
        let key = norm_id(id.rsplit('/').next().unwrap_or(id));
        let input = to_million(item.pointer("/pricing/prompt"));
        let output = to_million(item.pointer("/pricing/completion"));
        if let (Some(input), Some(output)) = (input, output) {
            if input > 0.0 && output > 0.0 {
                prices.openrouter_in.entry(key.clone()).or_default().push(input);
                prices.openrouter_out.entry(key).or_default().push(output);
            }
        }
    }
}

/// The competitor rate card is the same table shape the old catalog used:
/// an endpoint table (name -> id) and a pricing table (name -> rates).
fn collect_opencode(html: &str, prices: &mut CompetitorPrices) {
    let tables = parse_tables(html);
    let mut endpoints: Vec<(String, String)> = Vec::new();
    let mut chat: HashMap<String, (f64, f64)> = HashMap::new();
    let mut embed: HashMap<String, f64> = HashMap::new();
    let mut deprecated: HashSet<String> = HashSet::new();

    for rows in &tables {
        let header: Vec<String> = rows[0].iter().map(|c| c.to_lowercase()).collect();
        if header.iter().any(|c| c.contains("model id")) {
            for row in rows.iter().skip(1) {
                if row.len() >= 2 {
                    endpoints.push((row[0].clone(), row[1].clone()));
                }
            }
        } else if header.len() >= 3
            && header[0] == "model"
            && header[1] == "input"
            && header[2] == "output"
        {
            for row in rows.iter().skip(1) {
                if row.len() < 3 || row[0].contains("(>") {
                    continue;
                }
                if let (Some(input), Some(output)) = (last_money(&row[1]), last_money(&row[2])) {
                    chat.insert(base_name(&row[0]), (input, output));
                }
            }
        } else if header.len() == 2 && header[0] == "model" && header[1] == "input" {
            for row in rows.iter().skip(1) {
                if let Some(input) = row.get(1).and_then(|cell| last_money(cell)) {
                    embed.insert(base_name(&row[0]), input);
                }
            }
        } else if header.len() >= 2 && header[0] == "model" && header[1].starts_with("deprecation")
        {
            for row in rows.iter().skip(1) {
                if !row.is_empty() {
                    deprecated.insert(base_name(&row[0]));
                }
            }
        }
    }

    for (name, id) in endpoints {
        let base = base_name(&name);
        if deprecated.contains(&base) {
            continue;
        }
        let key = norm_id(&id);
        if let Some((input, output)) = chat.get(&base) {
            prices.opencode_in.insert(key.clone(), *input);
            prices.opencode_out.insert(key, *output);
        } else if let Some(input) = embed.get(&base) {
            prices.opencode_in.insert(key, *input);
        }
    }
}

/// Best-effort comparison: a failed fetch never blocks a catalog refresh.
fn fetch_competitors() -> CompetitorPrices {
    let mut prices = CompetitorPrices::default();
    match fetch(OPENROUTER_MODELS) {
        Ok(body) => match serde_json::from_str::<Value>(&body) {
            Ok(json) => collect_openrouter(&json, &mut prices),
            Err(err) => eprintln!("competitor: OpenRouter JSON failed: {err}"),
        },
        Err(err) => eprintln!("competitor: OpenRouter fetch failed: {err}"),
    }
    match fetch(COMPETITOR_RATE_CARD) {
        Ok(html) => collect_opencode(&html, &mut prices),
        Err(err) => eprintln!("competitor: rate card fetch failed: {err}"),
    }
    prices
}

fn tier_for(id: &str, name: &str, input_rate: f64) -> String {
    let lower = format!("{id} {name}").to_lowercase();
    if ["codex", "coder", "code"].iter().any(|k| lower.contains(k)) {
        "specialist"
    } else if ["flash", "lite", "nano", "mini", "turbo", "haiku"]
        .iter()
        .any(|k| lower.contains(k))
    {
        "fast"
    } else if input_rate >= 4.0 {
        "flagship"
    } else {
        "balanced"
    }
    .to_string()
}

fn caps_for(keywords: &str, context: Option<u64>, tier: &str) -> Vec<String> {
    let mut caps = Vec::new();
    if keywords.contains("reasoning") {
        caps.push("reasoning".to_string());
    }
    if keywords.contains("coding") || keywords.contains("tools") {
        caps.push("code".to_string());
    }
    if keywords.contains("vision") {
        caps.push("vision".to_string());
    }
    if tier == "fast" {
        caps.push("fast".to_string());
    }
    if context.is_some_and(|c| c >= 400_000) {
        caps.push("longctx".to_string());
    }
    caps
}

fn tags_for(caps: &[String], context: Option<u64>, embedding: bool) -> Vec<String> {
    if embedding {
        return vec!["Embeddings".into(), "Search".into()];
    }
    let cap_tags = [
        ("reasoning", "Reasoning"),
        ("code", "Code"),
        ("vision", "Vision"),
        ("fast", "Fast"),
        ("longctx", "Long context"),
    ];
    let mut tags: Vec<String> = caps
        .iter()
        .filter_map(|cap| {
            cap_tags
                .iter()
                .find(|(key, _)| key == cap)
                .map(|(_, label)| label.to_string())
        })
        .collect();
    if let Some(ctx) = context {
        let ctx_tag = if ctx >= 1_000_000 {
            "1M ctx".to_string()
        } else {
            format!("{}K ctx", ctx / 1000)
        };
        if !tags.contains(&ctx_tag) {
            tags.push(ctx_tag);
        }
    }
    tags.truncate(4);
    tags
}

fn today_iso() -> String {
    let secs = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let (year, month, day) = civil_from_days((secs / 86_400) as i64);
    format!("{year:04}-{month:02}-{day:02}")
}

/// Howard Hinnant's days -> civil date conversion.
fn civil_from_days(days: i64) -> (i64, u32, u32) {
    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64;
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let year = yoe as i64 + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let month = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    (year + i64::from(month <= 2), month, day)
}

fn build_catalog(
    explorer: &[ExplorerModel],
    contexts: &HashMap<String, u64>,
    competitors: &CompetitorPrices,
) -> Vec<Model> {
    let mut entries = Vec::new();
    let mut seen = HashSet::new();
    let mut featured_left = 6;
    let mut rank = 0usize;

    for item in explorer {
        let id = model_id(&item.h);
        if id.is_empty() || !seen.insert(id.clone()) {
            continue;
        }
        let keywords = item.k.to_lowercase();
        let embedding = keywords.contains("embedding");
        let chat = keywords.contains("chat & reasoning");
        if !embedding && !chat {
            continue;
        }
        /* Other media categories are not served by this token gateway. */
        if !item.c.is_empty() && item.c != "Embed" {
            continue;
        }

        let Some((input_raw, output_raw)) = split_rates(&item.p) else {
            continue;
        };
        if input_raw <= 0.0 && output_raw <= 0.0 {
            continue;
        }
        let percent = markup_percent(rank);
        let input = capped_up(input_raw, percent, competitors.ceiling(&id, true));
        let output = capped_up(output_raw, percent, competitors.ceiling(&id, false));
        rank += 1;

        let context = contexts.get(&id).copied();
        let tier = if embedding {
            "specialist".to_string()
        } else {
            tier_for(&id, &item.n, input)
        };
        let caps = if embedding {
            Vec::new()
        } else {
            caps_for(&keywords, context, &tier)
        };
        let tags = tags_for(&caps, context, embedding);
        let family = family_for(&item.l, &id);
        let cached_read = if embedding {
            None
        } else {
            Some((input * CACHED_READ_FACTOR * 1_000_000.0).round() / 1_000_000.0)
        };

        let featured = !embedding && featured_left > 0;
        if featured {
            featured_left -= 1;
        }

        entries.push(Model {
            id: id.clone(),
            name: item.n.clone(),
            family,
            tier,
            desc: if embedding {
                format!("{} for semantic search and retrieval.", item.n)
            } else {
                format!("{} language model routed through the myCoder gateway.", item.n)
            },
            context,
            output: None,
            modalities: if keywords.contains("vision") {
                vec!["Text".into(), "Image".into()]
            } else {
                vec!["Text".into()]
            },
            caps,
            tags,
            featured,
            tiers: vec![PriceTier {
                label: None,
                min_context: 0,
                max_context: None,
                input,
                output,
                cached_read,
                cached_write: None,
                upstream_input: Some(input_raw),
                upstream_output: Some(output_raw),
            }],
        });
    }

    entries
}

/// Fetches the live rate card, applies the margin and writes the catalog file.
/// Returns the number of models written.
pub fn refresh_to(out_path: &Path, extra_path: &Path) -> Result<usize> {
    let models_html = fetch(MODELS_PAGE)?;
    let pricing_html = fetch(PRICING_PAGE)?;

    let explorer: Vec<ExplorerModel> =
        serde_json::from_str(&extract_ms_data(&models_html)?).context("parse ms-data")?;

    let mut contexts = HashMap::new();
    contexts_from_table(&pricing_html, "reasoning pricing", &mut contexts);
    contexts_from_table(&pricing_html, "Embedding pricing", &mut contexts);

    let competitors = fetch_competitors();
    println!("competitor prices matched for {} models", competitors.matched());
    let mut entries = build_catalog(&explorer, &contexts, &competitors);
    /* A changed page layout parses to nothing; writing that would empty the
     * live catalog. Keep the old file instead (audit 2026-12-11, F43). */
    if entries.is_empty() {
        anyhow::bail!("the models page parsed to zero models; catalog left unchanged");
    }
    let mut seen: HashSet<String> = entries.iter().map(|m| m.id.clone()).collect();

    /* Owner-added models the sync must never drop (mercury-3 and friends). */
    if let Ok(text) = fs::read_to_string(extra_path) {
        let extras: Vec<Model> = serde_json::from_str(&text)
            .with_context(|| format!("parse {}", extra_path.display()))?;
        for model in extras {
            if seen.insert(model.id.clone()) {
                entries.push(model);
            }
        }
    }

    entries.sort_by_key(|m| !m.featured);

    let catalog = Catalog {
        generated_at: today_iso(),
        models: entries,
    };

    if let Some(parent) = out_path.parent() {
        fs::create_dir_all(parent)?;
    }
    let tmp = out_path.with_extension("json.tmp");
    fs::write(&tmp, serde_json::to_string_pretty(&catalog)? + "\n")
        .with_context(|| format!("write {}", tmp.display()))?;
    fs::rename(&tmp, out_path)
        .with_context(|| format!("rename to {}", out_path.display()))?;

    println!("wrote {} models to {}", catalog.models.len(), out_path.display());
    Ok(catalog.models.len())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rates_split_into_input_and_output() {
        assert_eq!(split_rates("$7.29 / $36.42"), Some((7.29, 36.42)));
        assert_eq!(split_rates("$0.0418 / $0"), Some((0.0418, 0.0)));
        assert_eq!(split_rates("$0.15"), Some((0.15, 0.0)));
        assert_eq!(split_rates("Free"), None);
    }

    #[test]
    fn money_values_keep_the_live_price_not_the_strikethrough() {
        assert_eq!(money_values("~~$1.40~~ $0.56"), vec![1.40, 0.56]);
    }

    #[test]
    fn context_cells_parse() {
        assert_eq!(parse_context("1M"), Some(1_000_000));
        assert_eq!(parse_context("1.05M"), Some(1_050_000));
        assert_eq!(parse_context("262K"), Some(262_000));
        assert_eq!(parse_context("128K"), Some(128_000));
        assert_eq!(parse_context("n/a"), None);
    }

    #[test]
    fn family_aliases_map_to_known_brands() {
        assert_eq!(family_for("/assets/providers/anthropic.svg", "x"), "ANTHROPIC");
        assert_eq!(family_for("/assets/providers/googlegemini.svg", "x"), "GOOGLE");
        assert_eq!(family_for("/assets/providers/mistralai.svg", "x"), "MISTRAL");
        assert_eq!(family_for("", "weird-model"), "WEIRD");
    }

    #[test]
    fn ids_come_from_the_model_link() {
        assert_eq!(model_id("/models/claude-opus-5.5"), "claude-opus-5.5");
        assert_eq!(model_id("/models/qwen3-embedding-8b/"), "qwen3-embedding-8b");
    }

    #[test]
    fn ms_data_is_extracted_from_the_explorer_page() {
        let html = r#"<script type="application/json" id="ms-data">[{"n":"A","h":"/models/a","k":"chat chat & reasoning","p":"$1 / $2"}]</script>"#;
        let json = extract_ms_data(html).unwrap();
        let parsed: Vec<ExplorerModel> = serde_json::from_str(&json).unwrap();
        assert_eq!(parsed[0].n, "A");
        assert_eq!(model_id(&parsed[0].h), "a");
    }

    #[test]
    fn catalog_keeps_chat_and_embeddings_only() {
        let explorer = vec![
            ExplorerModel { n: "Chat".into(), h: "/models/chat".into(), k: "chat & reasoning tools".into(), p: "$1 / $2".into(), c: String::new(), l: "/assets/providers/openai.svg".into() },
            ExplorerModel { n: "Embed".into(), h: "/models/embed".into(), k: "embedding embeddings".into(), p: "$0.1".into(), c: "Embed".into(), l: "/assets/providers/cohere.svg".into() },
            ExplorerModel { n: "Voice".into(), h: "/models/voice".into(), k: "speech text-to-speech".into(), p: "$5".into(), c: "TTS".into(), l: "/assets/providers/elevenlabs.svg".into() },
            ExplorerModel { n: "Image".into(), h: "/models/image".into(), k: "image image generation".into(), p: "$0.04".into(), c: "Image".into(), l: "/assets/providers/openai.svg".into() },
        ];
        let mut contexts = HashMap::new();
        contexts.insert("chat".to_string(), 1_000_000);
        let catalog = build_catalog(&explorer, &contexts, &CompetitorPrices::default());
        assert_eq!(catalog.len(), 2);
        assert_eq!(catalog[0].id, "chat");
        assert_eq!(catalog[0].context, Some(1_000_000));
        assert_eq!(catalog[1].id, "embed");
        assert_eq!(catalog[1].tiers[0].output, 0.0);
    }

    #[test]
    fn markup_is_cheapest_on_popular_models() {
        assert_eq!(markup_percent(0), 8.0);
        assert_eq!(markup_percent(39), 8.0);
        assert_eq!(markup_percent(40), 12.0);
        assert_eq!(markup_percent(149), 12.0);
        assert_eq!(markup_percent(150), 16.0);
    }

    #[test]
    fn markup_scales_rates_and_cache() {
        assert_eq!(marked_up(1.0, 12.0), 1.12);
        assert_eq!(marked_up(1.0, 8.0), 1.08);
        assert_eq!(marked_up(0.0418, 16.0), 0.048488);
        let explorer = vec![ExplorerModel {
            n: "Chat".into(),
            h: "/models/chat".into(),
            k: "chat & reasoning".into(),
            p: "$1 / $2".into(),
            c: String::new(),
            l: "/assets/providers/openai.svg".into(),
        }];
        let catalog = build_catalog(&explorer, &HashMap::new(), &CompetitorPrices::default());
        let tier = &catalog[0].tiers[0];
        assert_eq!(tier.input, 1.08);
        assert_eq!(tier.output, 2.16);
        assert_eq!(tier.cached_read, Some(0.108));
    }

    #[test]
    fn ids_normalise_across_gateways() {
        assert_eq!(norm_id("claude-opus-4.5"), norm_id("claude-opus-4-5"));
        assert_eq!(norm_id("GPT-5.3-Codex"), norm_id("gpt-5.3-codex"));
    }

    #[test]
    fn competitor_ceiling_takes_the_lower_of_both_sources() {
        let mut prices = CompetitorPrices::default();
        prices.opencode_in.insert("model".into(), 2.0);
        prices.openrouter_in.insert("model".into(), vec![1.0, 3.0, 5.0]);
        // min(exact 2.0, OpenRouter median 3.0) * 0.99
        assert_eq!(prices.ceiling("model", true), Some(1.98));
        assert_eq!(prices.ceiling("model", false), None);
    }

    #[test]
    fn capped_price_stays_between_the_fee_floor_and_the_markup() {
        // raw $1, 20% markup -> $1.20, 6% floor -> $1.06
        assert_eq!(capped_up(1.0, 20.0, None), 1.2);
        assert_eq!(capped_up(1.0, 20.0, Some(1.5)), 1.2);
        assert_eq!(capped_up(1.0, 20.0, Some(1.1)), 1.1);
        assert_eq!(capped_up(1.0, 20.0, Some(0.5)), 1.06);
    }

    #[test]
    fn openrouter_prices_are_collected_per_model() {
        let json: Value = serde_json::from_str(
            r#"{"data":[{"id":"vendor/a-model","pricing":{"prompt":"0.000001","completion":"0.000002"}},{"id":"vendor/free","pricing":{"prompt":"0","completion":"0"}}]}"#,
        )
        .unwrap();
        let mut prices = CompetitorPrices::default();
        collect_openrouter(&json, &mut prices);
        assert_eq!(prices.openrouter_in.get("amodel"), Some(&vec![1.0]));
        assert!(!prices.openrouter_in.contains_key("free"));
    }

    #[test]
    fn competitor_rate_card_is_parsed() {
        let html = r#"
          <table><tr><th>Model</th><th>Model ID</th></tr>
            <tr><td>Test Model</td><td>test-model-1</td></tr></table>
          <table><tr><th>Model</th><th>Input</th><th>Output</th></tr>
            <tr><td>Test Model (≤ 100K tokens)</td><td>$1.00</td><td>$2.00</td></tr></table>
        "#;
        let mut prices = CompetitorPrices::default();
        collect_opencode(html, &mut prices);
        assert_eq!(prices.opencode_in.get("testmodel1"), Some(&1.0));
        assert_eq!(prices.opencode_out.get("testmodel1"), Some(&2.0));
    }

    #[test]
    fn civil_dates_round_trip_known_days() {
        assert_eq!(civil_from_days(0), (1970, 1, 1));
        assert_eq!(civil_from_days(19_723), (2024, 1, 1));
    }
}
