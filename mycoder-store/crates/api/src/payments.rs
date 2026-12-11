//! Payment adapters: Stripe Checkout and Airwallex payment links, plus
//! signed webhook verification and idempotent balance crediting.

use serde_json::{json, Value};

use crate::config::Config;
use crate::error::ApiError;
use crate::store::Store;
use crate::util::{constant_time_eq, hmac_sha256, now_ms, now_secs, random_hex};

const STRIPE_SESSIONS: &str = "https://api.stripe.com/v1/checkout/sessions";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Provider {
    Stripe,
    Airwallex,
}

impl Provider {
    pub fn parse(value: &str) -> Option<Provider> {
        match value {
            "stripe" => Some(Provider::Stripe),
            "airwallex" => Some(Provider::Airwallex),
            _ => None,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Provider::Stripe => "stripe",
            Provider::Airwallex => "airwallex",
        }
    }
}

#[derive(Clone)]
pub struct Payments {
    client: reqwest::Client,
    stripe_secret: Option<String>,
    stripe_webhook_secret: Option<String>,
    airwallex_api_key: Option<String>,
    airwallex_client_id: Option<String>,
    airwallex_webhook_secret: Option<String>,
    airwallex_api_base: String,
}

fn percent_encode(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    for byte in value.bytes() {
        match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(byte as char)
            }
            b' ' => out.push('+'),
            _ => out.push_str(&format!("%{byte:02X}")),
        }
    }
    out
}

/// `application/x-www-form-urlencoded` body for Stripe's REST API.
pub fn form_encode(pairs: &[(&str, String)]) -> String {
    pairs
        .iter()
        .map(|(key, value)| format!("{}={}", percent_encode(key), percent_encode(value)))
        .collect::<Vec<_>>()
        .join("&")
}

fn parse_signature_parts(header: &str) -> (Option<String>, Vec<String>) {
    let mut timestamp = None;
    let mut signatures = Vec::new();
    for part in header.split(',') {
        let Some((key, value)) = part.trim().split_once('=') else {
            continue;
        };
        match key {
            "t" => timestamp = Some(value.to_string()),
            "v1" => signatures.push(value.to_string()),
            _ => {}
        }
    }
    (timestamp, signatures)
}

impl Payments {
    pub fn from_config(config: &Config) -> Self {
        let client = reqwest::Client::builder()
            .timeout(std::time::Duration::from_secs(60))
            .build()
            .expect("build reqwest client");
        Payments {
            client,
            stripe_secret: config.stripe_secret.clone(),
            stripe_webhook_secret: config.stripe_webhook_secret.clone(),
            airwallex_api_key: config.airwallex_api_key.clone(),
            airwallex_client_id: config.airwallex_client_id.clone(),
            airwallex_webhook_secret: config.airwallex_webhook_secret.clone(),
            airwallex_api_base: config.airwallex_api_base.clone(),
        }
    }

    pub fn available(&self, provider: Provider) -> bool {
        match provider {
            Provider::Stripe => self.stripe_secret.is_some(),
            Provider::Airwallex => {
                self.airwallex_api_key.is_some() && self.airwallex_client_id.is_some()
            }
        }
    }

    /// Creates a hosted checkout and returns its URL.
    pub async fn create_checkout(
        &self,
        provider: Provider,
        amount_usd: u64,
        key_id: &str,
        success_url: &str,
        cancel_url: &str,
    ) -> Result<String, ApiError> {
        match provider {
            Provider::Stripe => {
                self.stripe_checkout(amount_usd, key_id, success_url, cancel_url)
                    .await
            }
            Provider::Airwallex => {
                self.airwallex_checkout(amount_usd, key_id, success_url, cancel_url)
                    .await
            }
        }
    }

