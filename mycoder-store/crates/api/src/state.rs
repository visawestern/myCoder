//! Shared application state.

use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use mycoder_catalog::LiveCatalog;

use crate::payments::Payments;
use crate::pricing::FreshPrices;
use crate::steering::Steering;
use crate::store::Store;
use crate::upstream::Upstream;

pub struct AppState {
    pub store: Store,
    pub steering: Steering,
    pub upstream: Upstream,
    pub payments: Payments,
    pub catalog: LiveCatalog,
    pub prices: FreshPrices,
    pub public_base: String,
    pub key_issuance: KeyIssuanceLimiter,
}

pub type SharedState = Arc<AppState>;

/// Caps how many keys `POST /v1/keys` issues per minute across the whole
/// service (audit 2026-12-11, D4). The route needs no login, so without a
/// cap anyone could fill the key store with a loop. A global window is used
/// on purpose: per-IP limits are easy to dodge behind a proxy, and honest
/// buyers create one key, not dozens a minute.
pub struct KeyIssuanceLimiter {
    limit: u32,
    window: Duration,
    state: Mutex<(Instant, u32)>,
}

impl KeyIssuanceLimiter {
    pub const DEFAULT_PER_MINUTE: u32 = 30;

    pub fn new(limit: u32, window: Duration) -> Self {
        Self {
            limit,
            window,
            state: Mutex::new((Instant::now(), 0)),
        }
    }

    /// Takes one slot if the current window still has room.
    pub fn try_acquire(&self) -> bool {
        self.try_acquire_at(Instant::now())
    }

    fn try_acquire_at(&self, now: Instant) -> bool {
        let mut guard = self.state.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        if now.duration_since(guard.0) >= self.window {
            *guard = (now, 0);
        }
        if guard.1 >= self.limit {
            return false;
        }
        guard.1 += 1;
        true
    }
}

impl Default for KeyIssuanceLimiter {
    fn default() -> Self {
        Self::new(Self::DEFAULT_PER_MINUTE, Duration::from_secs(60))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn limiter_refuses_over_the_limit_and_resets_after_the_window() {
        let limiter = KeyIssuanceLimiter::new(2, Duration::from_secs(60));
        let start = Instant::now();
        assert!(limiter.try_acquire_at(start));
        assert!(limiter.try_acquire_at(start));
        assert!(!limiter.try_acquire_at(start + Duration::from_secs(30)));
        assert!(limiter.try_acquire_at(start + Duration::from_secs(61)));
    }
}
