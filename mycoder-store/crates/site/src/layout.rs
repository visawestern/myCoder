//! Page shell: head, navigation, mobile drawer, footer, theme cookie.

use axum::extract::Request;
use axum::http::header;
use axum::middleware::Next;
use axum::response::Response;

use crate::html::{esc, fill};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Theme {
    Light,
    Dark,
}

impl Theme {
    pub fn as_str(self) -> &'static str {
        match self {
            Theme::Light => "light",
            Theme::Dark => "dark",
        }
    }

    pub fn next(self) -> &'static str {
        match self {
            Theme::Light => "dark",
            Theme::Dark => "light",
        }
    }

    pub fn theme_color(self) -> &'static str {
        match self {
            Theme::Light => "#f5faff",
            Theme::Dark => "#04060a",
        }
    }

    pub fn from_cookie(cookie: &str) -> Option<Theme> {
        cookie.split(';').find_map(|part| {
            let (name, value) = part.trim().split_once('=')?;
            if name != "mycoder-theme" {
                return None;
            }
            match value {
                "dark" => Some(Theme::Dark),
                "light" => Some(Theme::Light),
                _ => None,
            }
        })
    }
}

/// Reads the saved theme once and makes it available to every handler.
pub async fn theme_middleware(mut request: Request, next: Next) -> Response {
    let theme = request
        .headers()
        .get(header::COOKIE)
        .and_then(|value| value.to_str().ok())
        .and_then(Theme::from_cookie)
        .unwrap_or(Theme::Light);
    request.extensions_mut().insert(theme);
    next.run(request).await
}

pub struct PageMeta {
    pub title: &'static str,
    pub description: &'static str,
    pub path: &'static str,
    pub route: &'static str,
}

pub const NAV: &[(&str, &str, &str)] = &[
    ("/", "Home", "home"),
    ("/models", "Models", "models"),
    ("/api", "API", "api"),
    ("/pricing", "Pricing", "pricing"),
    ("/docs", "Docs", "docs"),
    ("/faq", "FAQ", "faq"),
];

const BRAND_SVG: &str = r##"<svg class="nv-brand__mark" viewBox="258 352 584 432" fill="none" stroke="currentColor" stroke-width="30" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
  <path d="M300 710 V470 L380 390 L460 470 V710 M460 470 L540 390 L620 470 V710 M620 600 H700 L740 560 H770" />
  <g stroke-width="14"><circle cx="300" cy="740" r="30" /><circle cx="460" cy="740" r="30" /><circle cx="620" cy="740" r="30" /><circle cx="800" cy="560" r="30" /></g>
  <circle cx="800" cy="560" r="12" fill="#34d399" stroke="none" />
  <g fill="currentColor" stroke="none"><circle cx="380" cy="390" r="17" /><circle cx="540" cy="390" r="17" /></g>
</svg>"##;

const MOON_SVG: &str = r#"<svg class="icon-moon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9Z" /></svg>"#;
const SUN_SVG: &str = r#"<svg class="icon-sun" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="4" /><path d="M12 2v2" /><path d="M12 20v2" /><path d="m4.93 4.93 1.41 1.41" /><path d="m17.66 17.66 1.41 1.41" /><path d="M2 12h2" /><path d="M20 12h2" /><path d="m6.34 17.66-1.41 1.41" /><path d="m19.07 4.93-1.41 1.41" /></svg>"#;

