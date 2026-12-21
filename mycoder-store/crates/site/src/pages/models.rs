//! Model catalog page: every model, every price bracket.

use axum::extract::{Extension, Query, State};
use axum::response::{Html, Json};
use serde::Deserialize;
use serde_json::json;

use mycoder_catalog::{format_context, format_rate, Catalog, Model, PriceTier};

use crate::html::esc;
use crate::i18n::Lang;
use crate::layout::{PageMeta, Theme};
use crate::pages::{backdrop, families, page, section_head, SharedState};

#[derive(Deserialize, Default)]
pub struct ModelsQuery {
    filter: Option<String>,
}

const FILTERS: &[(&str, &str)] = &[
    ("all", "All"),
    ("reasoning", "Reasoning"),
    ("code", "Code"),
    ("vision", "Vision"),
    ("fast", "Low latency"),
    ("longctx", "Long context"),
];

const CHEVRON: &str = r#"<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m6 9 6 6 6-6" /></svg>"#;

fn active_filter(raw: Option<&str>) -> &'static str {
    let key = raw.unwrap_or("all");
    FILTERS
        .iter()
        .find(|(id, _)| *id == key)
        .map(|(id, _)| *id)
        .unwrap_or("all")
}

fn matches(model: &Model, filter: &str) -> bool {
    filter == "all" || model.caps.iter().any(|cap| cap == filter)
}

fn count(catalog: &Catalog, filter: &str) -> usize {
    catalog.models.iter().filter(|m| matches(m, filter)).count()
}

fn rate_text(model: &Model) -> String {
    let tier = model.headline();
    if tier.output > 0.0 {
        format!("{} in / {} out", format_rate(tier.input), format_rate(tier.output))
    } else {
        format!("{} in", format_rate(tier.input))
    }
}

fn tier_row(label: &str, tier: &PriceTier) -> String {
    let cached_read = tier.cached_read.map(format_rate).unwrap_or_else(|| "—".into());
    let cached_write = tier.cached_write.map(format_rate).unwrap_or_else(|| "—".into());
    format!(
        r#"<tr><td>{}</td><td>{}</td><td>{}</td><td>{cached_read}</td><td>{cached_write}</td></tr>"#,
        esc(label),
        format_rate(tier.input),
        if tier.output > 0.0 { format_rate(tier.output) } else { "—".into() }
    )
}

fn tier_table(model: &Model) -> String {
    if model.tiers.len() < 2 {
        return String::new();
    }
    let rows = model
        .tiers
        .iter()
        .enumerate()
        .map(|(index, tier)| {
            let label = tier
                .label
                .clone()
                .unwrap_or_else(|| if index == 0 { "Base".into() } else { "Higher context".into() });
            tier_row(&label, tier)
        })
        .collect::<String>();
    format!(
        r#"<div class="nv-tier-wrap">
  <p class="nv-tier-title">Price by context size</p>
  <table class="nv-tier-table">
    <thead><tr><th>Context</th><th>Input</th><th>Output</th><th>Cached read</th><th>Cached write</th></tr></thead>
    <tbody>{rows}</tbody>
  </table>
</div>"#
    )
}

fn spec(label: &str, value: &str) -> String {
    spec_raw(label, &esc(value))
}

fn spec_raw(label: &str, html: &str) -> String {
    format!(
        r#"<div class="nv-vitem__spec"><dt><span>{}</span></dt><dd>{html}</dd></div>"#,
        esc(label)
    )
}
/// A money spec the live price script can rewrite in place.
fn spec_priced(label: &str, key: &str, value: Option<f64>) -> String {
    let text = value
        .map(|v| format!("{} / 1M", format_rate(v)))
        .unwrap_or_else(|| "—".into());
    format!(
        r#"<div class="nv-vitem__spec"><dt><span>{}</span></dt><dd data-spec="{key}">{text}</dd></div>"#,
        esc(label)
    )
}

