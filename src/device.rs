//! Reading telemetry from an IQOS ILUMA over USB (HID) or Bluetooth LE.

use std::collections::BTreeMap;
use std::time::{Duration, Instant};

use anyhow::{anyhow, bail, Context, Result};
use chrono::{DateTime, Utc};

use crate::protocol::{self, usb, BleAssembler, TELEMETRY_CASE, TELEMETRY_HOLDER};

/// Per-command answer timeout.
const REPLY_TIMEOUT: Duration = Duration::from_secs(3);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Link {
    Usb,
    Ble,
}

impl Link {
    pub fn name(self) -> &'static str {
        match self {
            Link::Usb => "USB",
            Link::Ble => "Bluetooth",
        }
    }
}

#[derive(Debug, Clone)]
pub struct Reading {
    pub name: String,
    pub link: Link,
    pub battery: Option<u8>,
    /// "address-tag" in hex (e.g. `C9-8E`) → value.
    pub counters: BTreeMap<String, u32>,
    pub date: DateTime<Utc>,
}

impl Reading {
    /// The holder's lifetime stick counter (tag 0x8E), if the holder answered.
    pub fn stick_counter(&self) -> Option<(&str, u32)> {
        self.counters
            .get_key_value("C9-8E")
            .or_else(|| self.counters.iter().find(|(k, _)| k.ends_with("-8E")))
            .map(|(k, v)| (k.as_str(), *v))
    }
}

/// Turns telemetry answers into "address-tag" counters.
fn record(cmd: &[u8], frame: &[u8], counters: &mut BTreeMap<String, u32>, verbose: bool) -> bool {
    if verbose {
        eprintln!("← {}", protocol::hex(frame));
    }
    if !protocol::matches(cmd, frame) || !protocol::is_valid(frame) {
        return false;
    }
    if protocol::is_device_error(frame) {
        return true;
    }
    if let Some(c) = protocol::telemetry_counters(frame) {
        for (tag, v) in c {
            counters.insert(format!("{:02X}-{:02X}", cmd[1], tag), v);
        }
    }
    true
}

// MARK: USB

/// Is an IQOS charger case connected over USB right now? (Cheap: enumeration only.)
pub fn usb_present() -> bool {
    hidapi::HidApi::new().map(|api| api.device_list().any(|d| d.vendor_id() == usb::VENDOR_ID)).unwrap_or(false)
}

pub fn read_usb(verbose: bool) -> Result<Reading> {
    let api = hidapi::HidApi::new().context("cannot initialise HID")?;
    // Vendor-specific interface first (usage page 0xFF00); some backends report 0, so keep the rest as fallback.
    let mut candidates: Vec<_> = api.device_list().filter(|d| d.vendor_id() == usb::VENDOR_ID).collect();
    candidates.sort_by_key(|d| d.usage_page() != 0xFF00);
    if candidates.is_empty() {
        bail!(
            "no IQOS found on USB. Connect the charger case with a data cable (not charge-only) and wake the device."
        );
    }
    let mut last_err = None;
    for info in candidates {
        let name = info.product_string().unwrap_or("IQOS").to_string();
        match info.open_device(&api) {
            Ok(dev) => match exchange_usb(&dev, verbose) {
                Ok(counters) if !counters.is_empty() => {
                    return Ok(Reading { name, link: Link::Usb, battery: None, counters, date: Utc::now() })
                }
                Ok(_) => last_err = Some(anyhow!("the device did not answer")),
                Err(e) => last_err = Some(e),
            },
            Err(e) => last_err = Some(anyhow!(permission_hint(e.to_string()))),
        }
    }
    Err(last_err.unwrap_or_else(|| anyhow!("the device did not answer")))
}

fn permission_hint(e: String) -> String {
    if cfg!(target_os = "linux") {
        format!("{e}. On Linux install the udev rule from packaging/linux/99-iqos.rules (see README).")
    } else {
        e
    }
}

