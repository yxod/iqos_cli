//! Device control over Bluetooth LE: settings, diagnosis, lock, Find My IQOS.
//!
//! The commands come from the [`iqos`](https://github.com/V-VX/iqos) crate (GPL-3.0), which
//! has been tested on real devices. This module finds the device, opens the session and maps CLI arguments onto that crate.

use std::time::Duration;

use anyhow::{anyhow, bail, Context, Result};
use btleplug::platform::Peripheral;
use colored::Colorize;
use iqos::{
    BrightnessLevel, DeviceCapability, DeviceModel, FlexBatteryMode, FlexBatterySettings, FlexPuffSetting, Iqos,
    IqosBle, VibrationSettings,
};
use serde_json::{json, Value};

/// `--model` values (lowercase, dashes).
pub fn parse_model(s: &str) -> Result<DeviceModel> {
    Ok(match s.to_ascii_lowercase().replace(['_', ' '], "-").as_str() {
        "iluma" => DeviceModel::Iluma,
        "iluma-prime" => DeviceModel::IlumaPrime,
        "iluma-one" => DeviceModel::IlumaOne,
        "iluma-i" => DeviceModel::IlumaI,
        "iluma-i-prime" => DeviceModel::IlumaIPrime,
        "iluma-i-one" => DeviceModel::IlumaIOne,
        _ => bail!("unknown model '{s}' (iluma, iluma-prime, iluma-one, iluma-i, iluma-i-prime, iluma-i-one)"),
    })
}

pub fn model_name(m: DeviceModel) -> &'static str {
    match m {
        DeviceModel::Iluma => "ILUMA",
        DeviceModel::IlumaPrime => "ILUMA PRIME",
        DeviceModel::IlumaOne => "ILUMA ONE",
        DeviceModel::IlumaI => "ILUMA i",
        DeviceModel::IlumaIPrime => "ILUMA i PRIME",
        DeviceModel::IlumaIOne => "ILUMA i ONE",
        DeviceModel::Unknown => "unknown model",
    }
}

/// What to do with the connected device.
#[derive(Debug, Clone)]
pub enum Action {
    Info,
    Battery,
    Diagnosis,
    Brightness(Option<BrightnessLevel>),
    Vibration(Vec<(String, bool)>),
    FlexPuff(Option<bool>),
    FlexBattery { mode: Option<FlexBatteryMode>, pause: Option<bool> },
    SmartGesture(bool),
    AutoStart(Option<bool>),
    Lock,
    Unlock,
    FindMyIqos { seconds: Option<u64> },
}

/// A connected control session.
struct Session {
    peripheral: Peripheral,
    ble: IqosBle,
    iqos: Iqos<IqosBle>,
    model: DeviceModel,
    name: String,
}

async fn connect(model_override: Option<DeviceModel>, scan_timeout: Duration, verbose: bool) -> Result<Session> {
    let (peripheral, name) = crate::device::find_peripheral(scan_timeout, verbose).await?;
    let ble = IqosBle::connect_and_discover(peripheral.clone())
        .await
        .map_err(|e| anyhow!("cannot open a session: {e}"))?;
    // ILUMA i PRIME advertises without a name, so fall back to the Device Information model number.
    let model = model_override
        .or(Some(ble.model()).filter(|m| *m != DeviceModel::Unknown))
        .or_else(|| {
            ble.device_info()
                .model_number
                .as_deref()
                .map(DeviceModel::from_local_name)
                .filter(|m| *m != DeviceModel::Unknown)
        })
        .unwrap_or(DeviceModel::Unknown);
    let iqos = Iqos::new(ble.clone());
    Ok(Session { peripheral, ble, iqos, model, name })
}

fn require(s: &Session, cap: DeviceCapability, what: &str) -> Result<()> {
    if s.model == DeviceModel::Unknown {
        bail!("could not detect the model; pass it with --model (e.g. --model iluma-i-prime)");
    }
    if !s.model.supports(cap) {
        bail!("{what} is not supported on {}", model_name(s.model));
    }
    Ok(())
}

fn on_off(b: bool) -> colored::ColoredString {
    if b {
        "on".green()
    } else {
        "off".dimmed()
    }
}

pub fn run(action: Action, model: Option<DeviceModel>, scan_timeout: Duration, verbose: bool, as_json: bool) -> Result<()> {
    let rt = tokio::runtime::Builder::new_multi_thread().enable_all().build()?;
    rt.block_on(async {
        let s = connect(model, scan_timeout, verbose).await?;
        let result = perform(&s, action, as_json).await;
        let _ = btleplug::api::Peripheral::disconnect(&s.peripheral).await;
        result
    })
}

