//! Shared core of `iqos_cli` and the tray app: SCP protocol, USB/BLE device access,
//! device control and the stick log.

pub mod control;
pub mod device;
pub mod protocol;
pub mod store;
