//! Pricing: balance top-ups, the full rate card, the cost estimator and the
//! balance-to-requests calculator. There are no subscription plans.

use axum::extract::{Extension, Query, State};
use axum::response::Html;
use serde::Deserialize;

use mycoder_catalog::{format_micro_usd, format_rate, Model, TokenUsage};

use crate::html::esc;
use crate::i18n::Lang;
use crate::layout::{PageMeta, Theme};
use crate::pages::{backdrop, page, section_head, SharedState};

#[derive(Deserialize, Default)]
pub struct PricingQuery {
    model: Option<String>,
    tokens: Option<String>,
    requests: Option<String>,
    bal: Option<String>,
    bal_model: Option<String>,
    bal_tokens: Option<String>,
    bal_cached: Option<String>,
}

const ARROW: &str = r#"<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" aria-hidden="true"><path d="M5 12h14M13 6l6 6-6 6"/></svg>"#;

fn estimator_model<'a>(models: &'a [Model], id: Option<&str>) -> &'a Model {
    id.and_then(|id| models.iter().find(|m| m.id == id))
        .or_else(|| models.iter().find(|m| !m.is_embedding()))
        .unwrap_or(&models[0])
}

fn estimate(model: &Model, tokens: u64, requests: u64) -> (i64, i64) {
    /* 70/30 prompt/completion split, matching a typical chat workload. */
    let prompt = tokens * 7 / 10;
    let completion = tokens - prompt;
    let usage = TokenUsage {
        prompt_tokens: prompt,
        completion_tokens: completion,
        ..Default::default()
    };
    let per_request = model.cost_micro_usd(&usage);
    let total = (per_request as i128 * requests as i128).min(i64::MAX as i128) as i64;
    (per_request, total)
}

/// Exact dollar text to micro-USD: `10` -> 10_000_000, `$0.042` -> 42_000.
fn parse_usd_micro(input: &str) -> Option<i64> {
    let cleaned = input.trim().trim_start_matches('$').replace(',', "");
    if cleaned.is_empty() {
        return None;
    }
    let (whole, frac) = cleaned.split_once('.').unwrap_or((cleaned.as_str(), ""));
    let whole: i64 = if whole.is_empty() { 0 } else { whole.parse().ok()? };
    if whole < 0 {
        return None;
    }
    let mut frac = frac.to_string();
    if frac.len() > 6 {
        frac.truncate(6);
    }
    while frac.len() < 6 {
        frac.push('0');
    }
    let frac: i64 = if frac.is_empty() { 0 } else { frac.parse().ok()? };
    Some(whole * 1_000_000 + frac)
}

fn requests_for(balance_micro: i64, cost_micro: i64) -> u64 {
    if cost_micro <= 0 || balance_micro <= 0 {
        return 0;
    }
    (balance_micro as u128 / cost_micro as u128).min(u64::MAX as u128) as u64
}

fn format_count(value: u64) -> String {
    let digits = value.to_string();
    let mut out = String::with_capacity(digits.len() + digits.len() / 3);
    for (index, ch) in digits.chars().enumerate() {
        if index > 0 && (digits.len() - index).is_multiple_of(3) {
            out.push(',');
        }
        out.push(ch);
    }
    out
}

fn pack(amount: u64) -> String {
    format!(
        r#"<article class="nv-plan">
  <h3 class="nv-plan__name">${amount}</h3>
  <p class="nv-plan__audience">One-time top-up</p>
  <div class="nv-plan__price"><span class="nv-plan__amount">${amount}</span><span class="nv-plan__unit">balance</span></div>
  <p class="nv-plan__note">Adds ${amount} of credit to your balance. Spent per request at the model's published rate.</p>
  <a class="nv-btn nv-btn--ghost nv-plan__cta" href="/buy?amount={amount}">Buy ${amount} {ARROW}</a>
</article>"#
    )
}

