//! Landing page.

use axum::extract::{Extension, State};
use axum::response::Html;

use crate::html::{esc, fill};
use crate::i18n::Lang;
use crate::layout::{PageMeta, Theme};
use crate::pages::{backdrop, families, media, page, section_head, SharedState};

struct UseCase {
    icon: &'static str,
    title: &'static str,
    body: &'static str,
    model: &'static str,
}

const USE_CASES: &[UseCase] = &[
    UseCase { icon: "agent", title: "AI agents", body: "Long-running loops with tool calls, state across turns, and a deliberate reasoning budget for the hard steps.", model: "claude-opus-5" },
    UseCase { icon: "code", title: "Coding assistants", body: "Repository-scale context, grounded diffs, and test generation that understands the module graph.", model: "gpt-5.3-codex" },
    UseCase { icon: "automation", title: "Business automation", body: "Extract, classify, and route documents at volume with schema-constrained outputs.", model: "claude-sonnet-5" },
    UseCase { icon: "content", title: "Content generation", body: "Voice-consistent drafts across briefs, product copy, and long-form reports.", model: "gpt-5.2" },
    UseCase { icon: "research", title: "Research", body: "Synthesise large corpora, then interrogate the result over a million tokens of context.", model: "deepseek-v4-pro" },
    UseCase { icon: "multimodal", title: "Multimodal systems", body: "One gateway for prose, diagrams, and frames - inspect a scene and act on it in the same pass.", model: "gemini-3.5-flash" },
    UseCase { icon: "search", title: "Semantic search", body: "Embeddings that keep retrieval honest: chunk, embed, and rank behind the same key.", model: "text-embedding-3-small" },
    UseCase { icon: "realtime", title: "Realtime interaction", body: "Streaming tokens on a tight latency profile for copilots and support surfaces.", model: "claude-haiku-5.5" },
];

fn icon_path(name: &str) -> &'static str {
    match name {
        "agent" => r#"<circle cx="12" cy="12" r="3"/><path d="M12 2v4M12 18v4M2 12h4M18 12h4"/><circle cx="12" cy="12" r="8.5"/>"#,
        "code" => r#"<path d="M9 18l-6-6 6-6M15 6l6 6-6 6"/>"#,
        "automation" => r#"<rect x="3" y="3" width="18" height="18" rx="2"/><path d="M3 9h18M9 21V9"/><circle cx="15.5" cy="14.5" r="1.6"/>"#,
        "content" => r#"<path d="M14 2H6a2 2 0 00-2 2v16a2 2 0 002 2h12a2 2 0 002-2V8z"/><path d="M14 2v6h6M8 13h8M8 17h5"/>"#,
        "research" => r#"<circle cx="11" cy="11" r="7"/><path d="M20 20l-4.3-4.3M11 8v6M8 11h6"/>"#,
        "multimodal" => r#"<rect x="2" y="4" width="20" height="16" rx="2"/><circle cx="8.5" cy="9.5" r="1.8"/><path d="M21 16l-5-5-9 9"/>"#,
        "search" => r#"<ellipse cx="12" cy="5" rx="8" ry="3"/><path d="M4 5v14c0 1.7 3.6 3 8 3s8-1.3 8-3V5"/><path d="M4 12c0 1.7 3.6 3 8 3s8-1.3 8-3"/>"#,
        _ => r#"<path d="M13 2L4.5 13.5H11L9.5 22 19 10h-6.5L13 2z"/>"#,
    }
}

fn providers(catalog: &mycoder_catalog::Catalog) -> String {
    use std::collections::HashMap;

    let mut counts: HashMap<&str, usize> = HashMap::new();
    for model in &catalog.models {
        *counts.entry(model.family.as_str()).or_default() += 1;
    }
    let mut families: Vec<(&str, usize)> = counts.into_iter().collect();
    /* The strip is a preview: the busiest families, the full list lives on /models. */
    families.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(b.0)));
    families.truncate(18);

    families
        .into_iter()
        .map(|(family, _)| {
            format!(
                r#"<div class="nv-provider" role="listitem">{}<span class="nv-provider__name">{}</span></div>"#,
                families::family_tile(family),
                esc(families::family_label(family))
            )
        })
        .collect()
}

fn use_cases() -> String {
    USE_CASES
        .iter()
        .map(|card| {
            format!(
                r#"<article class="nv-use">
  <svg class="nv-use__icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">{}</svg>
  <h3>{}</h3>
  <p>{}</p>
  <span class="nv-use__code">{}</span>
</article>"#,
                icon_path(card.icon),
                esc(card.title),
                esc(card.body),
                esc(card.model)
            )
        })
        .collect()
}

