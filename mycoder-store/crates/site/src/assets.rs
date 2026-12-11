//! Static asset serving for the site's own CSS, media, and favicon.

use axum::extract::Path;
use axum::http::{header, StatusCode};
use axum::response::{IntoResponse, Response};

fn content_type(path: &str) -> &'static str {
    match path.rsplit('.').next().unwrap_or("") {
        "css" => "text/css; charset=utf-8",
        "js" => "text/javascript; charset=utf-8",
        "svg" => "image/svg+xml",
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "webp" => "image/webp",
        "mp4" => "video/mp4",
        "webm" => "video/webm",
        "json" => "application/json",
        "ico" => "image/x-icon",
        "woff2" => "font/woff2",
        _ => "application/octet-stream",
    }
}

/// Reject traversal: every segment must be a plain name.
fn safe_path(raw: &str) -> Option<String> {
    let segments: Vec<&str> = raw
        .split('/')
        .filter(|s| !s.is_empty())
        .collect();
    if segments.is_empty()
        || segments
            .iter()
            .any(|s| *s == "." || *s == ".." || s.contains('\\') || s.contains('\0'))
    {
        return None;
    }
    Some(segments.join("/"))
}

pub async fn serve(Path(path): Path<String>) -> Response {
    let Some(relative) = safe_path(&path) else {
        return (StatusCode::BAD_REQUEST, "bad path").into_response();
    };

    let root = std::env::var("SITE_ASSETS").unwrap_or_else(|_| "crates/site/public".to_string());
    let file = std::path::Path::new(&root).join("assets").join(&relative);

    match tokio::fs::read(&file).await {
        Ok(bytes) => (
            [(header::CONTENT_TYPE, content_type(&relative))],
            bytes,
        )
            .into_response(),
        Err(_) => (StatusCode::NOT_FOUND, "not found").into_response(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn traversal_is_rejected() {
        assert!(safe_path("../Cargo.toml").is_none());
        assert!(safe_path("styles/../../secret").is_none());
        assert!(safe_path("").is_none());
    }

    #[test]
    fn plain_asset_paths_survive() {
        assert_eq!(safe_path("styles/site.css").as_deref(), Some("styles/site.css"));
        assert_eq!(safe_path("/media/hero-loop.mp4").as_deref(), Some("media/hero-loop.mp4"));
    }

    #[test]
    fn content_types_are_known() {
        assert_eq!(content_type("a.css"), "text/css; charset=utf-8");
        assert_eq!(content_type("scripts/motion.js"), "text/javascript; charset=utf-8");
        assert_eq!(content_type("a.mp4"), "video/mp4");
        assert_eq!(content_type("a.unknown"), "application/octet-stream");
    }
}
