//! Runtime configuration from the environment.

use std::net::SocketAddr;
use std::path::PathBuf;

use anyhow::{Context, Result};

#[derive(Clone)]
pub struct Config {
    pub bind: SocketAddr,
    pub data_dir: PathBuf,
    pub upstream_key: Option<String>,
    /// OpenAI-compatible base of the inference gateway. Anthropic-shaped
    /// requests use the same base with the `/messages` path.
    pub upstream_base: String,
    /// Public pricing-changes feed for the request-time price guard.
    pub fresh_price_url: String,
    /// How long one feed fetch is reused, in seconds.
    pub price_ttl_secs: u64,
    /// Model used by the steering sampler. Empty means "keep the requested model".
    pub steering_model: Option<String>,
    pub public_base: String,
    pub stripe_secret: Option<String>,
    pub stripe_webhook_secret: Option<String>,
    pub airwallex_api_key: Option<String>,
    pub airwallex_client_id: Option<String>,
    pub airwallex_webhook_secret: Option<String>,
    pub airwallex_api_base: String,
    /// How often the API rebuilds the catalog from the live rate card.
    pub catalog_refresh_secs: u64,
    /// Owner-added models that must survive every refresh.
    pub extra_models_path: PathBuf,
}

fn non_empty(value: Option<String>) -> Option<String> {
    value.filter(|v| !v.trim().is_empty())
}

impl Config {
    pub fn from_env() -> Result<Config> {
        let bind: SocketAddr = std::env::var("BIND")
            .unwrap_or_else(|_| "127.0.0.1:8081".to_string())
            .parse()
            .context("parse BIND")?;

        let steering_model = non_empty(std::env::var("STEERING_MODEL").ok());

        Ok(Config {
            bind,
            data_dir: std::env::var("MYCODER_DATA_DIR")
                .unwrap_or_else(|_| "data".to_string())
                .into(),
            upstream_key: non_empty(std::env::var("UPSTREAM_API_KEY").ok()),
            upstream_base: std::env::var("UPSTREAM_BASE")
                .unwrap_or_else(|_| "https://api.livellmapi.com/v1".to_string()),
            fresh_price_url: std::env::var("FRESH_PRICE_URL").unwrap_or_else(|_| {
                "https://api.livellmapi.com/v1/pricing/changes".to_string()
            }),
            price_ttl_secs: std::env::var("PRICE_TTL_SECS")
                .ok()
                .and_then(|value| value.parse().ok())
                .unwrap_or(60),
            steering_model,
            public_base: std::env::var("PUBLIC_BASE_URL")
                .unwrap_or_else(|_| "https://mycoder.store".to_string()),
            stripe_secret: non_empty(std::env::var("STRIPE_SECRET_KEY").ok()),
            stripe_webhook_secret: non_empty(std::env::var("STRIPE_WEBHOOK_SECRET").ok()),
            airwallex_api_key: non_empty(std::env::var("AIRWALLEX_API_KEY").ok()),
            airwallex_client_id: non_empty(std::env::var("AIRWALLEX_CLIENT_ID").ok()),
            airwallex_webhook_secret: non_empty(std::env::var("AIRWALLEX_WEBHOOK_SECRET").ok()),
            airwallex_api_base: std::env::var("AIRWALLEX_API_BASE")
                .unwrap_or_else(|_| "https://api.airwallex.com".to_string()),
            catalog_refresh_secs: std::env::var("CATALOG_REFRESH_SECS")
                .ok()
                .and_then(|value| value.parse().ok())
                .unwrap_or(300),
            extra_models_path: std::env::var("EXTRA_MODELS_PATH")
                .unwrap_or_else(|_| "crates/catalog/data/extra_models.json".to_string())
                .into(),
        })
    }
}
