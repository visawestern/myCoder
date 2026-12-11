//! Token usage extraction from OpenAI, Anthropic and Google response shapes.
//!
//! Cached tokens are split out of the prompt count: OpenAI and Google include
//! them in the prompt total, Anthropic reports them separately.

use serde::Serialize;
use serde_json::Value;

use mycoder_catalog::TokenUsage;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize)]
pub struct Usage {
    pub prompt_tokens: u64,
    pub completion_tokens: u64,
    pub cached_read_tokens: u64,
    pub cached_write_tokens: u64,
}

impl Usage {
    pub fn is_empty(&self) -> bool {
        *self == Usage::default()
    }

    pub fn to_token_usage(&self) -> TokenUsage {
        TokenUsage {
            prompt_tokens: self.prompt_tokens,
            completion_tokens: self.completion_tokens,
            cached_read_tokens: self.cached_read_tokens,
            cached_write_tokens: self.cached_write_tokens,
        }
    }
}

#[derive(Default)]
pub struct UsageBuilder {
    openai_prompt: u64,
    openai_cached: u64,
    responses_input: u64,
    responses_cached: u64,
    anthropic_input: u64,
    anthropic_cache_read: u64,
    anthropic_cache_write: u64,
    google_prompt: u64,
    google_cached: u64,
    completion: u64,
}

fn number(value: &Value, pointer: &str) -> u64 {
    value.pointer(pointer).and_then(Value::as_u64).unwrap_or(0)
}

impl UsageBuilder {
    /// Feed a whole response body or one parsed SSE event.
    pub fn observe(&mut self, value: &Value) {
        if let Some(usage) = value.get("usage") {
            self.openai_prompt = self.openai_prompt.max(number(usage, "/prompt_tokens"));
            self.openai_cached = self.openai_cached.max(number(usage, "/prompt_tokens_details/cached_tokens"));
            self.completion = self.completion.max(number(usage, "/completion_tokens"));

            self.anthropic_input = self.anthropic_input.max(number(usage, "/input_tokens"));
            self.anthropic_cache_read = self
                .anthropic_cache_read
                .max(number(usage, "/cache_read_input_tokens"));
            self.anthropic_cache_write = self
                .anthropic_cache_write
                .max(number(usage, "/cache_creation_input_tokens"));
            self.completion = self.completion.max(number(usage, "/output_tokens"));
        }

        if let Some(usage) = value.pointer("/message/usage") {
            self.anthropic_input = self.anthropic_input.max(number(usage, "/input_tokens"));
            self.anthropic_cache_read = self
                .anthropic_cache_read
                .max(number(usage, "/cache_read_input_tokens"));
            self.anthropic_cache_write = self
                .anthropic_cache_write
                .max(number(usage, "/cache_creation_input_tokens"));
            self.completion = self.completion.max(number(usage, "/output_tokens"));
        }

        if let Some(usage) = value.pointer("/response/usage") {
            self.responses_input = self.responses_input.max(number(usage, "/input_tokens"));
            self.responses_cached = self
                .responses_cached
                .max(number(usage, "/input_tokens_details/cached_tokens"));
            self.completion = self.completion.max(number(usage, "/output_tokens"));
        }

        if let Some(usage) = value.get("usageMetadata") {
            self.google_prompt = self.google_prompt.max(number(usage, "/promptTokenCount"));
            self.google_cached = self.google_cached.max(number(usage, "/cachedContentTokenCount"));
            self.completion = self.completion.max(number(usage, "/candidatesTokenCount"));
        }
    }

    pub fn finish(self) -> Usage {
        let (prompt, cached_read, cached_write) = if self.anthropic_input > 0
            || self.anthropic_cache_read > 0
            || self.anthropic_cache_write > 0
        {
            (
                self.anthropic_input,
                self.anthropic_cache_read,
                self.anthropic_cache_write,
            )
        } else if self.openai_prompt > 0 {
            (
                self.openai_prompt.saturating_sub(self.openai_cached),
                self.openai_cached,
                0,
            )
        } else if self.responses_input > 0 {
            (
                self.responses_input.saturating_sub(self.responses_cached),
                self.responses_cached,
                0,
            )
        } else if self.google_prompt > 0 {
            (
                self.google_prompt.saturating_sub(self.google_cached),
                self.google_cached,
                0,
            )
        } else {
            (0, 0, 0)
        };

        Usage {
            prompt_tokens: prompt,
            completion_tokens: self.completion,
            cached_read_tokens: cached_read,
            cached_write_tokens: cached_write,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(json: &str) -> Value {
        serde_json::from_str(json).unwrap()
    }

    #[test]
    fn openai_cached_tokens_are_split_out_of_the_prompt() {
        let mut builder = UsageBuilder::default();
        builder.observe(&parse(
            r#"{"usage":{"prompt_tokens":1000,"completion_tokens":200,"prompt_tokens_details":{"cached_tokens":400}}}"#,
        ));
        let usage = builder.finish();
        assert_eq!(usage.prompt_tokens, 600);
        assert_eq!(usage.completion_tokens, 200);
        assert_eq!(usage.cached_read_tokens, 400);
    }

    #[test]
    fn anthropic_cache_fields_are_separate_buckets() {
        let mut builder = UsageBuilder::default();
        builder.observe(&parse(
            r#"{"usage":{"input_tokens":100,"output_tokens":50,"cache_read_input_tokens":900,"cache_creation_input_tokens":300}}"#,
        ));
        let usage = builder.finish();
        assert_eq!(usage.prompt_tokens, 100);
        assert_eq!(usage.completion_tokens, 50);
        assert_eq!(usage.cached_read_tokens, 900);
        assert_eq!(usage.cached_write_tokens, 300);
    }

    #[test]
    fn anthropic_streaming_events_merge() {
        let mut builder = UsageBuilder::default();
        builder.observe(&parse(
            r#"{"type":"message_start","message":{"usage":{"input_tokens":100,"cache_read_input_tokens":900,"output_tokens":1}}}"#,
        ));
        builder.observe(&parse(
            r#"{"type":"message_delta","usage":{"output_tokens":250}}"#,
        ));
        let usage = builder.finish();
        assert_eq!(usage.prompt_tokens, 100);
        assert_eq!(usage.cached_read_tokens, 900);
        assert_eq!(usage.completion_tokens, 250);
    }

    #[test]
    fn google_usage_metadata_is_understood() {
        let mut builder = UsageBuilder::default();
        builder.observe(&parse(
            r#"{"usageMetadata":{"promptTokenCount":1000,"candidatesTokenCount":200,"cachedContentTokenCount":100}}"#,
        ));
        let usage = builder.finish();
        assert_eq!(usage.prompt_tokens, 900);
        assert_eq!(usage.completion_tokens, 200);
        assert_eq!(usage.cached_read_tokens, 100);
    }

    #[test]
    fn responses_api_usage_is_understood() {
        let mut builder = UsageBuilder::default();
        builder.observe(&parse(
            r#"{"response":{"usage":{"input_tokens":1000,"output_tokens":200,"input_tokens_details":{"cached_tokens":100}}}}"#,
        ));
        let usage = builder.finish();
        assert_eq!(usage.prompt_tokens, 900);
        assert_eq!(usage.completion_tokens, 200);
        assert_eq!(usage.cached_read_tokens, 100);
    }

    #[test]
    fn empty_events_stay_empty() {
        let mut builder = UsageBuilder::default();
        builder.observe(&parse(r#"{"choices":[{"delta":{"content":"hi"}}]}"#));
        assert!(builder.finish().is_empty());
    }
}
