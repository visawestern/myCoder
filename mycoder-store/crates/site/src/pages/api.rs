//! API access page: base URL, endpoints, auth, code samples, errors.

use axum::extract::Extension;
use axum::response::Html;

use crate::i18n::Lang;
use crate::layout::{PageMeta, Theme};
use crate::pages::{backdrop, page, section_head};

const ARROW: &str = r#"<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" aria-hidden="true"><path d="M5 12h14M13 6l6 6-6 6"/></svg>"#;

fn endpoint_row(method: &str, path: &str, purpose: &str) -> String {
    let modifier = if method == "GET" { "get" } else { "post" };
    format!(
        r#"<div class="nv-endpoints__row"><span class="nv-endpoints__method nv-endpoints__method--{modifier}">{method}</span><span class="nv-endpoints__path">{path}</span><span class="nv-endpoints__desc">{purpose}</span></div>"#
    )
}

pub async fn api(
    Extension(theme): Extension<Theme>,
    Extension(lang): Extension<Lang>,
) -> Html<String> {
    let endpoints = [
        endpoint_row("POST", "/v1/chat/completions", "OpenAI-compatible chat, streaming or buffered."),
        endpoint_row("POST", "/v1/responses", "OpenAI Responses shape."),
        endpoint_row("POST", "/v1/messages", "Anthropic Messages shape."),
        endpoint_row("POST", "/v1/embeddings", "Vector embeddings."),
        endpoint_row("POST", "/v1/keys", "Issue a zero-balance API key."),
        endpoint_row("POST", "/v1/checkout", "Create a hosted top-up session."),
        endpoint_row("GET", "/v1/models", "Models available to your key. Free."),
        endpoint_row("GET", "/v1/usage", "Balance and token usage."),
    ]
    .join("");

    let content = format!(
        r#"<section class="nv-section nv-gateway">
  {}
  <div class="nv-shell" style="position: relative; z-index: 2">
    {}
    <div class="nv-gateway__grid">
      <div>
        <div class="nv-code">
          <div class="nv-code__bar"><span class="nv-code__file"><span class="nv-code__dots"><i></i><i></i><i></i></span> base URL</span></div>
          <pre><code>https://api.mycoder.store/v1</code></pre>
        </div>

        <div class="nv-code" style="margin-top: 1.15rem">
          <div class="nv-code__bar"><span class="nv-code__file"><span class="nv-code__dots"><i></i><i></i><i></i></span> authentication</span></div>
          <pre><code>Authorization: Bearer mc_live_...</code></pre>
        </div>

        <div class="nv-code" style="margin-top: 1.15rem">
          <div class="nv-code__bar"><span class="nv-code__file"><span class="nv-code__dots"><i></i><i></i><i></i></span> Rust · reqwest</span></div>
          <pre><code>let client = reqwest::Client::new();
let response = client
    .post("https://api.mycoder.store/v1/chat/completions")
    .bearer_auth(std::env::var("MYCODER_API_KEY")?)
    .json(&amp;serde_json::json!({{
        "model": "claude-opus-5",
        "messages": [{{ "role": "user", "content": "Draft a retrieval plan." }}],
        "stream": true
    }}))
    .send()
    .await?;</code></pre>
        </div>

        <div class="nv-code" style="margin-top: 1.15rem">
          <div class="nv-code__bar"><span class="nv-code__file"><span class="nv-code__dots"><i></i><i></i><i></i></span> curl</span></div>
          <pre><code>curl https://api.mycoder.store/v1/chat/completions \
  -H "Authorization: Bearer $MYCODER_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{{
    "model": "claude-opus-5",
    "messages": [{{"role": "user", "content": "Hello"}}],
    "stream": false
  }}'</code></pre>
        </div>
      </div>

      <div>
        <div class="nv-endpoints">
          <div class="nv-endpoints__row nv-endpoints__row--head"><span>Method</span><span>Path</span><span>Purpose</span></div>
          {endpoints}
        </div>

        <div class="nv-code" style="margin-top: 1.15rem">
          <div class="nv-code__bar"><span class="nv-code__file"><span class="nv-code__dots"><i></i><i></i><i></i></span> 402 · insufficient_balance</span></div>
          <pre><code>{{
  "error": {{
    "type": "insufficient_balance",
    "code": "balance_exhausted",
    "message": "Balance exhausted. Top up to continue."
  }}
}}</code></pre>
        </div>

        <div style="display: flex; gap: 0.7rem; flex-wrap: wrap; margin-top: 1.5rem">
          <a class="nv-btn nv-btn--primary" href="/buy">Buy tokens {ARROW}</a>
          <a class="nv-btn nv-btn--ghost" href="/check">Check a key</a>
          <a class="nv-btn nv-btn--quiet" href="/docs">Read the docs</a>
        </div>
      </div>
    </div>
  </div>
</section>"#,
        backdrop(theme, "/assets/media/gateway-light.jpg", "/assets/media/gateway.jpg"),
        section_head(
            "The Gateway",
            "One endpoint.<br /><span class=\"nv-accent\">Every model.</span>",
            "OpenAI-, Anthropic- and Responses-compatible request shapes behind one key. Pin a model with one string; the gateway handles the rest."
        ),
    );

    let meta = PageMeta {
        title: "API Access — myCoder",
        description: "One OpenAI-compatible endpoint for every model. Base URL api.mycoder.store/v1, bearer key auth, streaming, and usage.",
        path: "/api",
        route: "api",
    };
    page(&meta, theme, lang, "/api", content)
}