async fn perform(s: &Session, action: Action, as_json: bool) -> Result<()> {
    let e = |err: iqos::Error| anyhow!("{err}");
    let out = |v: Value, text: String| {
        if as_json {
            println!("{}", serde_json::to_string_pretty(&v).unwrap());
        } else {
            println!("{text}");
        }
    };
    match action {
        Action::Info => {
            let st = s.iqos.read_device_status(s.model, s.ble.device_info().clone()).await.map_err(e)?;
            let level = s.ble.read_battery_level().await.ok();
            let i = &st.device_info;
            let v = json!({
                "name": s.name, "model": model_name(s.model), "modelNumber": i.model_number, "serial": i.serial_number,
                "software": i.software_revision, "manufacturer": i.manufacturer_name,
                "productNumber": st.product_number, "firmware": st.stick_firmware.to_string(),
                "holderProductNumber": st.holder_product_number, "holderFirmware": st.holder_firmware.map(|f| f.to_string()),
                "battery": level, "batteryVoltage": st.battery_voltage,
            });
            let mut t = format!("{}  {}\n", s.name.bold(), model_name(s.model).dimmed());
            let mut row = |k: &str, val: Option<String>| {
                if let Some(val) = val {
                    t += &format!("{:<16}{val}\n", k.dimmed());
                }
            };
            row("Model number", i.model_number.clone());
            row("Serial", i.serial_number.clone());
            row("Product", Some(st.product_number.clone()));
            row("Firmware", Some(st.stick_firmware.to_string()));
            row("Holder product", st.holder_product_number.clone());
            row("Holder firmware", st.holder_firmware.map(|f| f.to_string()));
            row("Software", i.software_revision.clone());
            row("Battery", level.map(|b| format!("{b}%")));
            row("Voltage", st.battery_voltage.map(|v| format!("{v:.2} V")));
            out(v, t.trim_end().to_string());
        }
        Action::Battery => {
            let level = s.ble.read_battery_level().await.map_err(e)?;
            let volt = s.iqos.read_battery_voltage().await.ok();
            let t = match volt {
                Some(v) => format!("Battery  {}  {}", format!("{level}%").bold(), format!("{v:.2} V").dimmed()),
                None => format!("Battery  {}", format!("{level}%").bold()),
            };
            out(json!({"battery": level, "voltage": volt}), t);
        }
        Action::Diagnosis => {
            let d = s.iqos.read_diagnosis().await.map_err(e)?;
            let mut t = String::new();
            if let Some(n) = d.total_smoking_count {
                t += &format!("{:<14}{}\n", "Total sticks".dimmed(), n.to_string().bold());
            }
            if let Some(n) = d.days_used {
                t += &format!("{:<14}{n}\n", "Days used".dimmed());
            }
            if let Some(v) = d.battery_voltage {
                t += &format!("{:<14}{v:.2} V\n", "Voltage".dimmed());
            }
            out(
                json!({"totalSticks": d.total_smoking_count, "daysUsed": d.days_used, "batteryVoltage": d.battery_voltage}),
                t.trim_end().to_string(),
            );
        }
        Action::Brightness(None) => {
            require(s, DeviceCapability::Brightness, "Brightness")?;
            let b = s.iqos.read_brightness().await.map_err(e)?;
            out(json!({"brightness": b.as_str()}), format!("Brightness  {}", b.as_str().bold()));
        }
        Action::Brightness(Some(level)) => {
            require(s, DeviceCapability::Brightness, "Brightness")?;
            s.iqos.set_brightness(level).await.map_err(e)?;
            out(json!({"brightness": level.as_str()}), format!("Brightness set to {}", level.as_str().bold()));
        }
        Action::Vibration(changes) => {
            require(s, DeviceCapability::Vibration, "Vibration settings")?;
            let cur = s.iqos.read_vibration_settings(s.model).await.map_err(e)?;
            if changes.is_empty() {
                print_vibration(&cur, as_json);
                return Ok(());
            }
            let mut v = (
                cur.when_heating_start(),
                cur.when_starting_to_use(),
                cur.when_puff_end(),
                cur.when_manually_terminated(),
                cur.when_charging_start(),
            );
            for (flag, on) in changes {
                match flag.as_str() {
                    "heating" => v.0 = on,
                    "starting" | "ready" => v.1 = on,
                    "puffend" | "puff-end" => v.2 = on,
                    "terminated" | "stop" => v.3 = on,
                    "charge" | "charging" => {
                        if v.4.is_none() {
                            bail!("charge-start vibration is not available on {}", model_name(s.model));
                        }
                        v.4 = Some(on);
                    }
                    other => bail!("unknown vibration flag '{other}' (heating, starting, puffend, terminated, charge)"),
                }
            }
            let new = match v.4 {
                Some(c) => VibrationSettings::with_charge_start(v.0, v.1, v.2, v.3, c),
                None => VibrationSettings::new(v.0, v.1, v.2, v.3),
            };
            s.iqos.update_vibration_settings(s.model, new).await.map_err(e)?;
            if !as_json {
                println!("Vibration updated.");
            }
            print_vibration(&new, as_json);
        }
        Action::FlexPuff(None) => {
            require(s, DeviceCapability::FlexPuff, "FlexPuff")?;
            let f = s.iqos.read_flexpuff(s.model).await.map_err(e)?;
            out(json!({"flexpuff": f.is_enabled()}), format!("FlexPuff  {}", on_off(f.is_enabled())));
        }
        Action::FlexPuff(Some(on)) => {
            require(s, DeviceCapability::FlexPuff, "FlexPuff")?;
            s.iqos.set_flexpuff(s.model, FlexPuffSetting::new(on)).await.map_err(e)?;
            out(json!({"flexpuff": on}), format!("FlexPuff {}", on_off(on)));
        }
        Action::FlexBattery { mode, pause } => {
            require(s, DeviceCapability::FlexBattery, "FlexBattery")?;
            let cur = s.iqos.read_flexbattery(s.model).await.map_err(e)?;
            let next = if mode.is_some() || pause.is_some() {
                let n = FlexBatterySettings::new(mode.unwrap_or(cur.mode()), pause.or(cur.pause_mode()));
                s.iqos.set_flexbattery(s.model, n).await.map_err(e)?;
                n
            } else {
                cur
            };
            let mode_name = match next.mode() {
                FlexBatteryMode::Performance => "performance",
                FlexBatteryMode::Eco => "eco",
            };
            let mut t = format!("FlexBattery  {}", mode_name.bold());
            if let Some(p) = next.pause_mode() {
                t += &format!("  pause mode {}", on_off(p));
            }
            out(json!({"mode": mode_name, "pauseMode": next.pause_mode()}), t);
        }
        Action::SmartGesture(on) => {
            require(s, DeviceCapability::SmartGesture, "Smart Gesture")?;
            s.iqos.set_smartgesture(s.model, on).await.map_err(e)?;
            out(json!({"smartGesture": on}), format!("Smart Gesture {}", on_off(on)));
        }
        Action::AutoStart(None) => {
            require(s, DeviceCapability::AutoStart, "AutoStart")?;
            let on = s.iqos.read_autostart(s.model).await.map_err(e)?;
            out(json!({"autostart": on}), format!("AutoStart  {}", on_off(on)));
        }
        Action::AutoStart(Some(on)) => {
            require(s, DeviceCapability::AutoStart, "AutoStart")?;
            s.iqos.set_autostart(s.model, on).await.map_err(e)?;
            out(json!({"autostart": on}), format!("AutoStart {}", on_off(on)));
        }
        Action::Lock => {
            require(s, DeviceCapability::DeviceLock, "Lock")?;
            s.iqos.lock(s.model).await.map_err(e)?;
            out(json!({"locked": true}), format!("{} Unlock with `iqos_cli unlock`.", "Device locked.".bold()));
        }
        Action::Unlock => {
            require(s, DeviceCapability::DeviceLock, "Unlock")?;
            s.iqos.unlock(s.model).await.map_err(e)?;
            out(json!({"locked": false}), "Device unlocked.".bold().to_string());
        }
        Action::FindMyIqos { seconds } => {
            s.iqos.find_my_iqos_start().await.map_err(e)?;
            match seconds {
                Some(n) => {
                    println!("Vibrating for {n} s…");
                    tokio::time::sleep(Duration::from_secs(n)).await;
                }
                None => {
                    println!("Vibrating — press Enter to stop.");
                    tokio::task::spawn_blocking(|| {
                        let mut line = String::new();
                        let _ = std::io::stdin().read_line(&mut line);
                    })
                    .await
                    .context("input")?;
                }
            }
            s.iqos.find_my_iqos_stop().await.map_err(e)?;
            println!("Stopped.");
        }
    }
    Ok(())
}