const CHECK: &str = r#"<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" aria-hidden="true"><path d="M20 6L9 17l-5-5"/></svg>"#;
const ARROW: &str = r#"<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" aria-hidden="true"><path d="M5 12h14M13 6l6 6-6 6"/></svg>"#;

fn pricing_cards() -> String {
    let card = |featured: bool,
                flag: &str,
                name: &str,
                audience: &str,
                amount: &str,
                unit: &str,
                note: &str,
                features: &[&str],
                cta: &str,
                href: &str| {
        let class = if featured { "nv-plan nv-plan--featured" } else { "nv-plan" };
        let button = if featured { "nv-btn nv-btn--primary" } else { "nv-btn nv-btn--ghost" };
        format!(
            r#"<article class="{class}">
  {}<h3 class="nv-plan__name">{name}</h3>
  <p class="nv-plan__audience">{audience}</p>
  <div class="nv-plan__price"><span class="nv-plan__amount">{amount}</span><span class="nv-plan__unit">{unit}</span></div>
  <p class="nv-plan__note">{note}</p>
  <ul class="nv-plan__features">{features}</ul>
  <a class="{button} nv-plan__cta" href="{href}">{cta} {ARROW}</a>
</article>"#,
            if featured {
                format!(r#"<span class="nv-plan__flag">{flag}</span>"#)
            } else {
                String::new()
            },
            features = features
                .iter()
                .map(|f| format!(r#"<li class="nv-plan__feature">{CHECK}<span>{}</span></li>"#, esc(f)))
                .collect::<String>(),
        )
    };

    [
        card(
            true,
            "Start here",
            "Token balance",
            "One-time top-up",
            "$10",
            "minimum",
            "Add dollars to your balance and spend them at the published per-token rates. No monthly fee.",
            &["Every model on the gateway", "Balance in US dollars", "Charged per request, including cached tokens"],
            "Buy tokens",
            "/buy",
        ),
        card(
            false,
            "",
            "Per-token rates",
            "Same numbers as the rate card",
            "1:1",
            "rate card",
            "Input, output, cached read and cached write. What the catalog shows is what usage costs.",
            &["Full price list per model", "Context-aware tiers", "Cached tokens at cached rates"],
            "See pricing",
            "/pricing",
        ),
        card(
            false,
            "",
            "No subscription",
            "Nothing recurring",
            "$0",
            "/ month",
            "No plan, no seat, no commitment. Top up when you need capacity.",
            &["Pay as you go", "Top up from $10", "Balance is spent by the token"],
            "Open pricing",
            "/pricing",
        ),
    ]
    .join("")
}

const HOME: &str = r#"
<section class="nv-hero" id="home">
  <div class="nv-backdrop">
    <video class="nv-backdrop__media" autoplay muted loop playsinline preload="metadata" poster="{{hero_poster}}" aria-hidden="true">
      <source src="{{hero_webm}}" type="video/webm" />
      <source src="{{hero_mp4}}" type="video/mp4" />
    </video>
    <div class="nv-backdrop__scrim"></div>
    <div class="nv-backdrop__grain"></div>
  </div>
  <div class="nv-hero__sweep" aria-hidden="true"></div>

  <div class="nv-shell nv-hero__inner">
    <div class="nv-hero__meta">
      <span class="nv-hero__status"><i></i> No subscription · from $10</span>
      <span class="nv-chapter">Inference gateway</span>
    </div>

    <h1 class="nv-hero__title">
      <span class="nv-mask-line"><span>One API.</span></span>
      <span class="nv-mask-line"><span>Every <em>frontier</em></span></span>
      <span class="nv-mask-line"><span class="line-2"><strong>model.</strong></span></span>
    </h1>

    <p class="nv-lead nv-hero__body nv-reveal">{{hero_lead}}</p>

    <div class="nv-hero__actions nv-reveal" style="--nv-delay: 120ms">
      <a class="nv-btn nv-btn--primary" href="/buy">Buy tokens {{arrow}}</a>
      <a class="nv-btn nv-btn--ghost" href="/models">Explore the catalog</a>
    </div>

    <dl class="nv-hero__rail nv-reveal" style="--nv-delay: 240ms">{{stats}}</dl>
  </div>

  <div class="nv-hero__cue" aria-hidden="true">Scroll <span class="nv-hero__cue-line"></span></div>
</section>

<section class="nv-section nv-models" id="models">
  {{models_backdrop}}
  <div class="nv-shell" style="position: relative; z-index: 2">
    {{models_head}}
    <div class="nv-providers" role="list" aria-label="Model families">{{providers}}</div>
    <div class="nv-models__preview-more">
      <a class="nv-btn nv-btn--ghost" href="/models">Open the full model catalog {{arrow}}</a>
    </div>
  </div>
</section>

<section class="nv-section nv-gateway" id="gateway">
  {{gateway_backdrop}}
  <div class="nv-shell" style="position: relative; z-index: 2">
    {{gateway_head}}
    <div class="nv-gateway__grid">
      <div>
        <ol class="nv-gateway__steps">
          <li class="nv-gateway__step">
            <span class="nv-gateway__step-num">01</span>
            <div><h3>Top up</h3><p>Add dollars to your balance once, from $10. No plan and no recurring charge.</p></div>
          </li>
          <li class="nv-gateway__step">
            <span class="nv-gateway__step-num">02</span>
            <div><h3>Authenticate</h3><p>One bearer key works across every model and every compatible API shape.</p></div>
          </li>
          <li class="nv-gateway__step">
            <span class="nv-gateway__step-num">03</span>
            <div><h3>Route</h3><p>Pin a model with one string, or let the gateway pick a healthy upstream.</p></div>
          </li>
          <li class="nv-gateway__step">
            <span class="nv-gateway__step-num">04</span>
            <div><h3>Meter</h3><p>Every request reports its tokens and its cost. Your balance is the only limit.</p></div>
          </li>
        </ol>
        <div class="nv-compat nv-reveal" style="--nv-delay: 120ms">
          <span class="nv-compat__item">{{check}} OpenAI SDK</span>
          <span class="nv-compat__item">{{check}} Anthropic SDK</span>
          <span class="nv-compat__item">{{check}} Responses API</span>
          <span class="nv-compat__item">{{check}} REST / JSON</span>
          <span class="nv-compat__item">{{check}} Server-sent events</span>
        </div>
      </div>
      <div class="nv-reveal" style="--nv-delay: 140ms">
        <div class="nv-code">
          <div class="nv-code__bar"><span class="nv-code__file"><span class="nv-code__dots"><i></i><i></i><i></i></span> curl · chat completions</span></div>
          <pre><code>curl https://api.mycoder.store/v1/chat/completions \
  -H "Authorization: Bearer $MYCODER_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "claude-opus-5",
    "messages": [{"role": "user", "content": "Draft a retrieval plan."}],
    "stream": true
  }'</code></pre>
        </div>
        <div class="nv-code" style="margin-top: 1.15rem">
          <div class="nv-code__bar"><span class="nv-code__file"><span class="nv-code__dots"><i></i><i></i><i></i></span> response · usage</span></div>
          <pre><code>{
  "model": "claude-opus-5",
  "usage": {
    "prompt_tokens": 1284,
    "completion_tokens": 312,
    "cached_read_tokens": 0
  },
  "cost_usd": 0.014220
}</code></pre>
        </div>
      </div>
    </div>
  </div>
</section>

<section class="nv-section nv-uses" id="ecosystem">
  {{ecosystem_backdrop}}
  <div class="nv-shell" style="position: relative; z-index: 2">
    {{ecosystem_head}}
    <div class="nv-uses__grid">{{use_cases}}</div>
  </div>
</section>

<section class="nv-section nv-pricing" id="pricing">
  {{pricing_backdrop}}
  <div class="nv-shell" style="position: relative; z-index: 2">
    {{pricing_head}}
    <div class="nv-plans">{{pricing_cards}}</div>
  </div>
</section>

<section class="nv-section nv-access" id="access">
  {{access_backdrop}}
  <div class="nv-shell" style="position: relative; z-index: 2">
    <div class="nv-access__grid">
      <div>
        <span class="nv-eyebrow nv-reveal">Instant access</span>
        <h2 class="nv-section-title nv-reveal" style="--nv-delay: 80ms; margin: 1.4rem 0 1.2rem">Buy tokens.<br /><span class="nv-accent">Start calling.</span></h2>
        <p class="nv-lead nv-reveal" style="--nv-delay: 140ms; max-width: 44ch">Top up your balance and use the key with any OpenAI-, Anthropic- or Responses-compatible client. No sales call, no approval queue.</p>
      </div>
      <div class="nv-access__form nv-reveal" style="--nv-delay: 160ms">
        <div class="nv-order">
          <div class="nv-order__head">
            <span class="nv-order__title"><i></i> Token balance</span>
            <span class="nv-mono" style="color: var(--nv-text-faint); font-size: 0.62rem">PAY AS YOU GO</span>
          </div>
          <div class="nv-order__body">
            <p style="font-size: 0.92rem; line-height: 1.75; color: var(--nv-text-soft); margin-bottom: 1.2rem">Pick an amount on the buy page. Your balance is charged per request at the model's published rate - input, output, cached read and cached write.</p>
            <a class="nv-btn nv-btn--primary nv-order__buy" href="/buy">Buy tokens {{arrow}}</a>
            <p class="nv-field__hint" style="text-transform: none; letter-spacing: 0.02em; line-height: 1.6">Minimum top-up $10. Checkout is handled by Stripe and our local payment partner.</p>
          </div>
        </div>
      </div>
    </div>
  </div>
</section>
"#;

pub async fn home(
    Extension(theme): Extension<Theme>,
    Extension(lang): Extension<Lang>,
    State(state): State<SharedState>,
) -> Html<String> {
    let catalog = state.catalog.snapshot();
    let meta = PageMeta {
        title: "myCoder — One API for frontier language models",
        description: "A unified inference gateway for frontier language models. One key, one endpoint, pay as you go from $10.",
        path: "/",
        route: "home",
    };

    let stats = format!(
        r#"<div class="nv-hero__stat"><dt>Models on gateway</dt><dd>{}</dd></div>
    <div class="nv-hero__stat"><dt>Max context</dt><dd>{} <small>tokens</small></dd></div>
    <div class="nv-hero__stat"><dt>API shape</dt><dd>OpenAI-compatible</dd></div>
    <div class="nv-hero__stat"><dt>Subscription</dt><dd>None</dd></div>"#,
        catalog.models.len(),
        mycoder_catalog::format_context(Some(catalog.max_context()))
    );

    let content = fill(
        HOME,
        &[
            ("hero_poster", media(theme, "/assets/media/hero-poster-light.jpg", "/assets/media/hero-poster.jpg")),
            ("hero_webm", media(theme, "/assets/media/hero-loop-light.webm", "/assets/media/hero-loop.webm")),
            ("hero_mp4", media(theme, "/assets/media/hero-loop-light.mp4", "/assets/media/hero-loop.mp4")),
            ("hero_lead", "myCoder fronts the frontier model catalog behind one hardened endpoint: one key, one schema, and pay-as-you-go pricing from $10."),
            ("stats", &stats),
            ("models_backdrop", &backdrop(theme, "/assets/media/models-light.jpg", "/assets/media/models.jpg")),
            ("models_head", &section_head("The Models", "A catalog built for<br /><span class=\"nv-accent\">production traffic</span>", "One endpoint covering every major model family. Open the full catalog to inspect context windows, modalities, and per-1M rates.")),
            ("providers", &providers(&catalog)),
            ("gateway_backdrop", &backdrop(theme, "/assets/media/gateway-light.jpg", "/assets/media/gateway.jpg")),
            ("gateway_head", &section_head("The Gateway", "One endpoint.<br /><span class=\"nv-accent\">Every model.</span>", "The gateway normalises every upstream behind a single request contract. Swap models by changing one string.")),
            ("check", CHECK),
            ("ecosystem_backdrop", &backdrop(theme, "/assets/media/ecosystem-light.jpg", "/assets/media/ecosystem.jpg")),
            ("ecosystem_head", &section_head("The Ecosystem", "Built for the<br /><span class=\"nv-accent\">systems you run</span>", "The same gateway serves interactive assistants, background pipelines, and multimodal systems.")),
            ("use_cases", &use_cases()),
            ("pricing_backdrop", &backdrop(theme, "/assets/media/pricing-light.jpg", "/assets/media/pricing.jpg")),
            ("pricing_head", &section_head("The Economics", "Pay for tokens.<br /><span class=\"nv-accent\">Not for promises.</span>", "No subscription. Top up from $10 and spend at the published per-token rates.")),
            ("pricing_cards", &pricing_cards()),
            ("access_backdrop", &backdrop(theme, "/assets/media/access-light.jpg", "/assets/media/access.jpg")),
            ("arrow", ARROW),
        ],
    );

    page(&meta, theme, lang, "/", content)
}
