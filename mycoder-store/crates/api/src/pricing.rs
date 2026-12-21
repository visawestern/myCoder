//! Request-time price guard.
//!
//! The catalog file is rebuilt every few minutes, but upstream rates move
//! inside that window. Right before a request is sent, the model's retail
//! brackets are rescaled from the public `GET /v1/pricing/changes` feed with
//! the same popularity markup the catalog sync applies. The margin then
//! holds in both directions: a rise is billed, a drop is passed on.
//!
//! The feed is cached for a short TTL and fetched by one request at a time;
//! when it cannot be reached the catalog price stays in force, and the
//! per-request `max_price` cap still bounds what upstream may charge.

use std::collections::HashMap;
use std::time::{Duration, Instant};

use mycoder_catalog::{Catalog, Model, PriceTier};
use serde_json::Value;
use tokio::sync::Mutex;

/// Live upstream rate for one model, USD per 1M tokens.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct UpstreamRate {
    pub input: f64,
    pub output: f64,
}

/// Reads `data[].model` with its input/output rates from the pricing feed.
/// Entries without a model id or without any positive rate are skipped.
pub fn parse_changes(value: &Value) -> HashMap<String, UpstreamRate> {
    let mut rates = HashMap::new();
    let Some(items) = value.get("data").and_then(Value::as_array) else {
        return rates;
    };
    for item in items {
        let id = item.get("model").and_then(Value::as_str);
        let input = item.get("input_per_mtok").and_then(Value::as_f64);
        let output = item.get("output_per_mtok").and_then(Value::as_f64);
        let (Some(id), Some(input), Some(output)) = (id, input, output) else {
            continue;
        };
        if id.is_empty() || (input <= 0.0 && output <= 0.0) {
            continue;
        }
        rates.insert(id.to_string(), UpstreamRate { input, output });
    }
    rates
}

fn round6(value: f64) -> f64 {
    (value * 1_000_000.0).round() / 1_000_000.0
}

/// Rescales every bracket of `model` onto the fresh upstream rate, keeping
/// the catalog's context brackets and markup. Without the stored upstream
/// fields (an older catalog) it returns one bracket priced at the feed rate
/// plus the markup, with cached reads at the platform's 0.1x input.
pub fn fresh_tiers(model: &Model, fresh: UpstreamRate, markup_percent: f64) -> Vec<PriceTier> {
    let base = model.headline();
    if let (Some(was_in), Some(was_out)) = (base.upstream_input, base.upstream_output) {
        if was_in > 0.0 && was_out > 0.0 {
            let in_factor = fresh.input / was_in;
            let out_factor = fresh.output / was_out;
            let scaled = model
                .tiers
                .iter()
                .map(|tier| PriceTier {
                    label: tier.label.clone(),
                    min_context: tier.min_context,
                    max_context: tier.max_context,
                    input: round6(tier.input * in_factor),
                    output: round6(tier.output * out_factor),
                    cached_read: tier.cached_read.map(|r| round6(r * in_factor)),
                    cached_write: tier.cached_write.map(|w| round6(w * in_factor)),
                    upstream_input: Some(fresh.input),
                    upstream_output: Some(fresh.output),
                })
                .collect();
            return scaled;
        }
    }
    let factor = 1.0 + markup_percent / 100.0;
    let input = round6(fresh.input * factor);
    let output = round6(fresh.output * factor);
    vec![PriceTier {
        label: None,
        min_context: 0,
        max_context: None,
        input,
        output,
        cached_read: Some(round6(input * 0.1)),
        cached_write: None,
        upstream_input: Some(fresh.input),
        upstream_output: Some(fresh.output),
    }]
}

/// Markup the catalog applied to this model, from its popularity rank.
pub fn markup_for(catalog: &Catalog, model_id: &str) -> f64 {
    let rank = catalog
        .models
        .iter()
        .position(|m| m.id == model_id)
        .unwrap_or(catalog.models.len());
    catalog_sync::markup_percent(rank)
}

#[derive(Default)]
struct Snapshot {
    rates: HashMap<String, UpstreamRate>,
    fetched_at: Option<Instant>,
}

