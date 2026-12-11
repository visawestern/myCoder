//! Documentation page: the request contract, streaming, errors, and billing.

use axum::extract::Extension;
use axum::response::Html;

use crate::i18n::Lang;
use crate::layout::{PageMeta, Theme};
use crate::pages::{page, section_head};

pub async fn docs(
    Extension(theme): Extension<Theme>,
    Extension(lang): Extension<Lang>,
) -> Html<String> {
    let content = r##"<section class="nv-section nv-docs">
  <div class="nv-shell">
    {{head}}
    <div class="nv-docs__grid">
      <aside class="nv-docs__aside" aria-label="Documentation contents">
        <h4>On this page</h4>
        <a href="#endpoints">Endpoints</a>
        <a href="#request">Request fields</a>
        <a href="#streaming">Streaming</a>
        <a href="#errors">Error model</a>
        <a href="#billing">Billing and cached tokens</a>
        <a href="#context">Context tiers</a>
      </aside>

      <div>
        <div id="endpoints" style="margin-bottom: 2.5rem">
          <h3 class="nv-section-title" style="font-size: clamp(1.25rem, 2.4vw, 1.75rem); margin-bottom: 1.1rem">Endpoints</h3>
          <p class="nv-doc-p">All paths are relative to <code class="nv-mono">https://api.mycoder.store/v1</code>. Send your key as <code class="nv-mono">Authorization: Bearer mc_live_...</code> on every request.</p>
          <div class="nv-endpoints">
            <div class="nv-endpoints__row nv-endpoints__row--head"><span>Method</span><span>Path</span><span>Purpose</span></div>
            <div class="nv-endpoints__row"><span class="nv-endpoints__method nv-endpoints__method--post">POST</span><span class="nv-endpoints__path">/chat/completions</span><span class="nv-endpoints__desc">OpenAI-compatible chat.</span></div>
            <div class="nv-endpoints__row"><span class="nv-endpoints__method nv-endpoints__method--post">POST</span><span class="nv-endpoints__path">/responses</span><span class="nv-endpoints__desc">OpenAI Responses shape.</span></div>
            <div class="nv-endpoints__row"><span class="nv-endpoints__method nv-endpoints__method--post">POST</span><span class="nv-endpoints__path">/messages</span><span class="nv-endpoints__desc">Anthropic Messages shape.</span></div>
            <div class="nv-endpoints__row"><span class="nv-endpoints__method nv-endpoints__method--post">POST</span><span class="nv-endpoints__path">/embeddings</span><span class="nv-endpoints__desc">Vector embeddings.</span></div>
            <div class="nv-endpoints__row"><span class="nv-endpoints__method nv-endpoints__method--post">POST</span><span class="nv-endpoints__path">/keys</span><span class="nv-endpoints__desc">Issue a zero-balance API key.</span></div>
            <div class="nv-endpoints__row"><span class="nv-endpoints__method nv-endpoints__method--post">POST</span><span class="nv-endpoints__path">/checkout</span><span class="nv-endpoints__desc">Create a hosted top-up session.</span></div>
            <div class="nv-endpoints__row"><span class="nv-endpoints__method nv-endpoints__method--get">GET</span><span class="nv-endpoints__path">/models</span><span class="nv-endpoints__desc">Models for your key. Free.</span></div>
            <div class="nv-endpoints__row"><span class="nv-endpoints__method nv-endpoints__method--get">GET</span><span class="nv-endpoints__path">/usage</span><span class="nv-endpoints__desc">Balance and token usage.</span></div>
          </div>
        </div>

        <div id="request" style="margin-bottom: 2.5rem">
          <h3 class="nv-section-title" style="font-size: clamp(1.25rem, 2.4vw, 1.75rem); margin-bottom: 1.1rem">Request fields</h3>
          <div class="nv-code">
            <div class="nv-code__bar"><span class="nv-code__file"><span class="nv-code__dots"><i></i><i></i><i></i></span> request.json</span></div>
            <pre><code>{
  "model": "claude-opus-5",          // required
  "messages": [                        // required
    { "role": "user", "content": "string" }
  ],
  "temperature": 0.2,                  // optional
  "max_tokens": 4096,                  // optional
  "stream": false,                     // optional
  "modalities": ["text", "image"],      // optional
  "metadata": { "trace": "id" }         // optional
}</code></pre>
          </div>
          <p class="nv-doc-p" style="margin-top: 1rem">Every model accepts the OpenAI chat shape. Anthropic-shaped requests go to <code class="nv-mono">/messages</code>, and the Responses API uses <code class="nv-mono">/responses</code>. The same key and the same model id work across all of them.</p>
        </div>

        <div id="streaming" style="margin-bottom: 2.5rem">
          <h3 class="nv-section-title" style="font-size: clamp(1.25rem, 2.4vw, 1.75rem); margin-bottom: 1.1rem">Streaming</h3>
          <p class="nv-doc-p">Set <code class="nv-mono">"stream": true</code> to receive <code class="nv-mono">text/event-stream</code> chunks. Each chunk carries a delta on <code class="nv-mono">choices[0].delta.content</code>; the terminal chunk carries a <code class="nv-mono">finish_reason</code> and the usage block. The server closes the connection when the response completes.</p>
        </div>

        <div id="errors" style="margin-bottom: 2.5rem">
          <h3 class="nv-section-title" style="font-size: clamp(1.25rem, 2.4vw, 1.75rem); margin-bottom: 1.1rem">Error model</h3>
          <div class="nv-code">
            <div class="nv-code__bar"><span class="nv-code__file"><span class="nv-code__dots"><i></i><i></i><i></i></span> 429 · rate_limited</span></div>
            <pre><code>{
  "error": {
    "type": "rate_limited",
    "code": "upstream_busy",
    "message": "Capacity exhausted on the selected route.",
    "retry_after_ms": 1200
  }
}</code></pre>
          </div>
          <p class="nv-doc-p" style="margin-top: 1rem"><code class="nv-mono">401</code> invalid key · <code class="nv-mono">402</code> balance exhausted · <code class="nv-mono">404</code> unknown model · <code class="nv-mono">429</code> rate limited · <code class="nv-mono">5xx</code> upstream error. Retry only after the hinted interval.</p>
        </div>

        <div id="billing" style="margin-bottom: 2.5rem">
          <h3 class="nv-section-title" style="font-size: clamp(1.25rem, 2.4vw, 1.75rem); margin-bottom: 1.1rem">Billing and cached tokens</h3>
          <p class="nv-doc-p">Your balance is held in US dollars. Each request is charged from the token usage the API returns: input tokens at the input rate, completion tokens at the output rate, cached reads at the cached-read rate and cache writes at the cached-write rate. Rates are per 1M tokens and every model's exact numbers are on the <a class="nv-link" href="/models">catalog page</a>.</p>
          <p class="nv-doc-p">Top-ups start at $10 and are one-time. There is no subscription and no recurring charge.</p>
        </div>

        <div id="context">
          <h3 class="nv-section-title" style="font-size: clamp(1.25rem, 2.4vw, 1.75rem); margin-bottom: 1.1rem">Context tiers</h3>
          <p class="nv-doc-p">Some models have a higher rate above a context threshold (for example, above 272K tokens). The bracket is chosen from the input size of the request and is shown under each model on the catalog page. Requests that cross the threshold are billed entirely at the higher bracket, exactly as the rate card states.</p>
        </div>
      </div>
    </div>
  </div>
</section>"##;

    let head = section_head(
        "Documentation",
        "Read the<br /><span class=\"nv-accent\">contract</span>",
        "Endpoint reference, request fields, streaming, errors and billing. Every number here matches the catalog.",
    );

    let content = crate::html::fill(content, &[("head", &head)]);
    let meta = PageMeta {
        title: "Documentation — myCoder",
        description: "myCoder API documentation: endpoints, request fields, streaming, errors, cached tokens and context tiers.",
        path: "/docs",
        route: "docs",
    };
    page(&meta, theme, lang, "/docs", content)
}