    async fn stripe_checkout(
        &self,
        amount_usd: u64,
        key_id: &str,
        success_url: &str,
        cancel_url: &str,
    ) -> Result<String, ApiError> {
        let secret = self
            .stripe_secret
            .as_deref()
            .ok_or(ApiError::PaymentNotConfigured)?;

        let body = form_encode(&[
            ("mode", "payment".to_string()),
            ("success_url", success_url.to_string()),
            ("cancel_url", cancel_url.to_string()),
            ("line_items[0][quantity]", "1".to_string()),
            ("line_items[0][price_data][currency]", "usd".to_string()),
            (
                "line_items[0][price_data][unit_amount]",
                (amount_usd * 100).to_string(),
            ),
            (
                "line_items[0][price_data][product_data][name]",
                "myCoder token balance".to_string(),
            ),
            ("metadata[key_id]", key_id.to_string()),
            ("metadata[amount_usd]", amount_usd.to_string()),
        ]);

        let response = self
            .client
            .post(STRIPE_SESSIONS)
            .bearer_auth(secret)
            .header("Content-Type", "application/x-www-form-urlencoded")
            .body(body)
            .send()
            .await
            .map_err(|err| ApiError::Upstream(format!("Stripe could not be reached: {err}")))?;

        let status = response.status();
        let payload: Value = response.json().await.unwrap_or(Value::Null);
        if !status.is_success() {
            eprintln!("stripe checkout {status}: {payload}");
            return Err(ApiError::Upstream(
                "Could not start the payment session.".to_string(),
            ));
        }
        payload
            .get("url")
            .and_then(Value::as_str)
            .map(str::to_string)
            .ok_or_else(|| ApiError::Upstream("Stripe returned no checkout URL.".to_string()))
    }

    async fn airwallex_token(&self) -> Result<String, ApiError> {
        let api_key = self
            .airwallex_api_key
            .as_deref()
            .ok_or(ApiError::PaymentNotConfigured)?;
        let client_id = self
            .airwallex_client_id
            .as_deref()
            .ok_or(ApiError::PaymentNotConfigured)?;

        let response = self
            .client
            .post(format!(
                "{}/api/v1/authentication/login",
                self.airwallex_api_base.trim_end_matches('/')
            ))
            .header("x-api-key", api_key)
            .header("x-client-id", client_id)
            .header("Content-Type", "application/json")
            .body("{}")
            .send()
            .await
            .map_err(|err| ApiError::Upstream(format!("Airwallex could not be reached: {err}")))?;

        let status = response.status();
        let payload: Value = response.json().await.unwrap_or(Value::Null);
        if !status.is_success() {
            eprintln!("airwallex login {status}: {payload}");
            return Err(ApiError::Upstream(
                "Could not authenticate with the payment provider.".to_string(),
            ));
        }
        payload
            .get("token")
            .and_then(Value::as_str)
            .map(str::to_string)
            .ok_or_else(|| ApiError::Upstream("Airwallex returned no token.".to_string()))
    }

    async fn airwallex_checkout(
        &self,
        amount_usd: u64,
        key_id: &str,
        _success_url: &str,
        _cancel_url: &str,
    ) -> Result<String, ApiError> {
        let token = self.airwallex_token().await?;
        let body = json!({
            "reusable": false,
            "title": "myCoder token balance",
            "description": "One-time balance top-up. No subscription.",
            "amount": amount_usd as f64,
            "currency": "USD",
            "reference": format!("mycoder:{key_id}:{}", now_secs()),
            "metadata": {
                "key_id": key_id,
                "amount_usd": amount_usd.to_string(),
                /* One id per checkout: every event about this payment
                 * carries it, so the credit happens once (F15). */
                "checkout_id": random_hex::<16>(),
            },
        });

        let response = self
            .client
            .post(format!(
                "{}/api/v1/pa/payment_links/create",
                self.airwallex_api_base.trim_end_matches('/')
            ))
            .bearer_auth(token)
            .json(&body)
            .send()
            .await
            .map_err(|err| ApiError::Upstream(format!("Airwallex could not be reached: {err}")))?;

        let status = response.status();
        let payload: Value = response.json().await.unwrap_or(Value::Null);
        if !status.is_success() {
            eprintln!("airwallex payment link {status}: {payload}");
            return Err(ApiError::Upstream(
                "Could not start the payment session.".to_string(),
            ));
        }
        payload
            .get("url")
            .or_else(|| payload.get("short_url"))
            .or_else(|| payload.get("checkout_url"))
            .and_then(Value::as_str)
            .map(str::to_string)
            .ok_or_else(|| ApiError::Upstream("Airwallex returned no checkout URL.".to_string()))
    }