#[allow(clippy::too_many_arguments)]
fn calculator(
    balance_micro: i64,
    balance_raw: &str,
    model: &Model,
    model_options: &str,
    tokens: u64,
    cached_percent: u64,
    count_uncached: u64,
    count_cached: u64,
    cost_uncached: i64,
    cost_cached: i64,
    hidden: &str,
) -> String {
    format!(
        r#"<div class="nv-calc">
  <div class="nv-calc__head">
    <span class="nv-eyebrow">Balance calculator</span>
    <h3 class="nv-calc__title">How many requests fit in your balance?</h3>
  </div>
  <form method="get" action="/pricing" class="nv-calc__form">
    {hidden}
    <div class="nv-field">
      <label class="nv-field__label" for="bal">Balance (USD)</label>
      <input class="nv-input" id="bal" name="bal" type="text" inputmode="decimal" value="{balance}" />
    </div>
    <div class="nv-field">
      <label class="nv-field__label" for="bal_model">Model</label>
      <select class="nv-select" id="bal_model" name="bal_model">{model_options}</select>
    </div>
    <div class="nv-field">
      <label class="nv-field__label" for="bal_tokens">Tokens per request</label>
      <input class="nv-input" id="bal_tokens" name="bal_tokens" type="number" min="100" max="200000" step="100" value="{tokens}" />
    </div>
    <div class="nv-field">
      <label class="nv-field__label" for="bal_cached">Cached share of prompt (%)</label>
      <input class="nv-input" id="bal_cached" name="bal_cached" type="number" min="0" max="100" step="5" value="{cached_percent}" />
    </div>
    <button class="nv-btn nv-btn--primary" type="submit">Calculate {ARROW}</button>
  </form>
  <div class="nv-calc__result">
    <div class="nv-calc__cell"><span>Without caching</span><strong>{count_uncached}</strong><small>requests · {cost_uncached} each</small></div>
    <div class="nv-calc__cell"><span>With caching</span><strong>{count_cached}</strong><small>requests · {cost_cached} each</small></div>
    <p class="nv-calc__note">{balance_display} on {model_name}: a request is estimated at 70% prompt / 30% completion. Cached requests bill {cached_percent}% of prompt tokens at the cached-read rate ({cached_rate}); cache writes are not included. A model without cached pricing shows the same count in both columns.</p>
  </div>
</div>"#,
        balance = esc(balance_raw),
        balance_display = format_micro_usd(balance_micro),
        model_name = esc(&model.name),
        cached_rate = model
            .cached_read_rate()
            .map(format_rate)
            .unwrap_or_else(|| "not offered".into()),
        count_uncached = format_count(count_uncached),
        count_cached = format_count(count_cached),
        cost_uncached = format_micro_usd(cost_uncached),
        cost_cached = format_micro_usd(cost_cached),
    )
}