fn print_vibration(v: &VibrationSettings, as_json: bool) {
    if as_json {
        println!(
            "{}",
            serde_json::to_string_pretty(&json!({
                "heating": v.when_heating_start(), "starting": v.when_starting_to_use(), "puffend": v.when_puff_end(),
                "terminated": v.when_manually_terminated(), "charge": v.when_charging_start(),
            }))
            .unwrap()
        );
        return;
    }
    println!("{:<12}{}  {}", "heating", on_off(v.when_heating_start()), "heating started".dimmed());
    println!("{:<12}{}  {}", "starting", on_off(v.when_starting_to_use()), "ready to use".dimmed());
    println!("{:<12}{}  {}", "puffend", on_off(v.when_puff_end()), "session about to end".dimmed());
    println!("{:<12}{}  {}", "terminated", on_off(v.when_manually_terminated()), "stopped manually".dimmed());
    if let Some(c) = v.when_charging_start() {
        println!("{:<12}{}  {}", "charge", on_off(c), "charging started".dimmed());
    }
}

pub fn parse_on_off(s: &str) -> Result<bool> {
    match s.to_ascii_lowercase().as_str() {
        "on" | "enable" | "true" | "1" | "yes" => Ok(true),
        "off" | "disable" | "false" | "0" | "no" => Ok(false),
        _ => bail!("expected on/off, got '{s}'"),
    }
}
