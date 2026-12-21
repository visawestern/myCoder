//! HTTP routes: account endpoints, the model proxy, and payment webhooks.

use axum::body::Bytes;
use axum::extract::State;
use axum::http::{header, HeaderMap, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Json, Response};
use futures_util::StreamExt;
use serde::Deserialize;
use serde_json::{json, Value};
use tokio_stream::wrappers::ReceiverStream;

use mycoder_catalog::PriceTier;

use crate::error::ApiError;
use crate::payments::{credit_from_airwallex, credit_from_stripe, Provider};
use crate::state::SharedState;
use crate::store::{KeyRecord, Store, EMBEDDED_CHECK_KEY_ID};
use crate::steering::Decision;
use crate::upstream::{rewrite_model, sse_payload, UpstreamKind};
use crate::usage::{Usage, UsageBuilder};
use crate::util::random_hex;

const MAX_TOPUP_USD: u64 = 10_000;

fn bearer(headers: &HeaderMap) -> Option<&str> {
    headers
        .get(header::AUTHORIZATION)?
        .to_str()
        .ok()?
        .strip_prefix("Bearer ")
        .map(str::trim)
        .filter(|token| !token.is_empty())
}

fn require_key(state: &crate::state::AppState, headers: &HeaderMap) -> Result<KeyRecord, ApiError> {
    let token =
        bearer(headers).ok_or_else(|| ApiError::Unauthorized("Missing bearer API key.".into()))?;
    state
        .store
        .authenticate(token)
        .ok_or_else(|| ApiError::Unauthorized("Invalid API key.".into()))
}

/// `GET /v1/models` - free, validates the key, lists public models with rates.
pub async fn models(
    State(state): State<SharedState>,
    headers: HeaderMap,
) -> Result<Json<Value>, ApiError> {
    require_key(&state, &headers)?;
    let catalog = state.catalog.snapshot();
    let data: Vec<Value> = catalog
        .models
        .iter()
        .map(|model| {
            json!({
                "id": model.id,
                "object": "model",
                "owned_by": "mycoder",
                "context_window": model.context,
                "max_output_tokens": model.output,
                "modalities": model.modalities,
                "pricing": {
                    "unit": "per_1m_tokens",
                    "currency": "usd",
                    "tiers": model.tiers,
                }
            })
        })
        .collect();
    Ok(Json(json!({ "object": "list", "data": data })))
}

/// `GET /v1/usage` - balance and recent ledger entries for the key.
pub async fn usage(
    State(state): State<SharedState>,
    headers: HeaderMap,
) -> Result<Json<Value>, ApiError> {
    let key = require_key(&state, &headers)?;
    let balance = state.store.balance(&key.id);
    Ok(Json(json!({
        "object": "usage",
        "currency": "usd",
        "balance_micro_usd": balance,
        "balance_usd": balance as f64 / 1_000_000.0,
        "entries": state.store.recent(&key.id, 50),
    })))
}

/// `POST /v1/keys` - issues a zero-balance key, shown exactly once.
pub async fn create_key(
    State(state): State<SharedState>,
) -> Result<(StatusCode, Json<Value>), ApiError> {
    if !state.key_issuance.try_acquire() {
        return Err(ApiError::RateLimited(
            "Too many new keys right now. Retry in a minute.".into(),
        ));
    }
    let (plaintext, record) = state
        .store
        .create_key("api")
        .map_err(|err| ApiError::Internal(err.to_string()))?;
    Ok((
        StatusCode::CREATED,
        Json(json!({
            "id": record.id,
            "key": plaintext,
            "prefix": record.prefix,
            "balance_micro_usd": 0,
            "warning": "Store this key now. It is shown only once."
        })),
    ))
}

#[derive(Deserialize)]
pub struct CheckoutRequest {
    amount_usd: Option<u64>,
    provider: Option<String>,
    success_url: Option<String>,
    cancel_url: Option<String>,
}