    pub fn verify_stripe(&self, payload: &[u8], header: &str) -> Result<(), ApiError> {
        let secret = self
            .stripe_webhook_secret
            .as_deref()
            .ok_or(ApiError::PaymentNotConfigured)?;
        let (timestamp, signatures) = parse_signature_parts(header);
        let timestamp = timestamp
            .ok_or_else(|| ApiError::Unauthorized("Missing Stripe timestamp.".to_string()))?;
        let ts: u64 = timestamp
            .parse()
            .map_err(|_| ApiError::Unauthorized("Bad Stripe timestamp.".to_string()))?;
        if now_secs().abs_diff(ts) > 300 {
            return Err(ApiError::Unauthorized("Stale Stripe webhook.".to_string()));
        }
        let signed = [timestamp.as_bytes(), b".", payload].concat();
        let expected = hex::encode(hmac_sha256(secret.as_bytes(), &signed));
        if signatures
            .iter()
            .any(|sig| constant_time_eq(sig.as_bytes(), expected.as_bytes()))
        {
            Ok(())
        } else {
            Err(ApiError::Unauthorized("Invalid Stripe signature.".to_string()))
        }
    }

    pub fn verify_airwallex(
        &self,
        payload: &[u8],
        timestamp: &str,
        signature: &str,
    ) -> Result<(), ApiError> {
        let secret = self
            .airwallex_webhook_secret
            .as_deref()
            .ok_or(ApiError::PaymentNotConfigured)?;
        let ts: u64 = timestamp
            .parse()
            .map_err(|_| ApiError::Unauthorized("Bad Airwallex timestamp.".to_string()))?;
        if now_ms().abs_diff(ts) > 5 * 60 * 1000 {
            return Err(ApiError::Unauthorized("Stale Airwallex webhook.".to_string()));
        }
        let signed = [timestamp.as_bytes(), payload].concat();
        let expected = hex::encode(hmac_sha256(secret.as_bytes(), &signed));
        if constant_time_eq(signature.as_bytes(), expected.as_bytes()) {
            Ok(())
        } else {
            Err(ApiError::Unauthorized("Invalid Airwallex signature.".to_string()))
        }
    }
}

/// Credits a paid Stripe Checkout session once.
pub fn credit_from_stripe(store: &Store, event: &Value) -> Result<bool, ApiError> {
    /* A delayed method (bank debit and the like) completes the session as
     * "unpaid" and reports the money later in a separate event (F42). */
    let kind = event.get("type").and_then(Value::as_str).unwrap_or("");
    if !matches!(
        kind,
        "checkout.session.completed" | "checkout.session.async_payment_succeeded"
    ) {
        return Ok(false);
    }
    let session = &event["data"]["object"];
    if session.get("payment_status").and_then(Value::as_str) != Some("paid") {
        return Ok(false);
    }
    let key_id = session
        .pointer("/metadata/key_id")
        .and_then(Value::as_str)
        .ok_or_else(|| ApiError::BadRequest("Missing key_id metadata.".to_string()))?;
    let amount_micro = session
        .pointer("/metadata/amount_usd")
        .and_then(Value::as_str)
        .and_then(|value| value.parse::<i64>().ok())
        .map(|usd| usd * 1_000_000)
        .or_else(|| session.get("amount_total").and_then(Value::as_i64).map(|cents| cents * 10_000))
        .ok_or_else(|| ApiError::BadRequest("Missing payment amount.".to_string()))?;

    let event_id = event.get("id").and_then(Value::as_str).unwrap_or("unknown");
    let session_id = session.get("id").and_then(Value::as_str).unwrap_or(event_id);
    let idem = format!("stripe:{session_id}");
    store
        .credit_once(
            key_id,
            amount_micro,
            idem,
            json!({ "provider": "stripe", "event": event_id, "session": session_id }),
        )
        .map(|entry| entry.is_some())
        .map_err(|err| ApiError::Internal(err.to_string()))
}

