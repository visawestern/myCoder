//! myCoder site: server-rendered in Rust. The one small script
//! (motion.js) is progressive enhancement only; pages work without it.

mod assets;
mod html;
mod i18n;
mod layout;
mod pages;
mod upstream;

use std::net::SocketAddr;
use std::sync::Arc;

use axum::extract::{DefaultBodyLimit, State};
use axum::http::header;
use axum::middleware;
use axum::response::IntoResponse;
use axum::routing::{get, post};
use axum::Router;

use pages::AppState;
use pages::SharedState;
use upstream::ApiClient;

async fn robots() -> impl IntoResponse {
    (
        [(header::CONTENT_TYPE, "text/plain; charset=utf-8")],
        "User-agent: *\nAllow: /\nSitemap: https://mycoder.store/sitemap.xml\n",
    )
}

async fn sitemap(State(state): State<SharedState>) -> impl IntoResponse {
    let catalog = state.catalog.snapshot();
    let lastmod = &catalog.generated_at;
    let urls = ["/", "/models", "/pricing", "/api", "/docs", "/faq", "/check", "/buy"]
        .into_iter()
        .map(|path| {
            format!(
                "<url><loc>https://mycoder.store{path}</loc><lastmod>{lastmod}</lastmod></url>"
            )
        })
        .collect::<String>();
    (
        [(header::CONTENT_TYPE, "application/xml; charset=utf-8")],
        format!(
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?><urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">{urls}</urlset>"
        ),
    )
}