/// `POST /v1/checkout` - hosted payment session for a balance top-up.
pub async fn checkout(
    State(state): State<SharedState>,
    headers: HeaderMap,
    Json(request): Json<CheckoutRequest>,
) -> Result<Json<Value>, ApiError> {
    let key = require_key(&state, &headers)?;
    // The embedded check key stays at $0 forever; never sell it a top-up
    // (the store would reject the credit and the payment would be lost).
    if key.id == EMBEDDED_CHECK_KEY_ID {
        return Err(ApiError::BadRequest(
            "The embedded check key cannot be topped up; it always stays at $0.".into(),
        ));
    }
    let amount = request.amount_usd.unwrap_or(10);
    if !(10..=MAX_TOPUP_USD).contains(&amount) {
        return Err(ApiError::BadRequest(format!(
            "Top-up must be between $10 and ${MAX_TOPUP_USD}."
        )));
    }
    let provider = Provider::parse(request.provider.as_deref().unwrap_or("stripe"))
        .ok_or_else(|| ApiError::BadRequest("Unknown payment provider.".into()))?;
    if !state.payments.available(provider) {
        return Err(ApiError::PaymentNotConfigured);
    }

    let success = request
        .success_url
        .unwrap_or_else(|| format!("{}/buy/success", state.public_base));
    let cancel = request
        .cancel_url
        .unwrap_or_else(|| format!("{}/buy/cancel", state.public_base));
    /* After paying, the buyer lands on these pages: only our own site, or the
     * checkout becomes an open redirect (audit 2026-12-11, F61). */
    if !same_origin(&success, &state.public_base) || !same_origin(&cancel, &state.public_base) {
        return Err(ApiError::BadRequest(
            "success_url and cancel_url must be on this site.".into(),
        ));
    }

    let url = state
        .payments
        .create_checkout(provider, amount, &key.id, &success, &cancel)
        .await?;
    Ok(Json(json!({
        "url": url,
        "provider": provider.as_str(),
        "amount_usd": amount,
    })))
}