fn model_item(model: &Model) -> String {
    let tier = model.headline();
    let context = model
        .context
        .map(|c| format!("{} tokens", format_context(Some(c))))
        .unwrap_or_else(|| "—".into());
    let output = model
        .output
        .map(|c| format!("{} tokens", format_context(Some(c))))
        .unwrap_or_else(|| "—".into());
    let caps = model
        .tags
        .iter()
        .map(|tag| format!(r#"<span class="nv-tag">{}</span>"#, esc(tag)))
        .collect::<String>();

    let specs = [
        spec("Context window", &context),
        spec("Max output", &output),
        spec_priced("Input price", "input", Some(tier.input)),
        spec_priced("Output price", "output", (tier.output > 0.0).then_some(tier.output)),
        spec_priced("Cached read", "cached_read", tier.cached_read),
        spec_priced("Cached write", "cached_write", tier.cached_write),
        spec("Modalities", &model.modalities.join(" · ")),
        spec("Tier", &model.tier),
        spec_raw("Capabilities", &caps),
    ]
    .join("");

    format!(
        r#"<details class="nv-vitem" data-model="{}">
  <summary class="nv-vitem__head">
    {}
    <span class="nv-vitem__main">
      <span class="nv-vitem__title">{}</span>
      <span class="nv-vitem__subtitle">{} · {} context</span>
    </span>
    <span class="nv-vitem__append">
      <span class="nv-vitem__price"><span data-price-pair>{}</span><small>per 1M</small></span>
      <span class="nv-vitem__chev">{CHEVRON}</span>
    </span>
  </summary>
  <div class="nv-vitem__panel">
    <p class="nv-vitem__desc">{}</p>
    <dl class="nv-vitem__specs">{specs}</dl>
    {}
    <div class="nv-vitem__actions">
      <a class="nv-btn nv-btn--primary nv-vitem__action" href="/buy">Buy tokens</a>
      <a class="nv-btn nv-btn--quiet nv-vitem__action" href="/check">Check a key</a>
    </div>
  </div>
</details>"#,
        esc(&model.id),
        families::family_tile(&model.family),
        esc(&model.name),
        esc(families::family_label(&model.family)),
        esc(&format_context(model.context)),
        rate_text(model),
        esc(&model.desc),
        tier_table(model),
    )
}

pub async fn models(
    Extension(theme): Extension<Theme>,
    Extension(lang): Extension<Lang>,
    State(state): State<SharedState>,
    Query(query): Query<ModelsQuery>,
) -> Html<String> {
    let catalog = state.catalog.snapshot();
    let filter = active_filter(query.filter.as_deref());

    let chips = FILTERS
        .iter()
        .map(|(id, label)| {
            let active = *id == filter;
            let href = if *id == "all" { "/models".to_string() } else { format!("/models?filter={id}") };
            let current = if active { r#" aria-current="page""# } else { "" };
            format!(
                r#"<a class="nv-chip{}" href="{href}"{current}>{label} <span class="nv-chip__count">{}</span></a>"#,
                if active { " is-active" } else { "" },
                count(&catalog, id)
            )
        })
        .collect::<String>();

    let visible: Vec<&Model> = catalog.models.iter().filter(|m| matches(m, filter)).collect();

    let mut families_order: Vec<&str> = Vec::new();
    for model in &visible {
        if !families_order.contains(&model.family.as_str()) {
            families_order.push(model.family.as_str());
        }
    }

    let mut groups = String::new();
    for family in families_order.iter() {
        let items: Vec<&Model> = visible.iter().copied().filter(|m| m.family == *family).collect();
        let min_rate = items
            .iter()
            .map(|m| m.input_rate())
            .fold(f64::INFINITY, f64::min);
        // Groups start collapsed; only a filtered view opens them up front.
        let open = if filter != "all" { " open" } else { "" };
        groups.push_str(&format!(
            r#"<details class="nv-vgroup"{open}>
  <summary class="nv-vgroup__head">
    {}
    <span class="nv-vgroup__title">{}</span>
    <span class="nv-vgroup__count">{} model{}</span>
    <span class="nv-vgroup__append">
      <span class="nv-vgroup__from">from {} / 1M</span>
      <span class="nv-vgroup__chev">{CHEVRON}</span>
    </span>
  </summary>
  <div class="nv-vgroup__body">{}</div>
</details>"#,
            families::family_tile(family),
            esc(families::family_label(family)),
            items.len(),
            if items.len() == 1 { "" } else { "s" },
            format_rate(min_rate),
            items.iter().map(|m| model_item(m)).collect::<String>(),
        ));
    }

    let content = format!(
        r#"<section class="nv-section nv-models">
  {}
  <div class="nv-shell" style="position: relative; z-index: 2">
    {}
    <div class="nv-models__toolbar">
      <div class="nv-chips" role="group" aria-label="Filter models by capability">{chips}</div>
      <p class="nv-models__count">Showing <b>{}</b> of <b>{}</b> models</p>
    </div>
    <p class="nv-price-status" data-price-status role="status" aria-live="polite">Цены на момент открытия страницы</p>
    <div class="nv-vlist" role="list" aria-label="All models">{groups}</div>
  </div>
</section>"#,
        backdrop(theme, "/assets/media/models-light.jpg", "/assets/media/models.jpg"),
        section_head(
            "The Models",
            "Every model.<br /><span class=\"nv-accent\">Every price.</span>",
            "Rates per 1M tokens exactly as billed: input, output, cached read and cached write. Open a model for context tiers and limits."
        ),
        visible.len(),
        catalog.models.len()
    );

    let meta = PageMeta {
        title: "Models — myCoder",
        description: "The full myCoder model catalog with per-1M input, output, cached read and cached write rates.",
        path: "/models",
        route: "models",
    };
    page(&meta, theme, lang, "/models", content)
}

/// `GET /api/prices.json` - the live rates the catalog page refreshes from.
pub async fn prices_json(State(state): State<SharedState>) -> Json<serde_json::Value> {
    let catalog = state.catalog.snapshot();
    let models = catalog
        .models
        .iter()
        .map(|model| {
            let tier = model.headline();
            (
                model.id.clone(),
                json!({
                    "input": tier.input,
                    "output": tier.output,
                    "cached_read": tier.cached_read,
                    "cached_write": tier.cached_write,
                }),
            )
        })
        .collect::<serde_json::Map<String, serde_json::Value>>();
    Json(json!({ "generated_at": catalog.generated_at, "models": models }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn filter_falls_back_to_all() {
        assert_eq!(active_filter(None), "all");
        assert_eq!(active_filter(Some("nope")), "all");
        assert_eq!(active_filter(Some("vision")), "vision");
    }

    #[test]
    fn every_model_matches_all_and_counts_add_up() {
        let catalog = mycoder_catalog::catalog();
        assert_eq!(count(catalog, "all"), catalog.models.len());
        for (filter, _) in FILTERS.iter().skip(1) {
            assert!(count(catalog, filter) <= catalog.models.len());
        }
    }
}