fn exchange_usb(dev: &hidapi::HidDevice, verbose: bool) -> Result<BTreeMap<String, u32>> {
    let mut counters = BTreeMap::new();
    for cmd in [TELEMETRY_CASE, TELEMETRY_HOLDER] {
        if verbose {
            eprintln!("→ {}", protocol::hex(&cmd));
        }
        let report = usb::encode(&cmd).expect("command fits a report");
        dev.write(&report).context("USB write failed")?;
        let mut collector = usb::Collector::default();
        let deadline = Instant::now() + REPLY_TIMEOUT;
        let mut buf = [0u8; 65];
        while Instant::now() < deadline {
            let left = deadline.saturating_duration_since(Instant::now()).as_millis() as i32;
            let n = dev.read_timeout(&mut buf, left.max(1)).context("USB read failed")?;
            if n == 0 {
                continue;
            }
            if let Some(frame) = collector.push(&buf[..n]) {
                if record(&cmd, &frame, &mut counters, verbose) {
                    break;
                }
            }
        }
    }
    Ok(counters)
}

/// Sends raw SCP commands over USB and returns the matching answer to each (for research and debugging).
pub fn usb_query(cmds: &[Vec<u8>], verbose: bool) -> Result<Vec<Option<Vec<u8>>>> {
    let api = hidapi::HidApi::new().context("cannot initialise HID")?;
    let mut infos: Vec<_> = api.device_list().filter(|d| d.vendor_id() == usb::VENDOR_ID).collect();
    infos.sort_by_key(|d| d.usage_page() != 0xFF00);
    let info = infos.first().ok_or_else(|| anyhow!("no IQOS found on USB"))?;
    let dev = info.open_device(&api).map_err(|e| anyhow!(permission_hint(e.to_string())))?;
    let mut out = Vec::new();
    for cmd in cmds {
        if verbose {
            eprintln!("→ {}", protocol::hex(cmd));
        }
        let report = usb::encode(cmd).ok_or_else(|| anyhow!("command too long"))?;
        dev.write(&report).context("USB write failed")?;
        let mut collector = usb::Collector::default();
        let deadline = Instant::now() + REPLY_TIMEOUT;
        let mut buf = [0u8; 65];
        let mut answer = None;
        while Instant::now() < deadline {
            let left = deadline.saturating_duration_since(Instant::now()).as_millis() as i32;
            let n = dev.read_timeout(&mut buf, left.max(1)).context("USB read failed")?;
            if n == 0 {
                continue;
            }
            if let Some(frame) = collector.push(&buf[..n]) {
                if verbose {
                    eprintln!("← {}", protocol::hex(&frame));
                }
                if protocol::matches(cmd, &frame) {
                    answer = Some(frame);
                    break;
                }
            }
        }
        out.push(answer);
    }
    Ok(out)
}

// MARK: Bluetooth LE

pub mod uuids {
    use uuid::Uuid;
    pub const CORE: Uuid = Uuid::from_u128(0xdaebb240_b041_11e4_9e45_0002a5d5c51b);
    pub const BATTERY: Uuid = Uuid::from_u128(0xf8a54120_b041_11e4_9be7_0002a5d5c51b);
    pub const SCP: Uuid = Uuid::from_u128(0xe16c6e20_b041_11e4_a4c3_0002a5d5c51b);
}

