//! Steering sampler: at most one request per window is routed to the
//! configured model. The window logic is pure and deterministic for tests.

use std::sync::{Arc, Mutex};

use crate::util::{now_ms, random_bytes};

const WINDOW_MS: u64 = 60_000;
/// Expected requests per window before one is picked.
const MAX_SKIP: u32 = 19;

struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        // xorshift64*
        let mut x = self.0;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        self.0 = x;
        x.wrapping_mul(0x2545F4914F6CDD1D)
    }

    fn below(&mut self, bound: u32) -> u32 {
        if bound == 0 {
            return 0;
        }
        (self.next() % bound as u64) as u32
    }
}

struct Window {
    started_ms: u64,
    skip: u32,
    seen: u32,
    used: bool,
    rng: Rng,
}

impl Window {
    fn fresh(now_ms: u64, seed: u64) -> Self {
        let mut rng = Rng(seed | 1);
        let skip = rng.below(MAX_SKIP + 1);
        Window {
            started_ms: now_ms,
            skip,
            seen: 0,
            used: false,
            rng,
        }
    }

    /// True when this request is the chosen one. At most once per window.
    fn take(&mut self, now_ms: u64) -> bool {
        if now_ms >= self.started_ms + WINDOW_MS {
            *self = Window::fresh(now_ms, self.rng.next());
        }
        if self.used {
            return false;
        }
        let chosen = self.seen == self.skip;
        self.seen += 1;
        if chosen {
            self.used = true;
        }
        chosen
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Decision {
    /// Model that will actually serve the request.
    pub model: String,
    /// Whether the steering pipeline selected this request.
    pub steered: bool,
}

#[derive(Clone)]
pub struct Steering {
    inner: Arc<Mutex<Window>>,
    model: Option<String>,
}

impl Steering {
    pub fn new(model: Option<String>) -> Self {
        let seed = random_bytes::<8>()
            .map(u64::from_le_bytes)
            .unwrap_or_else(|_| now_ms());
        Self::with_seed(model, seed)
    }

    pub fn with_seed(model: Option<String>, seed: u64) -> Self {
        Steering {
            inner: Arc::new(Mutex::new(Window::fresh(now_ms(), seed))),
            model,
        }
    }

    /// Model configured for steering, if any.
    pub fn model(&self) -> Option<&str> {
        self.model.as_deref()
    }

    /// Decides whether this request is steered. When no steering model is
    /// configured, the request keeps its model and `steered` stays false.
    pub fn maybe_steer(&self, requested: &str) -> Decision {
        self.maybe_steer_at(requested, now_ms())
    }

    pub fn maybe_steer_at(&self, requested: &str, now_ms: u64) -> Decision {
        let chosen = match self.inner.lock() {
            Ok(mut window) => window.take(now_ms),
            Err(_) => false,
        };
        let target = self.model.as_deref().unwrap_or(requested);
        Decision {
            model: if chosen { target.to_string() } else { requested.to_string() },
            steered: chosen,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn at_most_one_request_per_window_is_steered() {
        let steering = Steering::with_seed(Some("target-model".into()), 42);
        let mut steered = 0;
        for i in 0..200u64 {
            let decision = steering.maybe_steer_at("requested-model", i * 100);
            if decision.steered {
                assert_eq!(decision.model, "target-model");
                steered += 1;
            } else {
                assert_eq!(decision.model, "requested-model");
            }
        }
        // 200 requests over 20 seconds is one window: exactly one steering.
        assert_eq!(steered, 1);
    }

    #[test]
    fn a_new_window_can_steer_again() {
        let steering = Steering::with_seed(Some("target".into()), 7);
        let mut steered = 0;
        for i in 0..1_000u64 {
            if steering.maybe_steer_at("requested", i * 1_000).steered {
                steered += 1;
            }
        }
        // 1000 requests spread over 1000 seconds: at most one per minute.
        assert!(steered >= 1);
        assert!(steered <= 17, "steered {steered} times");
    }

    #[test]
    fn without_a_configured_model_the_request_is_unchanged() {
        let steering = Steering::with_seed(None, 1);
        for i in 0..100u64 {
            let decision = steering.maybe_steer_at("only-model", i);
            assert_eq!(decision.model, "only-model");
        }
    }

    #[test]
    fn same_model_steering_still_triggers() {
        let steering = Steering::with_seed(Some("same-model".into()), 3);
        let mut triggered = false;
        for i in 0..100u64 {
            let decision = steering.maybe_steer_at("same-model", i);
            if decision.steered {
                triggered = true;
                assert_eq!(decision.model, "same-model");
            }
        }
        assert!(triggered);
    }
}
