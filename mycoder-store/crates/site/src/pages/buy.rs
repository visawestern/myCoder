//! Buying token balance: one-time top-ups from $10, real checkout call.

use axum::extract::{Extension, Form, Query, State};
use axum::response::{Html, IntoResponse, Redirect, Response};
use serde::Deserialize;

use crate::html::esc;
use crate::i18n::Lang;
use crate::layout::{PageMeta, Theme};
use crate::pages::{page, section_head, SharedState};

const ARROW: &str = r#"<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" aria-hidden="true"><path d="M5 12h14M13 6l6 6-6 6" /></svg>"#;
const PRESETS: &[u64] = &[10, 25, 50, 100];

#[derive(Deserialize, Default)]
pub struct BuyQuery {
    amount: Option<String>,
}

#[derive(Deserialize, Default)]
pub struct BuyForm {
    amount: Option<String>,
    custom: Option<String>,
    api_key: Option<String>,
    provider: Option<String>,
}

fn preset_options(selected: u64) -> String {
    PRESETS
        .iter()
        .map(|amount| {
            let sel = if *amount == selected { " selected" } else { "" };
            format!(r#"<option value="{amount}"{sel}>${amount}</option>"#)
        })
        .collect()
}

fn resolve_amount(amount: Option<&str>, custom: Option<&str>) -> Result<u64, String> {
    let custom = custom.map(str::trim).filter(|s| !s.is_empty());
    let raw = match custom {
        Some(value) => value,
        None => amount.unwrap_or("10"),
    };
    let value: u64 = raw
        .parse()
        .map_err(|_| "Enter a valid amount in US dollars.".to_string())?;
    if value < 10 {
        return Err("The minimum top-up is $10.".to_string());
    }
    if value > 10_000 {
        return Err("For top-ups above $10,000 contact support.".to_string());
    }
    Ok(value)
}

fn shell(head: &str, selected: u64, result: &str) -> String {
    format!(
        r#"<section class="nv-section nv-access">
  <div class="nv-shell">
    {head}
    <div class="nv-access__grid">
      <div>
        <p class="nv-lead" style="max-width: 44ch">Top up your balance once and spend it per request. No subscription, no recurring charge, no minimum term.</p>
        <div class="nv-access__aside" style="margin-top: 2rem">
          <div class="nv-access__perk">
            <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><circle cx="12" cy="12" r="9" /><path d="M12 7v5l3 2" /></svg>
            <div><h3>Spent by the token</h3><p>Input, output, cached read and cached write are each billed at the model's published rate.</p></div>
          </div>
          <div class="nv-access__perk">
            <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><rect x="3" y="4" width="18" height="13" rx="2" /><path d="M8 21h8M12 17v4" /></svg>
            <div><h3>One balance, every model</h3><p>The same dollars work across the whole catalog, including embeddings.</p></div>
          </div>
          <div class="nv-access__perk">
            <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><path d="M12 2l8 4v6c0 5-3.4 9.4-8 10-4.6-.6-8-5-8-10V6z" /><path d="M9 12l2 2 4-4" /></svg>
            <div><h3>Card and local methods</h3><p>Cards are processed by Stripe. Local payment methods are handled by our payment partner.</p></div>
          </div>
        </div>
      </div>

      <div class="nv-access__form">
        <form class="nv-order" method="post" action="/buy">
          <div class="nv-order__head">
            <span class="nv-order__title"><i></i> Add balance</span>
            <span class="nv-mono" style="color: var(--nv-text-faint); font-size: 0.62rem">ONE-TIME</span>
          </div>
          <div class="nv-order__body">
            <div class="nv-field">
              <label class="nv-field__label" for="api_key">API key</label>
              <input class="nv-input" id="api_key" name="api_key" type="password" placeholder="mc_live_..." autocomplete="off" spellcheck="false" required />
              <span class="nv-field__hint">The top-up credits this key's balance.</span>
            </div>
            <div class="nv-field">
              <label class="nv-field__label" for="provider">Payment method</label>
              <select class="nv-select" id="provider" name="provider">
                <option value="stripe">Card · Stripe</option>
                <option value="airwallex">Local methods · Airwallex</option>
              </select>
            </div>
            <div class="nv-field">
              <label class="nv-field__label" for="amount">Amount</label>
              <select class="nv-select" id="amount" name="amount">{options}</select>
            </div>
            <div class="nv-field">
              <label class="nv-field__label" for="custom">Or a custom amount (USD)</label>
              <input class="nv-input" id="custom" name="custom" type="number" min="10" max="10000" step="1" placeholder="Minimum $10" />
              <span class="nv-field__hint">A custom amount overrides the selection above.</span>
            </div>
            <dl class="nv-order__summary">
              <div><dt>Type</dt><dd>One-time top-up</dd></div>
              <div><dt>Subscription</dt><dd>None</dd></div>
              <div class="nv-order__total"><dt>Minimum</dt><dd>$10.00</dd></div>
            </dl>
            <button class="nv-btn nv-btn--primary nv-order__buy" type="submit">Continue to checkout {ARROW}</button>
            {result}
            <p class="nv-field__hint" style="text-transform: none; letter-spacing: 0.02em; line-height: 1.6">Checkout opens in a hosted payment page. Your balance is credited after the payment provider confirms the charge.</p>
          </div>
        </form>
        <form method="post" action="/key" style="margin-top: 1rem">
          <button class="nv-btn nv-btn--quiet" type="submit">Issue a new API key</button>
          <p class="nv-field__hint" style="text-transform: none; letter-spacing: 0.02em; line-height: 1.6; margin-top: 0.5rem">No key yet? A new key starts at $0.00 and is shown once.</p>
        </form>
      </div>
    </div>
  </div>
</section>"#,
        options = preset_options(selected),
    )
}

fn meta() -> PageMeta {
    PageMeta {
        title: "Buy tokens — myCoder",
        description: "Top up your myCoder balance from $10. One-time payment, no subscription.",
        path: "/buy",
        route: "buy",
    }
}

fn buy_page(theme: Theme, lang: Lang, amount: u64, result: &str) -> Html<String> {
    let head = section_head(
        "Token balance",
        "Buy tokens.<br /><span class=\"nv-accent\">Start calling.</span>",
        "One-time top-up from $10. Your dollars are spent per request at the published rates.",
    );
    page(&meta(), theme, lang, "/buy", shell(&head, amount, result))
}

pub async fn buy_form(
    Extension(theme): Extension<Theme>,
    Extension(lang): Extension<Lang>,
    Query(query): Query<BuyQuery>,
) -> Html<String> {
    let selected = resolve_amount(query.amount.as_deref(), None).unwrap_or(10);
    buy_page(theme, lang, selected, "")
}

pub async fn buy_submit(
    State(state): State<SharedState>,
    Extension(theme): Extension<Theme>,
    Extension(lang): Extension<Lang>,
    Form(form): Form<BuyForm>,
) -> Response {
    let api_key = form.api_key.as_deref().unwrap_or("").trim().to_string();
    if api_key.is_empty() {
        let error = r#"<div class="nv-result nv-result--err"><strong>Missing key.</strong> Enter your API key, or issue one with the button below.</div>"#;
        return buy_page(theme, lang, 10, error).into_response();
    }
    let provider = match form.provider.as_deref() {
        Some("airwallex") => "airwallex",
        _ => "stripe",
    };

    let amount = match resolve_amount(form.amount.as_deref(), form.custom.as_deref()) {
        Ok(amount) => amount,
        Err(message) => {
            let error = format!(
                r#"<div class="nv-result nv-result--err"><strong>Check the amount.</strong> {}</div>"#,
                esc(&message)
            );
            return buy_page(theme, lang, 10, &error).into_response();
        }
    };

    let success = format!("{}/buy/success", state.public_base.trim_end_matches('/'));
    let cancel = format!("{}/buy/cancel", state.public_base.trim_end_matches('/'));

    match state
        .api
        .create_checkout(api_key, amount, provider.to_string(), success, cancel)
        .await
    {
        Ok(url) => Redirect::to(&url).into_response(),
        Err(message) => {
            let error = format!(
                r#"<div class="nv-result nv-result--err"><strong>Checkout is unavailable.</strong> {}</div>"#,
                esc(&message)
            );
            buy_page(theme, lang, amount, &error).into_response()
        }
    }
}

/// Issues a zero-balance API key and shows it exactly once.
pub async fn create_key_submit(
    State(state): State<SharedState>,
    Extension(theme): Extension<Theme>,
    Extension(lang): Extension<Lang>,
) -> Html<String> {
    let result = match state.api.create_key().await {
        Ok(key) => format!(
            r#"<div class="nv-result nv-result--ok"><strong>Your new API key.</strong><br /><code class="nv-mono" style="word-break: break-all">{}</code><br />Store it now. It is shown only once.</div>"#,
            esc(&key)
        ),
        Err(message) => format!(
            r#"<div class="nv-result nv-result--err"><strong>Could not issue a key.</strong> {}</div>"#,
            esc(&message)
        ),
    };
    let content = format!(
        r#"<section class="nv-section nv-access"><div class="nv-shell"><div class="nv-order" style="max-width: 44rem"><div class="nv-order__head"><span class="nv-order__title"><i></i> API key</span></div><div class="nv-order__body">{result}<div style="display: flex; gap: 0.7rem; flex-wrap: wrap; margin-top: 1rem"><a class="nv-btn nv-btn--primary" href="/buy">Buy tokens</a><a class="nv-btn nv-btn--quiet" href="/check">Check a key</a></div></div></div></div></section>"#
    );
    page(
        &PageMeta {
            title: "API key — myCoder",
            description: "Issue a myCoder API key.",
            path: "/key",
            route: "buy",
        },
        theme,
        lang,
        "/key",
        content,
    )
}

pub async fn buy_success(
    Extension(theme): Extension<Theme>,
    Extension(lang): Extension<Lang>,
) -> Html<String> {
    let content = r#"<section class="nv-section nv-access"><div class="nv-shell"><div class="nv-order" style="max-width: 44rem"><div class="nv-order__head"><span class="nv-order__title"><i></i> Payment received</span></div><div class="nv-order__body"><p style="color: var(--nv-text-soft); line-height: 1.75; margin-bottom: 1.2rem">Thanks. Your balance is credited as soon as the payment provider confirms the charge. An existing API key keeps working with the new balance.</p><div style="display: flex; gap: 0.7rem; flex-wrap: wrap"><a class="nv-btn nv-btn--primary" href="/check">Check a key</a><a class="nv-btn nv-btn--quiet" href="/pricing">Back to pricing</a></div></div></div></div></section>"#;
    page(
        &PageMeta { title: "Payment received — myCoder", description: "Your top-up was received.", path: "/buy/success", route: "buy" },
        theme,
        lang,
        "/buy/success",
        content.to_string(),
    )
}

pub async fn buy_cancel(
    Extension(theme): Extension<Theme>,
    Extension(lang): Extension<Lang>,
) -> Html<String> {
    let content = r#"<section class="nv-section nv-access"><div class="nv-shell"><div class="nv-order" style="max-width: 44rem"><div class="nv-order__head"><span class="nv-order__title"><i></i> Checkout cancelled</span></div><div class="nv-order__body"><p style="color: var(--nv-text-soft); line-height: 1.75; margin-bottom: 1.2rem">Nothing was charged. Your balance is unchanged.</p><a class="nv-btn nv-btn--primary" href="/buy">Try again</a></div></div></div></section>"#;
    page(
        &PageMeta { title: "Checkout cancelled — myCoder", description: "Checkout was cancelled.", path: "/buy/cancel", route: "buy" },
        theme,
        lang,
        "/buy/cancel",
        content.to_string(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn custom_amount_overrides_the_preset() {
        assert_eq!(resolve_amount(Some("10"), Some("42")), Ok(42));
        assert_eq!(resolve_amount(Some("25"), None), Ok(25));
    }

    #[test]
    fn the_minimum_is_ten_dollars() {
        assert!(resolve_amount(Some("5"), None).is_err());
        assert!(resolve_amount(None, Some("9")).is_err());
        assert_eq!(resolve_amount(None, None), Ok(10));
    }

    #[test]
    fn garbage_is_rejected() {
        assert!(resolve_amount(Some("abc"), None).is_err());
        assert!(resolve_amount(None, Some("10001")).is_err());
    }
}