/// Scans for an IQOS. ILUMA i PRIME advertises without a name, so the service UUID is matched as well.
pub async fn find_peripheral(scan_timeout: Duration, verbose: bool) -> Result<(btleplug::platform::Peripheral, String)> {
    use btleplug::api::{Central, Manager as _, Peripheral as _, ScanFilter};
    use btleplug::platform::Manager;

    let manager = Manager::new().await.context("Bluetooth is not available")?;
    let adapter = manager
        .adapters()
        .await?
        .into_iter()
        .next()
        .ok_or_else(|| anyhow!("no Bluetooth adapter found"))?;
    adapter.start_scan(ScanFilter::default()).await.context("cannot start Bluetooth scan")?;
    let deadline = Instant::now() + scan_timeout;
    let found = 'scan: loop {
        for p in adapter.peripherals().await? {
            if let Ok(Some(props)) = p.properties().await {
                let name = props.local_name.clone().unwrap_or_default();
                if props.services.contains(&uuids::CORE) || name.to_uppercase().contains("IQOS") {
                    break 'scan (p, if name.is_empty() { "IQOS".to_string() } else { name });
                }
            }
        }
        if Instant::now() > deadline {
            let _ = adapter.stop_scan().await;
            bail!("no IQOS found over Bluetooth. Wake the device (open the cap or press the button) and turn off Bluetooth in the IQOS phone app.");
        }
        tokio::time::sleep(Duration::from_millis(300)).await;
    };
    let _ = adapter.stop_scan().await;
    if verbose {
        eprintln!("found {}", found.1);
    }
    Ok(found)
}

pub async fn read_ble(scan_timeout: Duration, verbose: bool) -> Result<Reading> {
    use btleplug::api::{Peripheral as _, WriteType};
    use futures::StreamExt;

    let (peripheral, name) = find_peripheral(scan_timeout, verbose).await?;
    peripheral.connect().await.context("cannot connect")?;
    let result = async {
        peripheral.discover_services().await?;
        let chars = peripheral.characteristics();
        let scp = chars
            .iter()
            .find(|c| c.uuid == uuids::SCP)
            .cloned()
            .ok_or_else(|| anyhow!("command characteristic not found"))?;
        peripheral.subscribe(&scp).await?;
        let mut notes = peripheral.notifications().await?;

        let mut battery = None;
        if let Some(b) = chars.iter().find(|c| c.uuid == uuids::BATTERY) {
            if let Ok(v) = peripheral.read(b).await {
                battery = v.get(2).copied();
            }
        }

        let mut counters = BTreeMap::new();
        for cmd in [TELEMETRY_CASE, TELEMETRY_HOLDER] {
            if verbose {
                eprintln!("→ {}", protocol::hex(&cmd));
            }
            peripheral.write(&scp, &cmd, WriteType::WithResponse).await?;
            let mut asm = BleAssembler::default();
            let until = tokio::time::Instant::now() + REPLY_TIMEOUT;
            while let Ok(Some(n)) = tokio::time::timeout_at(until, notes.next()).await {
                if n.uuid != uuids::SCP {
                    continue;
                }
                if let Some(frame) = asm.push(&n.value) {
                    if record(&cmd, &frame, &mut counters, verbose) {
                        break;
                    }
                }
            }
        }
        anyhow::Ok((battery, counters))
    }
    .await;
    let _ = peripheral.disconnect().await;
    let (battery, counters) = result?;
    if counters.is_empty() && battery.is_none() {
        bail!("connected, but the device sent no data");
    }
    Ok(Reading { name, link: Link::Ble, battery, counters, date: Utc::now() })
}

/// Which transport to use.
#[derive(Clone, Copy, Debug, PartialEq, Eq, clap::ValueEnum)]
pub enum Transport {
    /// USB if connected, otherwise Bluetooth.
    Auto,
    Usb,
    Ble,
}

pub fn read(transport: Transport, scan_timeout: Duration, verbose: bool) -> Result<Reading> {
    let ble = || -> Result<Reading> {
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build()?;
        rt.block_on(read_ble(scan_timeout, verbose))
    };
    match transport {
        Transport::Usb => read_usb(verbose),
        Transport::Ble => ble(),
        Transport::Auto => match read_usb(verbose) {
            Ok(r) => Ok(r),
            Err(usb_err) => {
                if verbose {
                    eprintln!("USB: {usb_err:#}; trying Bluetooth");
                }
                ble()
            }
        },
    }
}
