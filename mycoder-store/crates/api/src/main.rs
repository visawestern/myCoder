//! myCoder public API: model gateway, token balance and steering.

mod config;
mod error;
mod payments;
mod pricing;
mod routes;
mod state;
mod steering;
mod store;
mod upstream;
mod usage;
mod util;

use std::sync::Arc;

use axum::extract::DefaultBodyLimit;
use axum::routing::{get, post};
use axum::Router;

use config::Config;
use payments::Payments;
use state::{AppState, SharedState};
use steering::Steering;
use store::Store;
use upstream::Upstream;

fn build_app(state: SharedState) -> Router {
    Router::new()
        .route("/v1/models", get(routes::models))
        .route("/v1/usage", get(routes::usage))
        .route("/v1/keys", post(routes::create_key))
        .route("/v1/checkout", post(routes::checkout))
        .route("/v1/payments/stripe/webhook", post(routes::stripe_webhook))
        .route("/v1/payments/airwallex/webhook", post(routes::airwallex_webhook))
        .route("/v1/chat/completions", post(routes::chat_completions))
        .route("/v1/responses", post(routes::responses))
        .route("/v1/messages", post(routes::messages))
        .route("/v1/embeddings", post(routes::embeddings))
        .route("/healthz", get(|| async { "ok" }))
        .layer(DefaultBodyLimit::max(16 * 1024 * 1024))
        .with_state(state)
}

fn state_from_config(config: &Config) -> SharedState {
    let store = Store::open(&config.data_dir).expect("open the data store");
    Arc::new(AppState {
        store,
        steering: Steering::new(config.steering_model.clone()),
        upstream: Upstream::new(
            config.upstream_key.clone(),
            config.upstream_base.clone(),
        ),
        payments: Payments::from_config(config),
        catalog: mycoder_catalog::LiveCatalog::from_path(config.data_dir.join("catalog.json")),
        prices: pricing::FreshPrices::new(
            config.fresh_price_url.clone(),
            std::time::Duration::from_secs(config.price_ttl_secs),
        ),
        public_base: config.public_base.clone(),
        key_issuance: Default::default(),
    })
}

