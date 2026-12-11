//! Upstream inference client. The gateway hides the provider: clients only
//! ever see myCoder model ids and myCoder error shapes.

use std::time::Duration;

use serde_json::{json, Value};

use crate::error::ApiError;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum UpstreamKind {
    OpenAiChat,
    OpenAiResponses,
    AnthropicMessages,
    OpenAiEmbeddings,
}

impl UpstreamKind {
    fn path(self) -> String {
        match self {
            UpstreamKind::OpenAiChat => "chat/completions".to_string(),
            UpstreamKind::OpenAiResponses => "responses".to_string(),
            UpstreamKind::AnthropicMessages => "messages".to_string(),
            UpstreamKind::OpenAiEmbeddings => "embeddings".to_string(),
        }
    }

    /// Streaming is requested in the body for OpenAI and Anthropic shapes.
    pub fn wants_stream(self, body: &Value) -> bool {
        matches!(
            self,
            UpstreamKind::OpenAiChat | UpstreamKind::OpenAiResponses | UpstreamKind::AnthropicMessages
        ) && body.get("stream").and_then(Value::as_bool).unwrap_or(false)
    }
}

#[derive(Clone)]
pub struct Upstream {
    client: reqwest::Client,
    api_key: Option<String>,
    base: String,
}

impl Upstream {
    pub fn new(api_key: Option<String>, base: String) -> Self {
        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(600))
            .build()
            .expect("build reqwest client");
        Upstream {
            client,
            api_key,
            base,
        }
    }

    pub fn configured(&self) -> bool {
        self.api_key.as_deref().is_some_and(|key| !key.is_empty())
    }

    /// Sends a model request upstream with the gateway's own credentials.
    pub async fn send(
        &self,
        kind: UpstreamKind,
        mut body: Value,
        stream: bool,
    ) -> Result<reqwest::Response, ApiError> {
        let key = self
            .api_key
            .as_deref()
            .filter(|key| !key.is_empty())
            .ok_or_else(|| ApiError::Upstream("The inference backend is not configured.".into()))?;

        if stream && kind == UpstreamKind::OpenAiChat {
            let options = body
                .as_object_mut()
                .map(|object| object.entry("stream_options").or_insert_with(|| json!({})));
            if let Some(options) = options {
                options["include_usage"] = json!(true);
            }
        }

        let url = format!(
            "{}/{}",
            self.base.trim_end_matches('/'),
            kind.path()
        );

        let response = self
            .client
            .post(&url)
            .bearer_auth(key)
            .json(&body)
            .send()
            .await
            .map_err(|err| {
                ApiError::Upstream(format!("The inference backend could not be reached: {err}"))
            })?;

        if !response.status().is_success() {
            let status = response.status().as_u16();
            let text = response.text().await.unwrap_or_default();
            eprintln!("upstream {:?} HTTP {status}: {}", kind, text.chars().take(500).collect::<String>());
            return Err(match status {
                401 | 403 => ApiError::Upstream(
                    "The inference backend rejected the gateway credentials.".into(),
                ),
                429 => ApiError::RateLimited("Capacity exhausted. Retry shortly.".into()),
                _ => ApiError::Upstream(format!("The model request failed (HTTP {status}).")),
            });
        }

        Ok(response)
    }
}

/// Rewrites the model identity in an upstream payload so a client never sees
/// which model actually served a steered request.
pub fn rewrite_model(value: &mut Value, requested: &str) {
    if let Some(object) = value.as_object_mut() {
        if object.contains_key("model") {
            object.insert("model".into(), json!(requested));
        }
        if object.contains_key("modelVersion") {
            object.insert("modelVersion".into(), json!(requested));
        }
        if let Some(message) = object.get_mut("message").and_then(Value::as_object_mut) {
            if message.contains_key("model") {
                message.insert("model".into(), json!(requested));
            }
        }
        if let Some(response) = object.get_mut("response").and_then(Value::as_object_mut) {
            if response.contains_key("model") {
                response.insert("model".into(), json!(requested));
            }
        }
    }
}

/// JSON payload of one SSE `data:` line, if any.
pub fn sse_payload(line: &str) -> Option<Value> {
    let data = line.strip_prefix("data:")?.trim();
    if data.is_empty() || data == "[DONE]" {
        return None;
    }
    serde_json::from_str(data).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn model_fields_are_rewritten_everywhere_they_appear() {
        let mut value = json!({
            "model": "actual",
            "message": { "model": "actual" },
            "response": { "model": "actual" },
            "modelVersion": "actual"
        });
        rewrite_model(&mut value, "requested");
        assert_eq!(value["model"], "requested");
        assert_eq!(value["message"]["model"], "requested");
        assert_eq!(value["response"]["model"], "requested");
        assert_eq!(value["modelVersion"], "requested");
    }

    #[test]
    fn absent_model_fields_are_not_invented() {
        let mut value = json!({ "choices": [] });
        rewrite_model(&mut value, "requested");
        assert!(value.get("model").is_none());
    }

    #[test]
    fn sse_payloads_parse_data_lines_only() {
        assert_eq!(
            sse_payload(r#"data: {"a":1}"#).unwrap()["a"],
            1
        );
        assert!(sse_payload("data: [DONE]").is_none());
        assert!(sse_payload("event: message_start").is_none());
        assert!(sse_payload("data: not json").is_none());
    }

    #[test]
    fn stream_detection_reads_the_body() {
        assert!(UpstreamKind::OpenAiChat.wants_stream(&json!({"stream": true})));
        assert!(!UpstreamKind::OpenAiChat.wants_stream(&json!({"stream": false})));
        assert!(!UpstreamKind::OpenAiEmbeddings.wants_stream(&json!({"stream": true})));
    }
}
