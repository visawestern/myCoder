//! Thin client for the myCoder public API.
//!
//! The API lives behind `https://api.mycoder.store/v1`; the site never
//! talks to a model provider directly. Every call is real: when the API is
//! unreachable the page shows the failure instead of a simulated success.

use std::time::Duration;

use serde_json::Value;

#[derive(Clone)]
pub struct ApiClient {
    pub base: String,
}

#[derive(Debug)]
pub struct KeyCheck {
    pub model_count: Option<usize>,
}

fn agent() -> ureq::Agent {
    ureq::Agent::config_builder()
        .http_status_as_error(false)
        .timeout_global(Some(Duration::from_secs(20)))
        .build()
        .into()
}

fn endpoint(base: &str, path: &str) -> String {
    format!("{}/{}", base.trim_end_matches('/'), path.trim_start_matches('/'))
}

fn error_message(status: u16, body: &str) -> String {
    let parsed = serde_json::from_str::<Value>(body).ok();
    let detail = parsed
        .as_ref()
        .and_then(|v| v.pointer("/error/message").and_then(Value::as_str))
        .map(str::to_string)
        .or_else(|| {
            let text = body.trim();
            (!text.is_empty()).then(|| text.chars().take(200).collect())
        });
    match detail {
        Some(detail) => format!("HTTP {status}: {detail}"),
        None => format!("HTTP {status}"),
    }
}

fn model_count(body: &str) -> Option<usize> {
    let value = serde_json::from_str::<Value>(body).ok()?;
    value.get("data")?.as_array().map(Vec::len)
}

impl ApiClient {
    pub fn new(base: impl Into<String>) -> Self {
        Self { base: base.into() }
    }

    /// `GET /models` is the free endpoint: it validates the key and
    /// consumes no balance.
    pub async fn check_key(&self, key: String) -> Result<KeyCheck, String> {
        let url = endpoint(&self.base, "models");
        tokio::task::spawn_blocking(move || {
            let mut response = agent()
                .get(&url)
                .header("Authorization", format!("Bearer {key}"))
                .header("Accept", "application/json")
                .call()
                .map_err(|err| format!("Could not reach the API: {err}"))?;
            let status = response.status().as_u16();
            let body = response.body_mut().read_to_string().unwrap_or_default();
            if (200..300).contains(&status) {
                Ok(KeyCheck {
                    model_count: model_count(&body),
                })
            } else {
                Err(error_message(status, &body))
            }
        })
        .await
        .map_err(|err| format!("Request task failed: {err}"))?
    }

    /// Creates a hosted checkout session and returns its URL.
    pub async fn create_checkout(
        &self,
        api_key: String,
        amount_usd: u64,
        provider: String,
        success_url: String,
        cancel_url: String,
    ) -> Result<String, String> {
        let url = endpoint(&self.base, "checkout");
        tokio::task::spawn_blocking(move || {
            let payload = serde_json::json!({
                "amount_usd": amount_usd,
                "provider": provider,
                "success_url": success_url,
                "cancel_url": cancel_url,
            });
            let mut response = agent()
                .post(&url)
                .header("Authorization", format!("Bearer {api_key}"))
                .header("Content-Type", "application/json")
                .header("Accept", "application/json")
                .send(payload.to_string())
                .map_err(|err| format!("Could not reach the API: {err}"))?;
            let status = response.status().as_u16();
            let body = response.body_mut().read_to_string().unwrap_or_default();
            if !(200..300).contains(&status) {
                return Err(error_message(status, &body));
            }
            serde_json::from_str::<Value>(&body)
                .ok()
                .and_then(|v| v.get("url").and_then(Value::as_str).map(str::to_string))
                .ok_or_else(|| "Checkout response did not contain a URL".to_string())
        })
        .await
        .map_err(|err| format!("Request task failed: {err}"))?
    }

    /// Issues a zero-balance API key. The key is shown once.
    pub async fn create_key(&self) -> Result<String, String> {
        let url = endpoint(&self.base, "keys");
        tokio::task::spawn_blocking(move || {
            let mut response = agent()
                .post(&url)
                .header("Content-Type", "application/json")
                .header("Accept", "application/json")
                .send("{}".to_string())
                .map_err(|err| format!("Could not reach the API: {err}"))?;
            let status = response.status().as_u16();
            let body = response.body_mut().read_to_string().unwrap_or_default();
            if !(200..300).contains(&status) {
                return Err(error_message(status, &body));
            }
            serde_json::from_str::<Value>(&body)
                .ok()
                .and_then(|v| v.get("key").and_then(Value::as_str).map(str::to_string))
                .ok_or_else(|| "Key response did not contain a key".to_string())
        })
        .await
        .map_err(|err| format!("Request task failed: {err}"))?
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn endpoint_joins_without_double_slashes() {
        assert_eq!(endpoint("https://api.mycoder.store/v1/", "/models"), "https://api.mycoder.store/v1/models");
        assert_eq!(endpoint("http://localhost:9000/v1", "checkout"), "http://localhost:9000/v1/checkout");
    }

    #[test]
    fn model_count_reads_the_data_array() {
        assert_eq!(model_count(r#"{"data":[{"id":"a"},{"id":"b"}]}"#), Some(2));
        assert_eq!(model_count("not json"), None);
    }

    #[test]
    fn error_message_prefers_the_api_error_field() {
        let msg = error_message(401, r#"{"error":{"message":"invalid api key"}}"#);
        assert_eq!(msg, "HTTP 401: invalid api key");
        assert_eq!(error_message(500, "boom"), "HTTP 500: boom");
        assert_eq!(error_message(503, ""), "HTTP 503");
    }

    /// Minimal one-shot HTTP server so the client is tested against a live socket.
    fn mock_server(status: u16, body: &'static str) -> String {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        std::thread::spawn(move || {
            use std::io::{Read, Write};
            if let Ok((mut stream, _)) = listener.accept() {
                let mut buf = [0u8; 4096];
                let _ = stream.read(&mut buf);
                let response = format!(
                    "HTTP/1.1 {status} Status\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = stream.write_all(response.as_bytes());
            }
        });
        format!("http://{addr}/v1")
    }

    #[tokio::test]
    async fn check_key_succeeds_against_a_models_endpoint() {
        let base = mock_server(200, r#"{"data":[{"id":"a"},{"id":"b"}]}"#);
        let check = ApiClient::new(base).check_key("mc_live_test".into()).await.unwrap();
        assert_eq!(check.model_count, Some(2));
    }

    #[tokio::test]
    async fn check_key_reports_http_errors() {
        let base = mock_server(401, r#"{"error":{"message":"invalid api key"}}"#);
        let error = ApiClient::new(base).check_key("bad".into()).await.unwrap_err();
        assert!(error.contains("401"), "{error}");
        assert!(error.contains("invalid api key"), "{error}");
    }

    #[tokio::test]
    async fn checkout_returns_the_hosted_url() {
        let base = mock_server(200, r#"{"url":"https://pay.example/session"}"#);
        let url = ApiClient::new(base)
            .create_checkout(
                "mc_live_test".into(),
                10,
                "stripe".into(),
                "https://mycoder.store/buy/success".into(),
                "https://mycoder.store/buy/cancel".into(),
            )
            .await
            .unwrap();
        assert_eq!(url, "https://pay.example/session");
    }

    #[tokio::test]
    async fn key_creation_returns_the_secret_once() {
        let base = mock_server(201, r#"{"key":"mc_live_abc","id":"key_1"}"#);
        let key = ApiClient::new(base).create_key().await.unwrap();
        assert_eq!(key, "mc_live_abc");
    }
}
