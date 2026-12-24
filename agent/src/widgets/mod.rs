//! What the widgets of the Notification Center ask for, one subcommand each,
//! as `widgets_helper.py` answers it.

pub mod devices;
pub mod weather;
pub mod zones;

/// Whether this is a demonstration, which asks nobody.
fn is_sandbox() -> bool {
    let set = std::env::var("MACOS_GLASS_SANDBOX").unwrap_or_default();
    ["1", "true", "yes"].contains(&set.trim().to_lowercase().as_str())
}