fn nav_links(active: &str) -> String {
    NAV.iter()
        .map(|(href, label, route)| {
            let class = if *route == active {
                "nv-nav__link is-active"
            } else {
                "nv-nav__link"
            };
            format!(r#"<a class="{class}" href="{href}">{label}</a>"#)
        })
        .collect::<Vec<_>>()
        .join("")
}

fn drawer_links() -> String {
    NAV.iter()
        .enumerate()
        .map(|(index, (href, label, _))| {
            format!(
                r#"<a class="nv-drawer__link" href="{href}"><span>{:02}</span> {label}</a>"#,
                index + 1
            )
        })
        .collect::<Vec<_>>()
        .join("")
}

const SHELL: &str = r##"<!doctype html>
<html lang="{{lang}}" dir="{{dir}}" data-theme="{{theme}}">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover" />
  <meta name="theme-color" content="{{theme_color}}" />
  <script>document.documentElement.classList.add('js')</script>
  <title>{{title}}</title>
  <meta name="description" content="{{description}}" />
  <link rel="canonical" href="https://mycoder.store{{path}}" />
  <meta property="og:title" content="{{title}}" />
  <meta property="og:description" content="{{description}}" />
  <meta property="og:url" content="https://mycoder.store{{path}}" />
  <meta property="og:type" content="website" />
  <link rel="icon" href="/assets/favicon.svg" type="image/svg+xml" />
  <link rel="preconnect" href="https://fonts.googleapis.com" />
  <link rel="preconnect" href="https://fonts.gstatic.com" crossorigin />
  <link href="https://fonts.googleapis.com/css2?family=Chakra+Petch:wght@400;500;600;700&family=Sora:wght@200;300;400;500&family=JetBrains+Mono:wght@400;500;600&display=swap" rel="stylesheet" />
  <link rel="stylesheet" href="/assets/styles/tokens.css" />
  <link rel="stylesheet" href="/assets/styles/components.css" />
  <link rel="stylesheet" href="/assets/styles/sections.css" />
  <link rel="stylesheet" href="/assets/styles/site.css" />
</head>
<body data-route="{{route}}">
  <div class="nv-film" aria-hidden="true"></div>
  <div class="nv-progress" aria-hidden="true"></div>
  <a class="nv-sr" href="#main">Skip to main content</a>

  <header class="nv-nav" id="nvNav">
    <div class="nv-shell nv-nav__inner">
      <a class="nv-brand" href="/" aria-label="myCoder home">
        {{brand}}
        <span class="nv-brand__text">my<span>Coder</span></span>
      </a>
      <nav class="nv-nav__links" aria-label="Primary">{{nav_links}}</nav>
      <div class="nv-nav__actions">
        <form class="nv-lang-form" method="get" action="/lang">
          <input type="hidden" name="next" value="{{path}}" />
          <select name="code" aria-label="Language">{{lang_options}}</select>
          <button type="submit">Switch</button>
        </form>
        <a class="nv-theme-toggle" href="{{theme_href}}" aria-label="Switch to {{theme_next}} theme" title="{{theme_next}} theme">
          {{theme_icons}}
        </a>
        <a class="nv-btn nv-btn--primary" href="/buy">Buy tokens
          <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" aria-hidden="true"><path d="M5 12h14M13 6l6 6-6 6" /></svg>
        </a>
        <input type="checkbox" id="nvMenu" class="nv-menu-check" aria-label="Open navigation menu" />
        <label class="nv-burger" for="nvMenu" aria-hidden="true"><span></span><span></span><span></span></label>
      </div>
    </div>
  </header>

  <div class="nv-drawer" role="dialog" aria-modal="true" aria-label="Site navigation">
    <nav class="nv-drawer__links" aria-label="Mobile">{{drawer_links}}</nav>
    <div class="nv-drawer__actions">
      <a class="nv-theme-toggle nv-theme-toggle--labeled" href="{{theme_href}}">
        {{theme_icons}}
        <span>{{theme_next}} theme</span>
      </a>
      <a class="nv-btn nv-btn--primary" href="/buy">Buy tokens</a>
      <a class="nv-btn nv-btn--quiet" href="/check">Check API key</a>
      <form class="nv-lang-form nv-lang-form--drawer" method="get" action="/lang">
        <input type="hidden" name="next" value="{{path}}" />
        <select name="code" aria-label="Language">{{lang_options}}</select>
        <button type="submit">Switch</button>
      </form>
    </div>
  </div>

  <main id="main">{{content}}</main>

  <footer class="nv-footer">
    <div class="nv-shell">
      <div class="nv-footer__grid">
        <div class="nv-footer__col">
          <a class="nv-brand" href="/" style="margin-bottom: 1.2rem">
            {{brand}}
            <span class="nv-brand__text">my<span>Coder</span></span>
          </a>
          <p style="font-size: 0.87rem; line-height: 1.7; color: var(--nv-text-dim); max-width: 34ch">
            One API for frontier language models. Pay as you go, from $10.
          </p>
        </div>
        <div class="nv-footer__col">
          <h4>Platform</h4>
          <ul>
            <li><a href="/models">Model catalog</a></li>
            <li><a href="/pricing">Pricing</a></li>
            <li><a href="/api">API access</a></li>
            <li><a href="/buy">Buy tokens</a></li>
          </ul>
        </div>
        <div class="nv-footer__col">
          <h4>Developers</h4>
          <ul>
            <li><a href="/docs">Documentation</a></li>
            <li><a href="/docs#endpoints">Endpoints</a></li>
            <li><a href="/docs#errors">Error model</a></li>
            <li><a href="/faq">FAQ</a></li>
          </ul>
        </div>
        <div class="nv-footer__col">
          <h4>Account</h4>
          <ul>
            <li><a href="/buy">Top up balance</a></li>
            <li><a href="/check">Check API key</a></li>
            <li><a href="/pricing">Rate card</a></li>
          </ul>
        </div>
      </div>
      <div class="nv-footer__bottom">
        <span>© 2026 myCoder · mycoder.store</span>
        <span>Prices per 1M tokens · no subscription</span>
      </div>
    </div>
  </footer>
  <script src="/assets/scripts/motion.js" defer></script>
  <script src="/assets/scripts/prices.js" defer></script>
</body>
</html>"##;

pub fn render(
    meta: &PageMeta,
    theme: Theme,
    lang: crate::i18n::Lang,
    path: &str,
    content: &str,
) -> String {
    let theme_href = format!("/theme?mode={}&next={}", theme.next(), path);
    let theme_icons = format!("{MOON_SVG}{SUN_SVG}");
    let lang_options = crate::i18n::Lang::ALL
        .iter()
        .map(|candidate| {
            let selected = if *candidate == lang { " selected" } else { "" };
            format!(
                r#"<option value="{}"{selected}>{}</option>"#,
                candidate.code(),
                candidate.endonym()
            )
        })
        .collect::<String>();
    let html = fill(
        SHELL,
        &[
            ("lang", lang.code()),
            ("dir", lang.dir()),
            ("lang_options", &lang_options),
            ("theme", theme.as_str()),
            ("theme_color", theme.theme_color()),
            ("title", &esc(meta.title)),
            ("description", &esc(meta.description)),
            ("path", &esc(meta.path)),
            ("route", meta.route),
            ("brand", BRAND_SVG),
            ("nav_links", &nav_links(meta.route)),
            ("drawer_links", &drawer_links()),
            ("theme_href", &esc(&theme_href)),
            ("theme_next", theme.next()),
            ("theme_icons", &theme_icons),
            ("content", content),
        ],
    );
    crate::i18n::translate(lang, &html)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cookie_parsing_finds_the_saved_theme() {
        assert_eq!(Theme::from_cookie("a=1; mycoder-theme=dark; b=2"), Some(Theme::Dark));
        assert_eq!(Theme::from_cookie("mycoder-theme=light"), Some(Theme::Light));
        assert_eq!(Theme::from_cookie("mycoder-theme=neon"), None);
        assert_eq!(Theme::from_cookie(""), None);
    }

    #[test]
    fn theme_round_trips() {
        assert_eq!(Theme::Light.next(), "dark");
        assert_eq!(Theme::Dark.next(), "light");
    }

    #[test]
    fn shell_has_no_leftover_placeholders() {
        let meta = PageMeta {
            title: "Test",
            description: "Desc",
            path: "/test",
            route: "home",
        };
        let page = render(&meta, Theme::Light, crate::i18n::Lang::En, "/test", "<p>body</p>");
        assert!(!page.contains("{{"), "unfilled placeholder in shell");
        assert!(page.contains("https://mycoder.store/test"));
        assert!(page.contains("<p>body</p>"));
    }

    #[test]
    fn shell_loads_the_motion_script_and_js_gate() {
        let meta = PageMeta {
            title: "Test",
            description: "Desc",
            path: "/test",
            route: "home",
        };
        let page = render(&meta, Theme::Light, crate::i18n::Lang::En, "/test", "<p>body</p>");
        // The gate marks the document before first paint so the hidden
        // initial states only apply when motion.js will reveal them.
        assert!(page.contains("<script>document.documentElement.classList.add('js')</script>"));
        assert!(page.contains(r#"<script src="/assets/scripts/motion.js" defer></script>"#));
    }
}