/// `POST /v1/payments/stripe/webhook`
pub async fn stripe_webhook(
    State(state): State<SharedState>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<Json<Value>, ApiError> {
    let signature = headers
        .get("stripe-signature")
        .and_then(|value| value.to_str().ok())
        .ok_or_else(|| ApiError::Unauthorized("Missing Stripe-Signature header.".into()))?;
    state.payments.verify_stripe(&body, signature)?;
    let event: Value = serde_json::from_slice(&body)
        .map_err(|_| ApiError::BadRequest("Invalid webhook JSON.".into()))?;
    let credited = credit_from_stripe(&state.store, &event)?;
    Ok(Json(json!({ "received": true, "credited": credited })))
}

/// `POST /v1/payments/airwallex/webhook`
pub async fn airwallex_webhook(
    State(state): State<SharedState>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<Json<Value>, ApiError> {
    let timestamp = headers
        .get("x-timestamp")
        .and_then(|value| value.to_str().ok())
        .ok_or_else(|| ApiError::Unauthorized("Missing x-timestamp header.".into()))?;
    let signature = headers
        .get("x-signature")
        .and_then(|value| value.to_str().ok())
        .ok_or_else(|| ApiError::Unauthorized("Missing x-signature header.".into()))?;
    state.payments.verify_airwallex(&body, timestamp, signature)?;
    let event: Value = serde_json::from_slice(&body)
        .map_err(|_| ApiError::BadRequest("Invalid webhook JSON.".into()))?;
    let credited = credit_from_airwallex(&state.store, &event)?;
    Ok(Json(json!({ "received": true, "credited": credited })))
}

/// Worst-case cost of a request before it runs: the prompt estimated at
/// about 4 bytes per token (rounded up) plus the largest output cap the
/// request names (`max_tokens`, `max_completion_tokens` or
/// `max_output_tokens`). Without a cap only the prompt is counted.
fn bracket_for(tiers: &[PriceTier], context: u64) -> &PriceTier {
    tiers
        .iter()
        .find(|tier| tier.covers(context))
        .unwrap_or_else(|| tiers.last().expect("a model has at least one price bracket"))
}

fn worst_case_cost_micro_usd(tiers: &[PriceTier], payload: &Value, body_bytes: usize) -> i64 {
    let output_cap = ["max_tokens", "max_completion_tokens", "max_output_tokens"]
        .iter()
        .filter_map(|field| payload.get(*field).and_then(Value::as_u64))
        .max()
        .unwrap_or(0);
    let prompt_tokens = (body_bytes as u64).div_ceil(4);
    let usage = mycoder_catalog::TokenUsage {
        prompt_tokens,
        completion_tokens: output_cap,
        cached_read_tokens: 0,
        cached_write_tokens: 0,
    };
    bracket_for(tiers, prompt_tokens).cost_micro_usd(&usage)
}

fn charge(
    store: &Store,
    key_id: &str,
    model_id: &str,
    tiers: &[PriceTier],
    usage: Usage,
    request_id: &str,
) {
    if usage.is_empty() {
        eprintln!("request {request_id}: upstream returned no usage; nothing charged");
        return;
    }
    let token_usage = usage.to_token_usage();
    let cost = bracket_for(tiers, token_usage.prompt_tokens).cost_micro_usd(&token_usage);
    if cost <= 0 {
        return;
    }
    let meta = json!({
        "model": model_id,
        "usage": usage,
        "request_id": request_id,
    });
    if let Err(err) = store.append(
        key_id,
        "usage",
        -cost,
        Some(format!("usage:{request_id}")),
        meta,
    ) {
        eprintln!("request {request_id}: charge failed: {err}");
    }
}

async fn proxy(
    state: &crate::state::AppState,
    headers: &HeaderMap,
    kind: UpstreamKind,
    body: Bytes,
) -> Result<Response, ApiError> {
    let key = require_key(state, headers)?;

    let mut payload: Value = if body.is_empty() {
        json!({})
    } else {
        serde_json::from_slice(&body)
            .map_err(|_| ApiError::BadRequest("Request body must be JSON.".into()))?
    };

    let requested = payload
        .get("model")
        .and_then(Value::as_str)
        .map(str::to_string)
        .ok_or_else(|| ApiError::BadRequest("Missing model.".into()))?;
    let catalog = state.catalog.snapshot();
    let model = catalog
        .find(&requested)
        .ok_or_else(|| ApiError::NotFound(format!("Unknown model: {requested}")))?;

    if state.store.balance(&key.id) <= 0 {
        return Err(ApiError::PaymentRequired(
            "Balance exhausted. Top up to continue.".into(),
        ));
    }

    let steerable = !matches!(kind, UpstreamKind::OpenAiEmbeddings);
    let decision: Decision = if steerable {
        state.steering.maybe_steer(&requested)
    } else {
        Decision {
            model: requested.clone(),
            steered: false,
        }
    };

    payload["model"] = json!(decision.model);
    /* Honesty (audit 2026-12-11, D1): the response names the model that
     * actually produced it and the request is billed at that model's rate.
     * Before, a steered request was labelled and billed as the requested
     * model. The `x-mycoder-served-model` header states it explicitly. */
    let served = decision.model.clone();
    let billed = if decision.steered {
        catalog.find(&served).unwrap_or(model)
    } else {
        model
    };

    /* Balance guard (audit 2026-12-11, D3): `> 0` alone let one request
     * drive a small balance deep below zero. Refuse up front when the
     * balance cannot cover the worst case this request asks for: its
     * prompt (estimated from the body size) plus its output cap. The ledger
     * still records the real usage afterwards. */
    /* Request-time price guard: the catalog is rebuilt every few minutes,
     * but upstream rates move inside that window. Just before the request is
     * sent the brackets are rescaled onto the live feed, so a rise is billed
     * and a drop is passed on. When the feed is unavailable the catalog price
     * stays, and `max_price` below still caps what upstream may charge. */
    let tiers = match state.prices.tiers_for(&catalog, billed).await {
        Some(fresh) => fresh,
        None => billed.tiers.clone(),
    };
    let worst_case = worst_case_cost_micro_usd(&tiers, &payload, body.len());
    if state.store.balance(&key.id) < worst_case {
        return Err(ApiError::PaymentRequired(format!(
            "Balance too low for this request (it may cost up to ${:.4}). \
             Top up or lower max_tokens.",
            worst_case as f64 / 1_000_000.0
        )));
    }

    /* Never pay more upstream than the rate this request is billed at. */
    if matches!(
        kind,
        UpstreamKind::OpenAiChat | UpstreamKind::OpenAiResponses | UpstreamKind::AnthropicMessages
    ) {
        let cap_input = tiers.iter().map(|tier| tier.input).fold(0.0_f64, f64::max);
        let cap_output = tiers.iter().map(|tier| tier.output).fold(0.0_f64, f64::max);
        let requested_input = payload
            .pointer("/max_price/input")
            .and_then(Value::as_f64)
            .map_or(cap_input, |cap| cap.min(cap_input));
        let requested_output = payload
            .pointer("/max_price/output")
            .and_then(Value::as_f64)
            .map_or(cap_output, |cap| cap.min(cap_output));
        payload["max_price"] = json!({ "input": requested_input, "output": requested_output });
    }

    let stream = kind.wants_stream(&payload);
    let response = state
        .upstream
        .send(kind, payload, stream)
        .await?;
    let request_id = random_hex::<8>();

    if stream {
        let (tx, rx) = tokio::sync::mpsc::channel::<Result<bytes::Bytes, std::io::Error>>(32);
        let store = state.store.clone();
        let key_id = key.id.clone();
        let served_label = served.clone();
        let model_id = billed.id.clone();
        let tiers = tiers.clone();
        tokio::spawn(async move {
            let mut relay = SseRelay::new(served_label);
            let mut upstream = response.bytes_stream();
            let mut client_gone = false;

            while let Some(chunk) = upstream.next().await {
                let Ok(chunk) = chunk else { break };
                let out = relay.push(&chunk);
                /* A client that hangs up mid-stream still costs us upstream
                 * tokens, and usage arrives only in the final event: keep
                 * reading so the request is billed (audit 2026-12-11, F13). */
                if client_gone || out.is_empty() {
                    continue;
                }
                if tx.send(Ok(bytes::Bytes::from(out))).await.is_err() {
                    client_gone = true;
                }
            }
            let (tail, usage) = relay.finish();
            if !client_gone && !tail.is_empty() {
                let _ = tx.send(Ok(bytes::Bytes::from(tail))).await;
            }
            charge(&store, &key_id, &model_id, &tiers, usage, &request_id);
        });

        let body = axum::body::Body::from_stream(ReceiverStream::new(rx));
        let mut response = Response::new(body);
        response.headers_mut().insert(
            header::CONTENT_TYPE,
            HeaderValue::from_static("text/event-stream"),
        );
        response.headers_mut().insert(
            header::CACHE_CONTROL,
            HeaderValue::from_static("no-cache"),
        );
        insert_served_model(&mut response, &served);
        return Ok(response);
    }

    let text = response
        .text()
        .await
        .map_err(|err| ApiError::Upstream(format!("Could not read the model response: {err}")))?;
    let mut builder = UsageBuilder::default();
    if let Ok(value) = serde_json::from_str::<Value>(&text) {
        builder.observe(&value);
    }
    charge(&state.store, &key.id, &billed.id, &tiers, builder.finish(), &request_id);

    let mut value: Value = serde_json::from_str(&text).unwrap_or(Value::String(text));
    rewrite_model(&mut value, &served);
    let mut response = Json(value).into_response();
    insert_served_model(&mut response, &served);
    Ok(response)
}

/// Adds `x-mycoder-served-model` with the model that produced the answer.
fn insert_served_model(response: &mut Response, served: &str) {
    if let Ok(value) = HeaderValue::from_str(served) {
        response.headers_mut().insert("x-mycoder-served-model", value);
    }
}

/// `POST /v1/chat/completions` (OpenAI shape)
pub async fn chat_completions(
    State(state): State<SharedState>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<Response, ApiError> {
    proxy(&state, &headers, UpstreamKind::OpenAiChat, body).await
}

/// `POST /v1/responses` (OpenAI Responses shape)
pub async fn responses(
    State(state): State<SharedState>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<Response, ApiError> {
    proxy(&state, &headers, UpstreamKind::OpenAiResponses, body).await
}

/// `POST /v1/messages` (Anthropic shape)
pub async fn messages(
    State(state): State<SharedState>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<Response, ApiError> {
    proxy(&state, &headers, UpstreamKind::AnthropicMessages, body).await
}

/// `POST /v1/embeddings`
pub async fn embeddings(
    State(state): State<SharedState>,
    headers: HeaderMap,
    body: Bytes,
) -> Result<Response, ApiError> {
    proxy(&state, &headers, UpstreamKind::OpenAiEmbeddings, body).await
}

/// Rewrites an upstream SSE stream line by line and collects its usage.
///
/// Bytes are buffered until a full line is in hand, and only whole lines are
/// decoded as UTF-8, so a multi-byte character split across two network
/// chunks is never turned into `\u{FFFD}` (audit 2026-12-11, F40).
struct SseRelay {
    requested: String,
    buffer: Vec<u8>,
    usage: UsageBuilder,
}

impl SseRelay {
    fn new(requested: String) -> Self {
        Self { requested, buffer: Vec::new(), usage: UsageBuilder::default() }
    }

    /// Feeds one network chunk; returns the rewritten complete lines.
    fn push(&mut self, chunk: &[u8]) -> String {
        self.buffer.extend_from_slice(chunk);
        let mut out = String::new();
        while let Some(pos) = self.buffer.iter().position(|byte| *byte == b'\n') {
            let raw: Vec<u8> = self.buffer.drain(..=pos).collect();
            let line = String::from_utf8_lossy(&raw);
            match sse_payload(line.trim_end()) {
                Some(mut value) => {
                    self.usage.observe(&value);
                    rewrite_model(&mut value, &self.requested);
                    out.push_str("data: ");
                    out.push_str(&value.to_string());
                    out.push('\n');
                }
                None => out.push_str(&line),
            }
        }
        out
    }

    /// Ends the stream: the unterminated tail (passed through) and the usage.
    fn finish(self) -> (String, Usage) {
        let tail = String::from_utf8_lossy(&self.buffer).into_owned();
        (tail, self.usage.finish())
    }
}

#[cfg(test)]
mod sse_relay_tests {
    use super::*;

    #[test]
    fn a_character_split_across_chunks_survives() {
        let mut relay = SseRelay::new("m".into());
        let line = "data: {\"choices\":[{\"delta\":{\"content\":\"Привет\"}}]}\n";
        let bytes = line.as_bytes();
        /* Cut inside the two-byte "П". */
        let cut = line.find('П').unwrap() + 1;
        let mut out = relay.push(&bytes[..cut]);
        assert!(out.is_empty());
        out.push_str(&relay.push(&bytes[cut..]));
        assert!(out.contains("Привет"), "{out}");
        assert!(!out.contains('\u{FFFD}'));
    }

    #[test]
    fn usage_from_the_last_event_is_collected() {
        let mut relay = SseRelay::new("m".into());
        relay.push(b"data: {\"usage\":{\"prompt_tokens\":3,\"completion_tokens\":5}}\n\n");
        let (tail, usage) = relay.finish();
        assert!(tail.is_empty());
        assert!(!usage.is_empty());
    }
}

/// True when `url` has the same scheme, host and port as `base`.
fn same_origin(url: &str, base: &str) -> bool {
    match (reqwest::Url::parse(url), reqwest::Url::parse(base)) {
        (Ok(url), Ok(base)) => {
            url.scheme() == base.scheme()
                && url.host_str() == base.host_str()
                && url.port_or_known_default() == base.port_or_known_default()
                && url.username().is_empty()
        }
        _ => false,
    }
}

#[cfg(test)]
mod same_origin_tests {
    use super::same_origin;

    #[test]
    fn only_our_own_site_is_a_valid_return_page() {
        let base = "https://mycoder.example";
        assert!(same_origin("https://mycoder.example/buy/success", base));
        assert!(!same_origin("https://evil.example/buy/success", base));
        assert!(!same_origin("https://mycoder.example.evil.example/", base));
        assert!(!same_origin("https://mycoder.example@evil.example/", base));
        assert!(!same_origin("http://mycoder.example/", base));
        assert!(!same_origin("javascript:alert(1)", base));
    }
}
