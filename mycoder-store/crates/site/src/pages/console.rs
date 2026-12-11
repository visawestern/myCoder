//! Key check: a real call to the free `/v1/models` endpoint.

use axum::extract::{Extension, Form, State};
use axum::response::Html;
use serde::Deserialize;

use crate::html::esc;
use crate::i18n::Lang;
use crate::layout::{PageMeta, Theme};
use crate::pages::{page, section_head, SharedState};

const ARROW: &str = r#"<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" aria-hidden="true"><path d="M5 12h14M13 6l6 6-6 6"/></svg>"#;

#[derive(Deserialize)]
pub struct CheckForm {
    pub api_key: String,
}

fn shell(result: &str) -> String {
    let head = section_head(
        "Console",
        "Check your<br /><span class=\"nv-accent\">API key</span>",
        "A real request to the free models endpoint. No balance is spent.",
    );
    format!(
        r#"<section class="nv-section nv-access">
  <div class="nv-shell">
    {head}
    <div class="nv-access__grid">
      <div>
        <p class="nv-lead" style="max-width: 44ch">Paste a key and the site calls <code class="nv-mono">GET /v1/models</code> on <code class="nv-mono">api.mycoder.store</code>. The endpoint is free, so the check never spends balance.</p>
        <div class="nv-access__aside" style="margin-top: 2rem">
          <div class="nv-access__perk">
            <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><path d="M12 2l8 4v6c0 5-3.4 9.4-8 10-4.6-.6-8-5-8-10V6z" /><path d="M9 12l2 2 4-4" /></svg>
            <div><h3>Real response</h3><p>Success means the API answered with the model list. Failure shows the exact HTTP status or connection error.</p></div>
          </div>
          <div class="nv-access__perk">
            <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" aria-hidden="true"><rect x="3" y="4" width="18" height="13" rx="2" /><path d="M8 21h8M12 17v4" /></svg>
            <div><h3>Same endpoint as your app</h3><p>If the check passes here, an OpenAI-compatible client with this key and base URL will authenticate too.</p></div>
          </div>
        </div>
      </div>
      <div class="nv-access__form">
        <form class="nv-order" method="post" action="/check">
          <div class="nv-order__head">
            <span class="nv-order__title"><i></i> Check API key</span>
            <span class="nv-mono" style="color: var(--nv-text-faint); font-size: 0.62rem">GET /v1/models</span>
          </div>
          <div class="nv-order__body">
            <div class="nv-field">
              <label class="nv-field__label" for="api_key">API key</label>
              <input class="nv-input" id="api_key" name="api_key" type="password" placeholder="mc_live_..." autocomplete="off" spellcheck="false" required />
              <span class="nv-field__hint">Only sent to the myCoder API.</span>
            </div>
            <button class="nv-btn nv-btn--primary nv-order__buy" type="submit">Check key {ARROW}</button>
            {result}
          </div>
        </form>
      </div>
    </div>
  </div>
</section>"#
    )
}

pub async fn check_form(
    Extension(theme): Extension<Theme>,
    Extension(lang): Extension<Lang>,
) -> Html<String> {
    let content = shell("");
    let meta = PageMeta {
        title: "Check API key — myCoder",
        description: "Validate a myCoder API key against the free models endpoint.",
        path: "/check",
        route: "check",
    };
    page(&meta, theme, lang, "/check", content)
}

pub async fn check_submit(
    State(state): State<SharedState>,
    Extension(theme): Extension<Theme>,
    Extension(lang): Extension<Lang>,
    Form(form): Form<CheckForm>,
) -> Html<String> {
    let key = form.api_key.trim().to_string();
    let result = if key.is_empty() {
        r#"<div class="nv-result nv-result--err">Enter an API key first.</div>"#.to_string()
    } else {
        match state.api.check_key(key).await {
            Ok(check) => match check.model_count {
                Some(count) => format!(
                    r#"<div class="nv-result nv-result--ok"><strong>Key valid.</strong> The API returned {count} models for this key.</div>"#
                ),
                None => r#"<div class="nv-result nv-result--ok"><strong>Key valid.</strong> The models endpoint answered successfully.</div>"#.to_string(),
            },
            Err(message) => format!(
                r#"<div class="nv-result nv-result--err"><strong>Check failed.</strong> {}</div>"#,
                esc(&message)
            ),
        }
    };

    let content = shell(&result);
    let meta = PageMeta {
        title: "Check API key — myCoder",
        description: "Validate a myCoder API key against the free models endpoint.",
        path: "/check",
        route: "check",
    };
    page(&meta, theme, lang, "/check", content)
}