fn build_app(state: SharedState) -> Router {
    Router::new()
        .route("/", get(pages::home::home))
        .route("/models", get(pages::models::models))
        .route("/api/prices.json", get(pages::models::prices_json))
        .route("/pricing", get(pages::pricing::pricing))
        .route("/api", get(pages::api::api))
        .route("/docs", get(pages::docs::docs))
        .route("/faq", get(pages::faq::faq))
        .route("/check", get(pages::console::check_form).post(pages::console::check_submit))
        .route("/buy", get(pages::buy::buy_form).post(pages::buy::buy_submit))
        .route("/key", post(pages::buy::create_key_submit))
        .route("/buy/success", get(pages::buy::buy_success))
        .route("/buy/cancel", get(pages::buy::buy_cancel))
        .route("/theme", get(pages::theme))
        .route("/lang", get(pages::lang))
        .route("/assets/{*path}", get(assets::serve))
        .route("/robots.txt", get(robots))
        .route("/sitemap.xml", get(sitemap))
        .route("/healthz", get(|| async { "ok" }))
        .layer(DefaultBodyLimit::max(1024 * 1024))
        .layer(middleware::from_fn(layout::theme_middleware))
        .layer(middleware::from_fn(i18n::lang_middleware))
        .with_state(state)
}

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let api_base = std::env::var("MYCODER_API_BASE")
        .unwrap_or_else(|_| "https://api.mycoder.store/v1".to_string());
    let state = Arc::new(AppState {
        api: ApiClient::new(api_base),
        catalog: mycoder_catalog::LiveCatalog::from_path(
            std::env::var("CATALOG_PATH").unwrap_or_else(|_| "data/catalog.json".to_string()),
        ),
        public_base: std::env::var("PUBLIC_BASE_URL")
            .unwrap_or_else(|_| "https://mycoder.store".to_string()),
    });

    let app = build_app(state);

    let addr: SocketAddr = std::env::var("BIND")
        .unwrap_or_else(|_| "127.0.0.1:8080".to_string())
        .parse()?;
    let listener = tokio::net::TcpListener::bind(addr).await?;
    println!("mycoder site listening on http://{addr}");
    axum::serve(listener, app).await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::body::Body;
    use axum::http::{Request, StatusCode};
    use tower::ServiceExt;

    fn test_state() -> SharedState {
        Arc::new(AppState {
            api: ApiClient::new("http://127.0.0.1:9/v1"),
            catalog: mycoder_catalog::LiveCatalog::embedded(),
            public_base: "http://localhost".to_string(),
        })
    }

    async fn body_of(response: axum::response::Response) -> String {
        let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
            .await
            .unwrap();
        String::from_utf8(bytes.to_vec()).unwrap()
    }

    #[tokio::test]
    async fn every_page_renders_without_placeholders_or_upstream_branding() {
        let app = build_app(test_state());
        for path in [
            "/",
            "/models",
            "/models?filter=code",
            "/pricing",
            "/pricing?model=gpt-6.2-astra&tokens=9000&requests=10",
            "/api",
            "/docs",
            "/faq",
            "/check",
            "/buy",
            "/buy?amount=25",
        ] {
            let response = app
                .clone()
                .oneshot(Request::builder().uri(path).body(Body::empty()).unwrap())
                .await
                .unwrap();
            assert_eq!(response.status(), StatusCode::OK, "{path}");
            let body = body_of(response).await;
            assert!(!body.contains("{{"), "{path}: leftover placeholder");
            let lower = body.to_lowercase();
            assert!(!lower.contains("opencode"), "{path}: upstream branding");
            assert!(!lower.contains(">zen<"), "{path}: upstream branding");
            assert!(!lower.contains("illustrative"), "{path}: demo copy");
        }
    }

    #[tokio::test]
    async fn motion_animations_are_wired_into_every_page() {
        let app = build_app(test_state());
        for path in ["/", "/models", "/pricing"] {
            let response = app
                .clone()
                .oneshot(Request::builder().uri(path).body(Body::empty()).unwrap())
                .await
                .unwrap();
            assert_eq!(response.status(), StatusCode::OK, "{path}");
            let body = body_of(response).await;
            assert!(body.contains("/assets/scripts/motion.js"), "{path}: motion script");
            // Reveal/mask elements start un-revealed; motion.js adds `is-in`
            // on scroll. Server-rendering `is-in` would skip the animation.
            assert!(!body.contains("nv-reveal is-in"), "{path}: reveal pre-revealed");
            assert!(!body.contains("nv-mask-line is-in"), "{path}: mask pre-revealed");
        }

        let home = body_of(
            app.oneshot(Request::builder().uri("/").body(Body::empty()).unwrap())
                .await
                .unwrap(),
        )
        .await;
        // Stagger delays restored from the previous site.
        assert!(home.contains("--nv-delay: 120ms"), "hero actions stagger");
        assert!(home.contains("--nv-delay: 240ms"), "hero rail stagger");
        assert!(home.contains("--nv-delay: 80ms"), "section title stagger");
        assert!(home.contains("--nv-delay: 160ms"), "section lead stagger");
    }

    fn get_with(path: &str, name: &str, value: &str) -> Request<Body> {
        Request::builder()
            .uri(path)
            .header(name, value)
            .body(Body::empty())
            .unwrap()
    }

    #[tokio::test]
    async fn russian_cookie_translates_the_home_page() {
        let app = build_app(test_state());
        let response = app
            .oneshot(get_with("/", "cookie", "mycoder-lang=ru"))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        let body = body_of(response).await;
        assert!(body.contains(r#"lang="ru""#), "html lang attribute");
        assert!(body.contains("Купить токены"), "translated nav CTA");
        assert!(!body.contains("Explore the catalog"), "no English hero CTA left");
        assert!(!body.contains("Skip to main content"), "no English skip link left");
    }

    #[tokio::test]
    async fn german_cookie_translates_model_descriptions() {
        let app = build_app(test_state());
        let response = app
            .oneshot(get_with("/models", "cookie", "mycoder-lang=de"))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        let body = body_of(response).await;
        assert!(!body.contains("language model routed through the myCoder gateway"));
        assert!(!body.contains("for semantic search and retrieval"));
        assert!(body.contains("Sprachmodell"), "translated description suffix");
    }

    #[tokio::test]
    async fn language_endpoint_sets_cookie_and_redirects() {
        let app = build_app(test_state());
        let response = app
            .clone()
            .oneshot(get_with("/lang?code=es&next=/pricing", "cookie", ""))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::SEE_OTHER);
        assert_eq!(response.headers()["location"], "/pricing");
        let cookie = response.headers()["set-cookie"].to_str().unwrap();
        assert!(cookie.contains("mycoder-lang=es"), "{cookie}");

        let page = app
            .oneshot(get_with("/pricing", "cookie", "mycoder-lang=es"))
            .await
            .unwrap();
        let body = body_of(page).await;
        assert!(body.contains(r#"lang="es""#));
        assert!(body.contains("Comprar tokens"), "translated nav CTA");
    }

    #[tokio::test]
    async fn accept_language_selects_japanese() {
        let app = build_app(test_state());
        let response = app
            .oneshot(get_with("/faq", "accept-language", "ja-JP,ja;q=0.9"))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        let body = body_of(response).await;
        assert!(body.contains(r#"lang="ja""#));
        assert!(!body.contains("Is there a subscription?"));
    }

    #[tokio::test]
    async fn arabic_sets_rtl_direction() {
        let app = build_app(test_state());
        let response = app
            .oneshot(get_with("/", "cookie", "mycoder-lang=ar"))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        let body = body_of(response).await;
        assert!(body.contains(r#"dir="rtl""#));
    }

    #[tokio::test]
    async fn models_page_does_not_auto_open_the_first_group() {
        let app = build_app(test_state());
        let response = app
            .oneshot(Request::builder().uri("/models").body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        let body = body_of(response).await;
        assert!(
            !body.contains(r#"<details class="nv-vgroup" open>"#),
            "no family group should start expanded on the default catalog view"
        );
    }

    #[tokio::test]
    async fn prices_endpoint_returns_the_catalog_rates() {
        let app = build_app(test_state());
        let response = app
            .oneshot(Request::builder().uri("/api/prices.json").body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        let value: serde_json::Value = serde_json::from_str(&body_of(response).await).unwrap();
        let first = &mycoder_catalog::models()[0];
        assert_eq!(
            value["models"][&first.id]["input"].as_f64().unwrap(),
            first.headline().input
        );
    }

    #[tokio::test]
    async fn the_models_page_carries_live_price_hooks() {
        let app = build_app(test_state());
        let response = app
            .oneshot(Request::builder().uri("/models").body(Body::empty()).unwrap())
            .await
            .unwrap();
        let body = body_of(response).await;
        assert!(body.contains("data-model="), "model items must be addressable");
        assert!(body.contains(r#"data-spec="input""#), "the input rate must be addressable");
        assert!(body.contains("data-price-status"), "the loader status must be in the markup");
    }

    #[tokio::test]
    async fn check_rejects_an_empty_key_without_network() {
        let app = build_app(test_state());
        let response = app
            .oneshot(
                Request::builder()
                    .method("POST")
                    .uri("/check")
                    .header("content-type", "application/x-www-form-urlencoded")
                    .body(Body::from("api_key="))
                    .unwrap(),
            )
            .await
            .unwrap();
        let body = body_of(response).await;
        assert!(body.contains("Enter an API key first."));
    }

    #[tokio::test]
    async fn buy_rejects_less_than_ten_dollars_without_network() {
        let app = build_app(test_state());
        let response = app
            .oneshot(
                Request::builder()
                    .method("POST")
                    .uri("/buy")
                    .header("content-type", "application/x-www-form-urlencoded")
                    .body(Body::from("amount=5&api_key=mc_live_test"))
                    .unwrap(),
            )
            .await
            .unwrap();
        let body = body_of(response).await;
        assert!(body.contains("The minimum top-up is $10."));
    }
}