/// TTL-cached reader of the upstream pricing feed.
pub struct FreshPrices {
    url: String,
    ttl: Duration,
    client: reqwest::Client,
    snapshot: Mutex<Snapshot>,
}

impl FreshPrices {
    pub fn new(url: impl Into<String>, ttl: Duration) -> Self {
        Self {
            url: url.into(),
            ttl,
            client: reqwest::Client::new(),
            snapshot: Mutex::new(Snapshot::default()),
        }
    }

    /// Fresh retail brackets for `model`, or `None` when the guard is
    /// disabled, the feed is unreachable, or it does not list the model.
    pub async fn tiers_for(&self, catalog: &Catalog, model: &Model) -> Option<Vec<PriceTier>> {
        if self.url.is_empty() {
            return None;
        }
        let rates = self.rates().await?;
        let fresh = *rates.get(&model.id)?;
        Some(fresh_tiers(model, fresh, markup_for(catalog, &model.id)))
    }

    async fn rates(&self) -> Option<HashMap<String, UpstreamRate>> {
        let mut snapshot = self.snapshot.lock().await;
        if let Some(at) = snapshot.fetched_at {
            if at.elapsed() < self.ttl {
                return Some(snapshot.rates.clone());
            }
        }
        match self.fetch().await {
            Ok(rates) => {
                snapshot.rates = rates.clone();
                snapshot.fetched_at = Some(Instant::now());
                Some(rates)
            }
            Err(err) => {
                eprintln!("price refresh failed: {err}");
                /* Last known rates beat a stale margin, and the retry waits
                 * one TTL so a dead feed is not hammered. */
                snapshot.fetched_at = Some(Instant::now());
                if snapshot.rates.is_empty() {
                    None
                } else {
                    Some(snapshot.rates.clone())
                }
            }
        }
    }