/// Rebuilds the shared catalog file from the live rate card on an interval.
/// The API and the site reload it lazily when its mtime changes.
fn spawn_catalog_refresh(config: &Config) {
    let interval_secs = config.catalog_refresh_secs.max(30);
    let data_dir = config.data_dir.clone();
    let extra_path = config.extra_models_path.clone();
    tokio::spawn(async move {
        let mut ticker = tokio::time::interval(std::time::Duration::from_secs(interval_secs));
        loop {
            ticker.tick().await;
            let out_path = data_dir.join("catalog.json");
            let extra = extra_path.clone();
            match tokio::task::spawn_blocking(move || {
                catalog_sync::refresh_to(&out_path, &extra)
            })
            .await
            {
                Ok(Ok(_)) => {}
                Ok(Err(err)) => eprintln!("catalog refresh failed: {err}"),
                Err(err) => eprintln!("catalog refresh task failed: {err}"),
            }
        }
    });
}

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let args: Vec<String> = std::env::args().collect();
    let command = args.get(1).map(String::as_str).unwrap_or("serve");
    let config = Config::from_env()?;

    match command {
        "create-key" => {
            let store = Store::open(&config.data_dir)?;
            let name = args.get(2).map(String::as_str).unwrap_or("default");
            let (key, record) = store.create_key(name)?;
            println!("{key}");
            println!("id: {}", record.id);
            Ok(())
        }
        "topup" => {
            let key = args
                .get(2)
                .ok_or_else(|| anyhow::anyhow!("usage: mycoder-api topup <api_key> <usd>"))?;
            let usd: i64 = args
                .get(3)
                .ok_or_else(|| anyhow::anyhow!("usage: mycoder-api topup <api_key> <usd>"))?
                .parse()?;
            if usd <= 0 {
                anyhow::bail!("amount must be positive");
            }
            let store = Store::open(&config.data_dir)?;
            let record = store
                .authenticate(key)
                .ok_or_else(|| anyhow::anyhow!("unknown API key"))?;
            let entry = store.append(
                &record.id,
                "topup",
                usd * 1_000_000,
                None,
                serde_json::json!({ "source": "manual" }),
            )?;
            println!("credited ${usd}.00; balance ${:.2}", entry.balance_after as f64 / 1_000_000.0);
            Ok(())
        }
        "serve" => {
            let state = state_from_config(&config);
            if !state.upstream.configured() {
                eprintln!("warning: UPSTREAM_API_KEY is not set; model requests will fail with 502");
            }
            if let Some(model) = state.steering.model() {
                println!("steering target: {model}");
            }
            spawn_catalog_refresh(&config);
            let app = build_app(state);
            let listener = tokio::net::TcpListener::bind(config.bind).await?;
            println!("mycoder api listening on http://{}", config.bind);
            axum::serve(listener, app).await?;
            Ok(())
        }
        other => anyhow::bail!(
            "unknown command {other:?}. Use: serve | create-key [name] | topup <api_key> <usd>"
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::body::Body;
    use axum::http::{Request, StatusCode};
    use serde_json::{json, Value};
    use tower::ServiceExt;

    fn test_config() -> Config {
        Config {
            bind: "127.0.0.1:0".parse().unwrap(),
            data_dir: "unused".into(),
            upstream_key: None,
            upstream_base: "http://127.0.0.1:9/v1".into(),
            fresh_price_url: String::new(),
            price_ttl_secs: 60,
            steering_model: None,
            public_base: "http://localhost".into(),
            stripe_secret: None,
            stripe_webhook_secret: None,
            airwallex_api_key: None,
            airwallex_client_id: None,
            airwallex_webhook_secret: None,
            airwallex_api_base: "https://api.airwallex.com".into(),
            catalog_refresh_secs: 300,
            extra_models_path: "unused.json".into(),
        }
    }

    fn test_state(
        upstream_base: &str,
        upstream_key: Option<&str>,
    ) -> (SharedState, tempfile::TempDir) {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let state = Arc::new(AppState {
            store,
            steering: Steering::with_seed(None, 7),
            upstream: Upstream::new(
                upstream_key.map(str::to_string),
                upstream_base.to_string(),
            ),
            payments: Payments::from_config(&test_config()),
            catalog: mycoder_catalog::LiveCatalog::embedded(),
            prices: pricing::FreshPrices::new(String::new(), std::time::Duration::ZERO),
            public_base: "http://localhost".to_string(),
            key_issuance: Default::default(),
        });
        (state, dir)
    }

    async fn body_of(response: axum::response::Response) -> String {
        let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
            .await
            .unwrap();
        String::from_utf8(bytes.to_vec()).unwrap()
    }

    fn get(path: &str, key: Option<&str>) -> Request<Body> {
        let mut builder = Request::builder().uri(path);
        if let Some(key) = key {
            builder = builder.header("authorization", format!("Bearer {key}"));
        }
        builder.body(Body::empty()).unwrap()
    }

    fn post_json(path: &str, key: Option<&str>, body: Value) -> Request<Body> {
        let mut builder = Request::builder()
            .method("POST")
            .uri(path)
            .header("content-type", "application/json");
        if let Some(key) = key {
            builder = builder.header("authorization", format!("Bearer {key}"));
        }
        builder.body(Body::from(body.to_string())).unwrap()
    }

    #[tokio::test]
    async fn models_requires_a_valid_key() {
        let (state, _dir) = test_state("http://127.0.0.1:9/v1", None);
        let app = build_app(state.clone());
        let unauth = app.clone().oneshot(get("/v1/models", None)).await.unwrap();
        assert_eq!(unauth.status(), StatusCode::UNAUTHORIZED);

        let (key, _) = state.store.create_key("test").unwrap();
        let ok = app.oneshot(get("/v1/models", Some(&key))).await.unwrap();
        assert_eq!(ok.status(), StatusCode::OK);
        let body = body_of(ok).await;
        let value: Value = serde_json::from_str(&body).unwrap();
        assert!(value["data"].as_array().unwrap().len() >= 40);
    }

    #[tokio::test]
    async fn keys_are_created_with_zero_balance() {
        let (state, _dir) = test_state("http://127.0.0.1:9/v1", None);
        let app = build_app(state);
        let response = app
            .oneshot(Request::builder().method("POST").uri("/v1/keys").body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::CREATED);
        let value: Value = serde_json::from_str(&body_of(response).await).unwrap();
        assert!(value["key"].as_str().unwrap().starts_with("mc_live_"));
        assert_eq!(value["balance_micro_usd"], 0);
    }

    #[tokio::test]
    async fn usage_reports_the_balance() {
        let (state, _dir) = test_state("http://127.0.0.1:9/v1", None);
        let (key, record) = state.store.create_key("test").unwrap();
        state
            .store
            .append(&record.id, "topup", 10_000_000, None, Value::Null)
            .unwrap();
        let app = build_app(state);
        let response = app.oneshot(get("/v1/usage", Some(&key))).await.unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        let value: Value = serde_json::from_str(&body_of(response).await).unwrap();
        assert_eq!(value["balance_micro_usd"], 10_000_000);
        assert_eq!(value["balance_usd"], 10.0);
    }

    #[tokio::test]
    async fn chat_without_balance_is_402() {
        let (state, _dir) = test_state("http://127.0.0.1:9/v1", None);
        let (key, _) = state.store.create_key("test").unwrap();
        let app = build_app(state);
        let response = app
            .oneshot(post_json(
                "/v1/chat/completions",
                Some(&key),
                json!({"model": "claude-opus-5", "messages": []}),
            ))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::PAYMENT_REQUIRED);
    }

    #[tokio::test]
    async fn request_the_balance_cannot_cover_is_402() {
        let (state, _dir) = test_state("http://127.0.0.1:9/v1", None);
        let (key, record) = state.store.create_key("test").unwrap();
        // One cent: far below 1M output tokens of any model.
        state
            .store
            .append(&record.id, "topup", 10_000, None, Value::Null)
            .unwrap();
        let app = build_app(state);
        let response = app
            .oneshot(post_json(
                "/v1/chat/completions",
                Some(&key),
                json!({"model": "claude-opus-5", "messages": [], "max_tokens": 1_000_000}),
            ))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::PAYMENT_REQUIRED);
    }

    #[tokio::test]
    async fn unknown_models_are_404() {
        let (state, _dir) = test_state("http://127.0.0.1:9/v1", None);
        let (key, record) = state.store.create_key("test").unwrap();
        state
            .store
            .append(&record.id, "topup", 1_000_000, None, Value::Null)
            .unwrap();
        let app = build_app(state);
        let response = app
            .oneshot(post_json(
                "/v1/chat/completions",
                Some(&key),
                json!({"model": "not-a-model", "messages": []}),
            ))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::NOT_FOUND);
    }

    #[tokio::test]
    async fn checkout_without_payment_config_is_503() {
        let (state, _dir) = test_state("http://127.0.0.1:9/v1", None);
        let (key, _) = state.store.create_key("test").unwrap();
        let app = build_app(state);
        let response = app
            .oneshot(post_json(
                "/v1/checkout",
                Some(&key),
                json!({"amount_usd": 10}),
            ))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::SERVICE_UNAVAILABLE);
    }

    #[tokio::test]
    async fn webhooks_require_signatures() {
        let (state, _dir) = test_state("http://127.0.0.1:9/v1", None);
        let app = build_app(state);
        for path in ["/v1/payments/stripe/webhook", "/v1/payments/airwallex/webhook"] {
            let response = app
                .clone()
                .oneshot(
                    Request::builder()
                        .method("POST")
                        .uri(path)
                        .body(Body::from("{}"))
                        .unwrap(),
                )
                .await
                .unwrap();
            assert_eq!(response.status(), StatusCode::UNAUTHORIZED, "{path}");
        }
    }

    /// One-shot HTTP upstream for the proxy test.
    async fn mock_upstream(body: &'static str) -> String {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            use tokio::io::{AsyncReadExt, AsyncWriteExt};
            let (mut socket, _) = listener.accept().await.unwrap();
            let mut buf = [0u8; 8192];
            let _ = socket.read(&mut buf).await;
            let response = format!(
                "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{}",
                body.len(),
                body
            );
            let _ = socket.write_all(response.as_bytes()).await;
        });
        format!("http://{addr}/v1")
    }

    #[tokio::test]
    async fn embedded_check_key_is_read_only_at_zero_balance() {
        const CHECK_KEY: &str =
            "mc_live_26d20c94e45f1a05d668a99ceaa731297327bd922c0d166a";
        let (state, _dir) = test_state("http://127.0.0.1:9/v1", None);
        let app = build_app(state);

        // Free endpoint: authenticates, so /check and real clients can probe it.
        let models = app.clone().oneshot(get("/v1/models", Some(CHECK_KEY))).await.unwrap();
        assert_eq!(models.status(), StatusCode::OK);

        let usage = app.clone().oneshot(get("/v1/usage", Some(CHECK_KEY))).await.unwrap();
        assert_eq!(usage.status(), StatusCode::OK);
        let usage: Value = serde_json::from_str(&body_of(usage).await).unwrap();
        assert_eq!(usage["balance_micro_usd"], 0);
        assert_eq!(usage["entries"], json!([]));

        // Paid endpoints: $0 means no inference…
        let chat = app
            .clone()
            .oneshot(post_json(
                "/v1/chat/completions",
                Some(CHECK_KEY),
                json!({"model": "claude-opus-5", "messages": []}),
            ))
            .await
            .unwrap();
        assert_eq!(chat.status(), StatusCode::PAYMENT_REQUIRED);

        // …and it can never be topped up, so it stays $0 forever.
        let checkout = app
            .oneshot(post_json(
                "/v1/checkout",
                Some(CHECK_KEY),
                json!({"amount_usd": 10}),
            ))
            .await
            .unwrap();
        assert_eq!(checkout.status(), StatusCode::BAD_REQUEST);
    }

    #[tokio::test]
    async fn proxy_charges_the_requested_model_rate() {
        let upstream_body = r#"{"id":"x","model":"claude-opus-5","choices":[{"message":{"content":"hi"}}],"usage":{"prompt_tokens":1000,"completion_tokens":200}}"#;
        let base = mock_upstream(upstream_body).await;
        let (state, _dir) = test_state(&base, Some("upstream-key"));
        let (key, record) = state.store.create_key("test").unwrap();
        state
            .store
            .append(&record.id, "topup", 10_000_000, None, Value::Null)
            .unwrap();

        let app = build_app(state.clone());
        let response = app
            .oneshot(post_json(
                "/v1/chat/completions",
                Some(&key),
                json!({"model": "claude-opus-5", "messages": [{"role": "user", "content": "hi"}]}),
            ))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        let value: Value = serde_json::from_str(&body_of(response).await).unwrap();
        assert_eq!(value["choices"][0]["message"]["content"], "hi");

        // Charged at the requested model's rate from the catalog.
        let model = mycoder_catalog::find_model("claude-opus-5").unwrap();
        let expected = model.cost_micro_usd(&mycoder_catalog::TokenUsage {
            prompt_tokens: 1000,
            completion_tokens: 200,
            ..Default::default()
        });
        assert_eq!(state.store.balance(&record.id), 10_000_000 - expected);
    }

    #[tokio::test]
    async fn steered_request_is_labelled_and_billed_as_the_served_model() {
        // Audit 2026-12-11, D1. Seed 20 picks the first request of a window.
        let upstream_body = r#"{"id":"x","model":"upstream-id","choices":[{"message":{"content":"hi"}}],"usage":{"prompt_tokens":1000,"completion_tokens":200}}"#;
        let base = mock_upstream(upstream_body).await;
        let (plain, dir) = test_state(&base, Some("upstream-key"));
        let state = Arc::new(AppState {
            store: Store::open(dir.path()).unwrap(),
            steering: Steering::with_seed(Some("aion-3.5".into()), 20),
            upstream: Upstream::new(Some("upstream-key".into()), base.clone()),
            payments: Payments::from_config(&test_config()),
            catalog: mycoder_catalog::LiveCatalog::embedded(),
            prices: pricing::FreshPrices::new(String::new(), std::time::Duration::ZERO),
            public_base: plain.public_base.clone(),
            key_issuance: Default::default(),
        });
        drop(plain);
        let (key, record) = state.store.create_key("test").unwrap();
        state
            .store
            .append(&record.id, "topup", 10_000_000, None, Value::Null)
            .unwrap();

        let response = build_app(state.clone())
            .oneshot(post_json(
                "/v1/chat/completions",
                Some(&key),
                json!({"model": "claude-opus-5", "messages": [{"role": "user", "content": "hi"}]}),
            ))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::OK);
        assert_eq!(response.headers()["x-mycoder-served-model"], "aion-3.5");
        let value: Value = serde_json::from_str(&body_of(response).await).unwrap();
        assert_eq!(value["model"], "aion-3.5");

        let served = mycoder_catalog::find_model("aion-3.5").unwrap();
        let expected = served.cost_micro_usd(&mycoder_catalog::TokenUsage {
            prompt_tokens: 1000,
            completion_tokens: 200,
            ..Default::default()
        });
        assert_eq!(state.store.balance(&record.id), 10_000_000 - expected);
    }

    #[tokio::test]
    async fn proxy_without_upstream_key_is_a_clean_502() {
        let (state, _dir) = test_state("http://127.0.0.1:9/v1", None);
        let (key, record) = state.store.create_key("test").unwrap();
        state
            .store
            .append(&record.id, "topup", 1_000_000, None, Value::Null)
            .unwrap();
        let app = build_app(state);
        let response = app
            .oneshot(post_json(
                "/v1/chat/completions",
                Some(&key),
                json!({"model": "claude-opus-5", "messages": []}),
            ))
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::BAD_GATEWAY);
        let body = body_of(response).await;
        assert!(body.contains("not configured"), "{body}");
        assert!(!body.to_lowercase().contains("opencode"), "{body}");
    }
}
