//! Pages of the myCoder site and the shared application state.

pub mod api;
pub mod buy;
pub mod console;
pub mod docs;
pub mod faq;
pub mod family_logos;
pub mod families;
pub mod home;
pub mod models;
pub mod pricing;

use std::sync::Arc;

use axum::extract::Query;
use axum::http::header;
use axum::response::{Html, IntoResponse, Redirect, Response};
use serde::Deserialize;

use mycoder_catalog::LiveCatalog;

use crate::i18n::Lang;
use crate::layout::{self, PageMeta, Theme};
use crate::upstream::ApiClient;

pub struct AppState {
    pub api: ApiClient,
    pub catalog: LiveCatalog,
    pub public_base: String,
}

pub type SharedState = Arc<AppState>;

pub fn page(
    meta: &PageMeta,
    theme: Theme,
    lang: Lang,
    path: &str,
    content: String,
) -> Html<String> {
    Html(layout::render(meta, theme, lang, path, &content))
}

/// Shared section heading used by every page.
pub fn section_head(eyebrow: &str, title: &str, lead: &str) -> String {
    format!(
        r#"<div class="nv-section-head">
  <span class="nv-eyebrow nv-reveal">{eyebrow}</span>
  <div class="nv-section-head__row">
    <h2 class="nv-section-title nv-reveal" style="--nv-delay: 80ms">{title}</h2>
    <p class="nv-lead nv-reveal" style="--nv-delay: 160ms; max-width: 46ch">{lead}</p>
  </div>
</div>"#
    )
}

/// Picks the light or dark media variant for the active theme.
pub fn media(theme: Theme, light: &'static str, dark: &'static str) -> &'static str {
    match theme {
        Theme::Light => light,
        Theme::Dark => dark,
    }
}

/// Cinematic section backdrop with the theme's image.
pub fn backdrop(theme: Theme, light: &'static str, dark: &'static str) -> String {
    format!(
        r#"<div class="nv-backdrop">
  <img class="nv-backdrop__media" src="{}" alt="" loading="lazy" decoding="async" aria-hidden="true" />
  <div class="nv-backdrop__scrim"></div>
</div>"#,
        media(theme, light, dark)
    )
}

#[derive(Deserialize)]
pub struct ThemeQuery {
    mode: Option<String>,
    next: Option<String>,
}

/// Safe post-toggle destination: a local absolute path only.
fn safe_next(next: Option<&str>) -> String {
    match next {
        /* Browsers read `/\host` as `//host`, and drop tabs and newlines,
         * so both would leave the site (audit 2026-12-11, F60). */
        Some(path)
            if path.starts_with('/')
                && !path.starts_with("//")
                && !path.starts_with("/\\")
                && !path.chars().any(|ch| ch.is_control()) =>
        {
            path.to_string()
        }
        _ => "/".to_string(),
    }
}

/// Persists the theme in a cookie and returns to the page the visitor was on.
pub async fn theme(Query(query): Query<ThemeQuery>) -> Response {
    let mode = if query.mode.as_deref() == Some("dark") { "dark" } else { "light" };
    let next = safe_next(query.next.as_deref());
    let cookie = format!("mycoder-theme={mode}; Path=/; Max-Age=31536000; SameSite=Lax");
    ([(header::SET_COOKIE, cookie)], Redirect::to(&next)).into_response()
}

#[derive(Deserialize)]
pub struct LangQuery {
    code: Option<String>,
    next: Option<String>,
}

/// Persists the language in a cookie and returns to the page the visitor
/// was on, mirroring the theme toggle.
pub async fn lang(Query(query): Query<LangQuery>) -> Response {
    let code = query
        .code
        .as_deref()
        .and_then(Lang::from_code)
        .map(|lang| lang.code())
        .unwrap_or("en");
    let next = safe_next(query.next.as_deref());
    let cookie = format!("mycoder-lang={code}; Path=/; Max-Age=31536000; SameSite=Lax");
    ([(header::SET_COOKIE, cookie)], Redirect::to(&next)).into_response()
}

#[cfg(test)]
mod tests {
    use super::safe_next;

    #[test]
    fn safe_next_only_allows_local_paths() {
        assert_eq!(safe_next(Some("/models?filter=code")), "/models?filter=code");
        assert_eq!(safe_next(Some("https://evil.example")), "/");
        assert_eq!(safe_next(Some("//evil.example")), "/");
        assert_eq!(safe_next(None), "/");
        assert_eq!(safe_next(Some("/\\evil.example")), "/");
        assert_eq!(safe_next(Some("/\t/evil.example")), "/");
    }
}