/// Credits a successful Airwallex payment once, when the payment carries our
/// `key_id` metadata.
pub fn credit_from_airwallex(store: &Store, event: &Value) -> Result<bool, ApiError> {
    let name = event.get("name").and_then(Value::as_str).unwrap_or("");
    /* Only events that mean "money received". `payment_link.created` and
     * the like must never credit (audit 2026-12-11, F15). */
    if !matches!(name, "payment_intent.succeeded" | "payment_link.paid") {
        return Ok(false);
    }
    let object = &event["data"]["object"];
    let Some(key_id) = object
        .pointer("/metadata/key_id")
        .and_then(Value::as_str)
        .or_else(|| object.pointer("/payment_link/metadata/key_id").and_then(Value::as_str))
    else {
        eprintln!("airwallex {name} without key_id metadata; not credited");
        return Ok(false);
    };
    let amount_micro = object
        .pointer("/metadata/amount_usd")
        .and_then(Value::as_str)
        .and_then(|value| value.parse::<i64>().ok())
        .map(|usd| usd * 1_000_000)
        .or_else(|| {
            object
                .get("amount")
                .and_then(Value::as_f64)
                .map(|usd| (usd * 1_000_000.0).round() as i64)
        })
        .ok_or_else(|| ApiError::BadRequest("Missing payment amount.".to_string()))?;

    let event_id = event.get("id").and_then(Value::as_str).unwrap_or("unknown");
    /* One payment raises several events (link paid, intent succeeded, and
     * retries), each with its own event id. Credit by the payment itself:
     * our checkout id, else the link, else the object (F15). */
    let payment = object
        .pointer("/metadata/checkout_id")
        .or_else(|| object.pointer("/payment_link/metadata/checkout_id"))
        .map(|id| format!("checkout:{}", id.as_str().unwrap_or_default()))
        .or_else(|| {
            object
                .pointer("/payment_link/id")
                .or_else(|| object.get("payment_link_id"))
                .and_then(Value::as_str)
                .map(|id| format!("link:{id}"))
        })
        .or_else(|| {
            let id = object.get("id").and_then(Value::as_str)?;
            Some(if name == "payment_link.paid" { format!("link:{id}") } else { format!("object:{id}") })
        })
        .unwrap_or_else(|| format!("event:{event_id}"));
    store
        .credit_once(
            key_id,
            amount_micro,
            format!("airwallex:{payment}"),
            json!({ "provider": "airwallex", "event": event_id, "payment": payment }),
        )
        .map(|entry| entry.is_some())
        .map_err(|err| ApiError::Internal(err.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn forms_are_encoded_for_stripe() {
        assert_eq!(
            form_encode(&[("metadata[name]", "my coder&co".into())]),
            "metadata%5Bname%5D=my+coder%26co"
        );
    }

    fn payments() -> Payments {
        Payments {
            client: reqwest::Client::new(),
            stripe_secret: None,
            stripe_webhook_secret: Some("whsec_test".into()),
            airwallex_api_key: None,
            airwallex_client_id: None,
            airwallex_webhook_secret: Some("air_secret".into()),
            airwallex_api_base: "https://api.airwallex.com".into(),
        }
    }

    #[test]
    fn stripe_signature_round_trips_and_rejects_tampering() {
        let payments = payments();
        let payload = br#"{"id":"evt_1"}"#;
        let timestamp = now_secs().to_string();
        let signed = [timestamp.as_bytes(), b".", payload].concat();
        let signature = hex::encode(hmac_sha256(b"whsec_test", &signed));
        let header = format!("t={timestamp},v1={signature}");
        assert!(payments.verify_stripe(payload, &header).is_ok());
        assert!(payments.verify_stripe(br#"{"id":"evt_2"}"#, &header).is_err());
        let stale = format!("t={},v1={signature}", now_secs() - 1000);
        assert!(payments.verify_stripe(payload, &stale).is_err());
    }

    #[test]
    fn airwallex_signature_round_trips_and_rejects_tampering() {
        let payments = payments();
        let payload = br#"{"id":"evt_1"}"#;
        let timestamp = now_ms().to_string();
        let signed = [timestamp.as_bytes(), payload].concat();
        let signature = hex::encode(hmac_sha256(b"air_secret", &signed));
        assert!(payments.verify_airwallex(payload, &timestamp, &signature).is_ok());
        assert!(payments.verify_airwallex(br#"{"id":"evt_2"}"#, &timestamp, &signature).is_err());
    }

    #[test]
    fn stripe_session_credits_the_balance_once() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let (_, key) = store.create_key("test").unwrap();
        let event = json!({
            "id": "evt_1",
            "type": "checkout.session.completed",
            "data": { "object": {
                "id": "cs_test_1",
                "payment_status": "paid",
                "amount_total": 1000,
                "metadata": { "key_id": key.id, "amount_usd": "10" }
            }}
        });
        assert!(credit_from_stripe(&store, &event).unwrap());
        assert!(!credit_from_stripe(&store, &event).unwrap());
        assert_eq!(store.balance(&key.id), 10_000_000);
    }

    #[test]
    fn unpaid_stripe_sessions_are_ignored() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let (_, key) = store.create_key("test").unwrap();
        let event = json!({
            "id": "evt_1",
            "type": "checkout.session.completed",
            "data": { "object": {
                "id": "cs_test_1",
                "payment_status": "unpaid",
                "metadata": { "key_id": key.id, "amount_usd": "10" }
            }}
        });
        assert!(!credit_from_stripe(&store, &event).unwrap());
        assert_eq!(store.balance(&key.id), 0);
    }

    #[test]
    fn airwallex_payment_credits_the_balance_once() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let (_, key) = store.create_key("test").unwrap();
        let event = json!({
            "id": "evt_air_1",
            "name": "payment_intent.succeeded",
            "data": { "object": {
                "id": "int_1",
                "amount": 25.0,
                "metadata": { "key_id": key.id, "amount_usd": "25" }
            }}
        });
        assert!(credit_from_airwallex(&store, &event).unwrap());
        assert!(!credit_from_airwallex(&store, &event).unwrap());
        assert_eq!(store.balance(&key.id), 25_000_000);
    }

    #[test]
    fn airwallex_link_and_intent_events_for_one_payment_credit_once() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let (_, key) = store.create_key("test").unwrap();
        let metadata = json!({ "key_id": key.id, "amount_usd": "25", "checkout_id": "c1" });
        let created = json!({ "id": "evt_0", "name": "payment_link.created",
            "data": { "object": { "id": "pl_1", "metadata": metadata } } });
        let paid = json!({ "id": "evt_1", "name": "payment_link.paid",
            "data": { "object": { "id": "pl_1", "metadata": metadata } } });
        let intent = json!({ "id": "evt_2", "name": "payment_intent.succeeded",
            "data": { "object": { "id": "int_1", "metadata": metadata } } });
        assert!(!credit_from_airwallex(&store, &created).unwrap());
        assert_eq!(store.balance(&key.id), 0);
        assert!(credit_from_airwallex(&store, &paid).unwrap());
        assert!(!credit_from_airwallex(&store, &intent).unwrap());
        assert_eq!(store.balance(&key.id), 25_000_000);
    }

    #[test]
    fn stripe_async_payment_success_credits() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let (_, key) = store.create_key("test").unwrap();
        let session = json!({ "id": "cs_2", "payment_status": "paid",
            "metadata": { "key_id": key.id, "amount_usd": "10" } });
        let event = json!({ "id": "evt_9", "type": "checkout.session.async_payment_succeeded",
            "data": { "object": session } });
        assert!(credit_from_stripe(&store, &event).unwrap());
        assert_eq!(store.balance(&key.id), 10_000_000);
    }

    #[test]
    fn provider_names_parse() {
        assert_eq!(Provider::parse("stripe"), Some(Provider::Stripe));
        assert_eq!(Provider::parse("airwallex"), Some(Provider::Airwallex));
        assert_eq!(Provider::parse("paypal"), None);
    }
}