pub async fn pricing(
    Extension(theme): Extension<Theme>,
    Extension(lang): Extension<Lang>,
    State(state): State<SharedState>,
    Query(query): Query<PricingQuery>,
) -> Html<String> {
    let catalog = state.catalog.snapshot();
    let models = &catalog.models;
    let model = estimator_model(models, query.model.as_deref());
    let tokens: u64 = query
        .tokens
        .as_deref()
        .and_then(|s| s.parse().ok())
        .unwrap_or(4_000)
        .clamp(100, 200_000);
    let requests: u64 = query
        .requests
        .as_deref()
        .and_then(|s| s.parse().ok())
        .unwrap_or(25_000)
        .clamp(1, 2_000_000);
    let (per_request, total) = estimate(model, tokens, requests);

    let options = models
        .iter()
        .filter(|m| m.input_rate() > 0.0)
        .map(|m| {
            let selected = if m.id == model.id { " selected" } else { "" };
            format!(
                r#"<option value="{}"{selected}>{} — {} in / {} out per 1M</option>"#,
                esc(&m.id),
                esc(&m.name),
                format_rate(m.input_rate()),
                format_rate(m.output_rate())
            )
        })
        .collect::<String>();

    /* ---- balance calculator ---- */
    let balance_raw = query.bal.clone().unwrap_or_else(|| "10".to_string());
    let balance_micro = parse_usd_micro(&balance_raw).unwrap_or(10_000_000);
    let bal_model = estimator_model(models, query.bal_model.as_deref());
    let bal_tokens: u64 = query
        .bal_tokens
        .as_deref()
        .and_then(|s| s.parse().ok())
        .unwrap_or(4_000)
        .clamp(100, 200_000);
    let cached_percent: u64 = query
        .bal_cached
        .as_deref()
        .and_then(|s| s.parse().ok())
        .unwrap_or(50)
        .min(100);

    let prompt = bal_tokens * 7 / 10;
    let completion = bal_tokens - prompt;
    let cached = prompt * cached_percent / 100;
    let remaining = prompt - cached;
    let cost_uncached = bal_model.cost_micro_usd(&TokenUsage {
        prompt_tokens: prompt,
        completion_tokens: completion,
        ..Default::default()
    });
    let cost_cached = bal_model.cost_micro_usd(&TokenUsage {
        prompt_tokens: remaining,
        completion_tokens: completion,
        cached_read_tokens: cached,
        ..Default::default()
    });
    let count_uncached = requests_for(balance_micro, cost_uncached);
    let count_cached = requests_for(balance_micro, cost_cached);

    let bal_options = models
        .iter()
        .filter(|m| m.input_rate() > 0.0)
        .map(|m| {
            let selected = if m.id == bal_model.id { " selected" } else { "" };
            format!(
                r#"<option value="{}"{selected}>{} — {} in / {} out per 1M</option>"#,
                esc(&m.id),
                esc(&m.name),
                format_rate(m.input_rate()),
                format_rate(m.output_rate())
            )
        })
        .collect::<String>();

    let estimator_hidden = format!(
        r#"<input type="hidden" name="bal" value="{}" /><input type="hidden" name="bal_model" value="{}" /><input type="hidden" name="bal_tokens" value="{}" /><input type="hidden" name="bal_cached" value="{}" />"#,
        esc(&balance_raw),
        esc(&bal_model.id),
        bal_tokens,
        cached_percent
    );
    let calculator_hidden = format!(
        r#"<input type="hidden" name="model" value="{}" /><input type="hidden" name="tokens" value="{}" /><input type="hidden" name="requests" value="{}" />"#,
        esc(&model.id),
        tokens,
        requests
    );

    let calc = calculator(
        balance_micro,
        &balance_raw,
        bal_model,
        &bal_options,
        bal_tokens,
        cached_percent,
        count_uncached,
        count_cached,
        cost_uncached,
        cost_cached,
        &calculator_hidden,
    );

    let packs = [10u64, 25, 50, 100].into_iter().map(pack).collect::<String>();

    let content = format!(
        r#"<section class="nv-section nv-pricing">
  {}
  <div class="nv-shell" style="position: relative; z-index: 2">
    {}
    <div class="nv-plans">{packs}</div>

    <div class="nv-estimator">
      <form method="get" action="/pricing" class="nv-estimator__controls">
        {estimator_hidden}
        <div class="nv-field">
          <label class="nv-field__label" for="nvEstModel">Model <span class="nv-field__value">{rate}</span></label>
          <select class="nv-select" id="nvEstModel" name="model">{options}</select>
        </div>
        <div class="nv-field">
          <label class="nv-field__label" for="nvEstTokens">Tokens per request</label>
          <input class="nv-input" id="nvEstTokens" name="tokens" type="number" min="100" max="200000" step="100" value="{tokens}" />
        </div>
        <div class="nv-field">
          <label class="nv-field__label" for="nvEstRequests">Requests</label>
          <input class="nv-input" id="nvEstRequests" name="requests" type="number" min="1" max="2000000" step="1000" value="{requests}" />
        </div>
        <button class="nv-btn nv-btn--primary" type="submit">Estimate {ARROW}</button>
      </form>
      <div class="nv-estimator__result" aria-live="polite">
        <span class="nv-estimator__label">Estimated spend</span>
        <span class="nv-estimator__cost">{total}</span>
        <span class="nv-estimator__meta">{requests} requests · {per_request} per request · {name}</span>
        <span class="nv-estimator__meta">70% prompt / 30% completion at the headline rate for this model.</span>
      </div>
    </div>

    {calc}

    <p class="nv-demo-note" style="margin-top: 1.5rem">
      <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><circle cx="12" cy="12" r="9" /><path d="M12 8h.01M11 12h1v4h1" /></svg>
      <span>Prices are per 1M tokens. Cached input is billed at the cached-read rate and cache writes at the cached-write rate. Requests above a model's context threshold use that model's higher bracket. Top-up minimum is $10.</span>
    </p>
  </div>
</section>"#,
        backdrop(theme, "/assets/media/pricing-light.jpg", "/assets/media/pricing.jpg"),
        section_head(
            "The Economics",
            "Pay for tokens.<br /><span class=\"nv-accent\">Not for promises.</span>",
            "No subscription and nothing recurring. Add dollars to your balance from $10 and spend them at the published per-token rates."
        ),
        rate = format!("{} in / {} out", format_rate(model.input_rate()), format_rate(model.output_rate())),
        tokens = tokens,
        requests = requests,
        total = format_micro_usd(total),
        per_request = format_micro_usd(per_request),
        name = esc(&model.name),
    );

    let meta = PageMeta {
        title: "Pricing — myCoder",
        description: "Pay-as-you-go pricing. Top up from $10, no subscription, per-token rates for every model.",
        path: "/pricing",
        route: "pricing",
    };
    page(&meta, theme, lang, "/pricing", content)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn estimator_matches_the_catalog_cost_formula() {
        let model = estimator_model(mycoder_catalog::models(), Some("claude-opus-5"));
        let (per_request, total) = estimate(model, 4_000, 1_000);
        let usage = TokenUsage { prompt_tokens: 2_800, completion_tokens: 1_200, ..Default::default() };
        assert_eq!(per_request, model.cost_micro_usd(&usage));
        assert_eq!(total, per_request * 1_000);
    }

    #[test]
    fn unknown_model_falls_back_to_the_first_chat_model() {
        let model = estimator_model(mycoder_catalog::models(), Some("does-not-exist"));
        assert!(!model.is_embedding());
    }

    #[test]
    fn dollar_text_parses_exactly() {
        assert_eq!(parse_usd_micro("10"), Some(10_000_000));
        assert_eq!(parse_usd_micro("$10.50"), Some(10_500_000));
        assert_eq!(parse_usd_micro("0.042"), Some(42_000));
        assert_eq!(parse_usd_micro(" 1,000.25 "), Some(1_000_250_000));
        assert_eq!(parse_usd_micro("abc"), None);
        assert_eq!(parse_usd_micro(""), None);
        assert_eq!(parse_usd_micro("-5"), None);
    }

    #[test]
    fn request_count_is_floor_division() {
        assert_eq!(requests_for(10_000_000, 44_000), 227);
        assert_eq!(requests_for(10_000_000, 0), 0);
        assert_eq!(requests_for(0, 44_000), 0);
        assert_eq!(requests_for(100, 44_000), 0);
    }

    #[test]
    fn caching_never_increases_the_cost() {
        let model = estimator_model(mycoder_catalog::models(), Some("claude-opus-5"));
        let usage_plain = TokenUsage { prompt_tokens: 2_800, completion_tokens: 1_200, ..Default::default() };
        let usage_cached = TokenUsage { prompt_tokens: 1_400, completion_tokens: 1_200, cached_read_tokens: 1_400, ..Default::default() };
        assert!(model.cost_micro_usd(&usage_cached) < model.cost_micro_usd(&usage_plain));
    }

    #[test]
    fn counts_have_thousands_separators() {
        assert_eq!(format_count(0), "0");
        assert_eq!(format_count(999), "999");
        assert_eq!(format_count(1_000), "1,000");
        assert_eq!(format_count(1_234_567), "1,234,567");
    }
}