    async fn fetch(&self) -> reqwest::Result<HashMap<String, UpstreamRate>> {
        let value: Value = self
            .client
            .get(&self.url)
            .timeout(Duration::from_secs(2))
            .send()
            .await?
            .error_for_status()?
            .json()
            .await?;
        Ok(parse_changes(&value))
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    fn feed() -> Value {
        json!({
            "updated_at": "2026-12-21T10:55:19Z",
            "count": 3,
            "data": [
                {"model": "alpha", "input_per_mtok": 0.5, "output_per_mtok": 2.0},
                {"model": "beta", "input_per_mtok": 0.25, "output_per_mtok": 1.0},
                {"model": "", "input_per_mtok": 1.0, "output_per_mtok": 1.0},
                {"model": "zero", "input_per_mtok": 0.0, "output_per_mtok": 0.0},
                {"model": "missing_output", "input_per_mtok": 0.3}
            ]
        })
    }

    fn tier(input: f64, output: f64, upstream_in: Option<f64>, upstream_out: Option<f64>) -> PriceTier {
        PriceTier {
            label: None,
            min_context: 0,
            max_context: None,
            input,
            output,
            cached_read: Some(input * 0.1),
            cached_write: None,
            upstream_input: upstream_in,
            upstream_output: upstream_out,
        }
    }

    fn model(id: &str, tiers: Vec<PriceTier>) -> Model {
        let mut m = mycoder_catalog::models()[0].clone();
        m.id = id.into();
        m.tiers = tiers;
        m
    }

    fn catalog_with(ids: &[&str]) -> Catalog {
        Catalog {
            generated_at: "test".into(),
            models: ids.iter().map(|id| model(id, vec![tier(1.0, 1.0, None, None)])).collect(),
        }
    }

    #[test]
    fn feed_parses_known_models_and_skips_junk() {
        let rates = parse_changes(&feed());
        assert_eq!(rates.len(), 2);
        assert_eq!(rates["alpha"], UpstreamRate { input: 0.5, output: 2.0 });
        assert_eq!(rates["beta"], UpstreamRate { input: 0.25, output: 1.0 });
        assert!(parse_changes(&json!({"data": "no"})).is_empty());
    }

    #[test]
    fn fresh_rate_rescales_every_bracket_and_keeps_the_markup() {
        let mut long = tier(2.0, 8.0, Some(1.0), Some(4.0));
        long.min_context = 300_000;
        let m = model("alpha", vec![tier(1.0, 4.0, Some(1.0), Some(4.0)), long]);
        let tiers = fresh_tiers(&m, UpstreamRate { input: 2.0, output: 8.0 }, 12.0);
        // upstream doubled: every bracket doubles, brackets are kept
        assert_eq!(tiers.len(), 2);
        assert_eq!(tiers[0].input, 2.0);
        assert_eq!(tiers[0].output, 8.0);
        assert_eq!(tiers[0].cached_read, Some(0.2));
        assert_eq!(tiers[1].input, 4.0);
        assert_eq!(tiers[1].min_context, 300_000);
    }

    #[test]
    fn a_catalog_without_upstream_fields_falls_back_to_the_feed_price() {
        let m = model("alpha", vec![tier(1.0, 4.0, None, None)]);
        let tiers = fresh_tiers(&m, UpstreamRate { input: 0.5, output: 2.0 }, 12.0);
        assert_eq!(tiers.len(), 1);
        assert_eq!(tiers[0].input, 0.56);
        assert_eq!(tiers[0].output, 2.24);
        assert_eq!(tiers[0].cached_read, Some(0.056));
    }

    #[test]
    fn markup_grows_with_the_popularity_rank() {
        let ids: Vec<String> = (0..151).map(|i| format!("m{i}")).collect();
        let refs: Vec<&str> = ids.iter().map(String::as_str).collect();
        let catalog = catalog_with(&refs);
        assert_eq!(markup_for(&catalog, "m0"), 8.0);
        assert_eq!(markup_for(&catalog, "m40"), 12.0);
        assert_eq!(markup_for(&catalog, "m150"), 16.0);
        assert_eq!(markup_for(&catalog, "unknown"), 16.0);
    }

    /// One-shot HTTP feed for the TTL test, counting how often it is hit.
    async fn mock_feed(hits: std::sync::Arc<std::sync::atomic::AtomicUsize>) -> String {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            use tokio::io::{AsyncReadExt, AsyncWriteExt};
            loop {
                let Ok((mut socket, _)) = listener.accept().await else { break };
                hits.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                let mut buf = [0u8; 8192];
                let _ = socket.read(&mut buf).await;
                let body = r#"{"data":[{"model":"alpha","input_per_mtok":0.5,"output_per_mtok":2.0}]}"#;
                let response = format!(
                    "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{}",
                    body.len(), body
                );
                let _ = socket.write_all(response.as_bytes()).await;
            }
        });
        format!("http://{addr}/v1/pricing/changes")
    }

    #[tokio::test]
    async fn the_feed_is_fetched_once_per_ttl() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        use std::sync::Arc;
        let hits = Arc::new(AtomicUsize::new(0));
        let url = mock_feed(hits.clone()).await;
        let guard = FreshPrices::new(url, Duration::from_millis(80));
        let catalog = catalog_with(&["alpha"]);
        let m = model("alpha", vec![tier(1.0, 4.0, Some(1.0), Some(4.0))]);
        let first = guard.tiers_for(&catalog, &m).await.unwrap();
        let second = guard.tiers_for(&catalog, &m).await.unwrap();
        assert_eq!(first[0].input, second[0].input);
        assert_eq!(hits.load(Ordering::SeqCst), 1);
        tokio::time::sleep(Duration::from_millis(100)).await;
        let _ = guard.tiers_for(&catalog, &m).await;
        assert_eq!(hits.load(Ordering::SeqCst), 2);
    }

    #[tokio::test]
    async fn a_disabled_guard_keeps_the_catalog_price() {
        let guard = FreshPrices::new(String::new(), Duration::ZERO);
        let catalog = catalog_with(&["alpha"]);
        let m = model("alpha", vec![tier(1.0, 4.0, None, None)]);
        assert!(guard.tiers_for(&catalog, &m).await.is_none());
    }

    #[tokio::test]
    async fn an_unreachable_feed_keeps_the_catalog_price() {
        let guard = FreshPrices::new("http://127.0.0.1:9/v1/pricing/changes", Duration::from_secs(60));
        let catalog = catalog_with(&["alpha"]);
        let m = model("alpha", vec![tier(1.0, 4.0, None, None)]);
        assert!(guard.tiers_for(&catalog, &m).await.is_none());
    }
}
