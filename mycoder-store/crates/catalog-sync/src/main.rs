//! CLI wrapper around the catalog refresh.

use std::path::Path;

fn main() -> anyhow::Result<()> {
    let args: Vec<String> = std::env::args().collect();
    let out = catalog_sync::arg_value(&args, "--out")
        .unwrap_or_else(|| catalog_sync::DEFAULT_OUT.to_string());
    let extra = catalog_sync::arg_value(&args, "--extra")
        .unwrap_or_else(|| catalog_sync::DEFAULT_EXTRA.to_string());
    catalog_sync::refresh_to(Path::new(&out), Path::new(&extra))?;
    Ok(())
}
