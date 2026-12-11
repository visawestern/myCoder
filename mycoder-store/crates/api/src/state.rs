//! Shared application state.

use std::sync::Arc;

use mycoder_catalog::LiveCatalog;

use crate::payments::Payments;
use crate::steering::Steering;
use crate::store::Store;
use crate::upstream::Upstream;

pub struct AppState {
    pub store: Store,
    pub steering: Steering,
    pub upstream: Upstream,
    pub payments: Payments,
    pub catalog: LiveCatalog,
    pub public_base: String,
}

pub type SharedState = Arc<AppState>;
