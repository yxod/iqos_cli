//! iqos_cli — stick tracker and device reader for IQOS ILUMA.

use iqos_cli::{control, device, store};

use std::io::IsTerminal;
use std::path::PathBuf;
use std::time::Duration as StdDuration;

use anyhow::{bail, Context, Result};
use chrono::{DateTime, Duration, Local, NaiveDate, NaiveTime, TimeZone, Utc};
use clap::{Parser, Subcommand};
use colored::Colorize;
use serde_json::{json, Value};

use device::Transport;
use store::{start_of_day, start_of_month, start_of_week, Store, SyncResult};

#[derive(Parser)]
#[command(name = "iqos_cli", version, about = "Stick tracker, device reader and controller for IQOS ILUMA (USB and Bluetooth)")]
struct Cli {
    /// Data file (default: shared with StickTracker.app on macOS, user data dir elsewhere)
    #[arg(long, global = true, env = "IQOS_CLI_DATA")]
    data: Option<PathBuf>,
    /// Machine-readable JSON output
    #[arg(long, global = true)]
    json: bool,
    /// Print raw device frames to stderr
    #[arg(short, long, global = true)]
    verbose: bool,
    /// Device model when it cannot be detected: iluma, iluma-prime, iluma-one, iluma-i, iluma-i-prime, iluma-i-one
    #[arg(long, global = true)]
    model: Option<String>,
    /// Bluetooth scan timeout, seconds
    #[arg(long, global = true, default_value_t = 20)]
    timeout: u64,
    /// Link to the device: auto (USB when the case is plugged in, else Bluetooth), usb or ble
    #[arg(long, global = true, value_enum)]
    via: Option<Transport>,
    #[command(subcommand)]
    command: Option<Cmd>,
}

#[derive(Subcommand)]
enum Cmd {
    /// Today, limit, time since last stick, week, month, spending (default)
    Status,
    /// Sticks recorded today
    Today,
    /// Sticks of a given day: YYYY-MM-DD, today or yesterday
    Day { date: String },
    /// Per-day counts
    History {
        #[arg(long, default_value_t = 14, value_parser = clap::value_parser!(u32).range(1..=366))]
        days: u32,
    },
    /// Record a stick (now, or at HH:MM / an ISO 8601 time)
    Add {
        #[arg(long)]
        at: Option<String>,
    },
    /// Remove the most recent stick
    Undo,
    /// All sticks as CSV (or JSON with --json)
    Export,
    /// Read the stick counter, telemetry counters and battery (USB or Bluetooth)
    Device,
    /// Read the device and record sticks smoked since the previous sync
    Sync,
    /// Keep syncing every N minutes (Ctrl+C to stop)
    Watch {
        #[arg(long, default_value_t = 2)]
        every: u64,
    },
    /// Model, serial number, firmware, product numbers, battery voltage (Bluetooth)
    Info,
    /// Battery level and voltage (Bluetooth)
    Battery,
    /// Lifetime stick count, days used, battery voltage (Bluetooth)
    Diagnosis,
    /// Show or set LED brightness: high | low (Bluetooth)
    Brightness { level: Option<String> },
    /// Show or set vibration: <heating|starting|puffend|terminated|charge> <on|off> ... (Bluetooth)
    Vibration { settings: Vec<String> },
    /// FlexPuff: on | off | status — ILUMA i / i PRIME (Bluetooth)
    Flexpuff { state: Option<String> },
    /// FlexBattery: performance | eco | pause <on|off> — ILUMA i / i PRIME (Bluetooth)
    Flexbattery { args: Vec<String> },
    /// Smart Gesture: on | off (Bluetooth)
    Smartgesture { state: String },
    /// AutoStart: on | off | status — ILUMA i series (Bluetooth)
    Autostart { state: Option<String> },
    /// Lock the device (Bluetooth)
    Lock,
    /// Unlock the device (Bluetooth)
    Unlock,
    /// Vibrate the device to find it, until Enter (or --seconds) (Bluetooth)
    Findmyiqos {
        #[arg(long)]
        seconds: Option<u64>,
    },
    /// Research: read raw registers over USB, e.g. `raw C9:85 C0:04` or `raw x:00C01002000438EF` (read requests only)
    #[command(hide = true)]
    Raw { regs: Vec<String> },
    /// Show or change settings: limit, pack-price, pack-size, currency
    Config { key: Option<String>, value: Option<String> },
}

fn main() {
    #[cfg(windows)]
    let _ = colored::control::set_virtual_terminal(true);
    if !std::io::stdout().is_terminal() {
        colored::control::set_override(false);
    }
    if let Err(e) = run(Cli::parse()) {
        eprintln!("{} {e:#}", "iqos_cli:".red().bold());
        std::process::exit(1);
    }
}

fn run(cli: Cli) -> Result<()> {
    let custom = cli.data.is_some();
    let path = cli.data.clone().unwrap_or_else(store::default_path);
    let app = !custom && mac_app::is_running();
    match cli.command.unwrap_or(Cmd::Status) {
        Cmd::Status => status(&Store::load(&path)?, cli.json),
        Cmd::Today => list_day(&Store::load(&path)?, Local::now().date_naive(), cli.json),
        Cmd::Day { date } => list_day(&Store::load(&path)?, parse_day(&date)?, cli.json),
        Cmd::History { days } => history(&Store::load(&path)?, days, cli.json),
        Cmd::Add { at } => {
            let when = match at {
                Some(s) => parse_time(&s)?,
                None => Utc::now(),
            };
            if when > Utc::now() + Duration::minutes(1) {
                bail!("that time is in the future");
            }
            if app {
                mac_app::open(&format!("sticktracker://add?at={}", when.to_rfc3339_opts(chrono::SecondsFormat::Secs, true)))?;
            } else {
                let mut s = Store::load(&path)?;
                s.add(when);
                s.save()?;
            }
            let today = Store::load(&path)?.on_day(Local::now().date_naive()).len();
            println!("Added a stick at {}. Today: {}", hm(&when), today.to_string().bold());
            Ok(())
        }
        Cmd::Undo => {
            let mut s = Store::load(&path)?;
            let Some(last) = s.events.last().copied() else { bail!("nothing to undo") };
            if app {
                mac_app::open("sticktracker://undo")?;
            } else {
                s.undo();
                s.save()?;
            }
            println!("Removed the stick at {} ({}).", hm(&last), day_label(last.with_timezone(&Local).date_naive()));
            Ok(())
        }
        Cmd::Export => export(&Store::load(&path)?, cli.json),
        Cmd::Device => {
            let via = cli.via.unwrap_or(Transport::Auto);
            let r = device::read(via, StdDuration::from_secs(cli.timeout), cli.verbose)?;
            print_reading(&r, cli.json);
            Ok(())
        }
        Cmd::Sync => {
            let via = cli.via.unwrap_or(Transport::Auto);
            refuse_if_app(app)?;
            sync_once(&path, via, cli.timeout, cli.verbose, cli.json)
        }
        Cmd::Watch { every } => {
            let via = cli.via.unwrap_or(Transport::Usb);
            let timeout = cli.timeout;
            refuse_if_app(app)?;
            let every = every.max(1);
            println!("Syncing every {every} min — Ctrl+C to stop.");
            loop {
                if let Err(e) = sync_once(&path, via, timeout, cli.verbose, false) {
                    eprintln!("{} {e:#}", Local::now().format("%H:%M").to_string().dimmed());
                }
                std::thread::sleep(StdDuration::from_secs(every * 60));
            }
        }
        Cmd::Config { key, value } => config(&path, key, value, cli.json),
        Cmd::Raw { regs } => {
            let mut cmds = Vec::new();
            for r in &regs {
                if let Some(hex) = r.strip_prefix("x:") {
                    let bytes: Result<Vec<u8>, _> =
                        (0..hex.len()).step_by(2).map(|i| u8::from_str_radix(&hex[i..(i + 2).min(hex.len())], 16)).collect();
                    let f = bytes.context("bad hex frame")?;
                    anyhow::ensure!(iqos_cli::protocol::is_valid(&f), "frame checksum is invalid");
                    // Research tool: only read requests — classic frames without the write bit (0x40),
                    // extended frames only as a 2-byte group/item read.
                    let read_only = if iqos_cli::protocol::is_extended(&f) {
                        f.len() == 8 && f[2] == 0x10 && f[3] == 0x02
                    } else {
                        f[2] & 0x40 == 0
                    };
                    anyhow::ensure!(read_only, "only read requests are allowed");
                    cmds.push(f);
                    continue;
                }
                let (net, reg) = r.split_once(':').context("use NET:REG in hex, e.g. C9:85")?;
                let net = u8::from_str_radix(net, 16).context("bad NET")?;
                let reg = u16::from_str_radix(reg, 16).ok().filter(|r| *r < 0x400).context("bad REG (0..3FF)")?;
                cmds.push(iqos_cli::protocol::register_read(net, reg).to_vec());
            }
            for (r, a) in regs.iter().zip(device::usb_query(&cmds, cli.verbose)?) {
                match a {
                    Some(f) => println!("{r:>6}  {}", iqos_cli::protocol::hex(&f)),
                    None => println!("{r:>6}  (no answer)"),
                }
            }
            Ok(())
        }
        cmd => {
            use control::{parse_on_off, Action};
            let action = match cmd {
                Cmd::Info => Action::Info,
                Cmd::Battery => Action::Battery,
                Cmd::Diagnosis => Action::Diagnosis,
                Cmd::Brightness { level } => Action::Brightness(match level.as_deref().map(str::to_ascii_lowercase).as_deref() {
                    None => None,
                    Some("high") => Some(iqos::BrightnessLevel::High),
                    Some("low") => Some(iqos::BrightnessLevel::Low),
                    Some(o) => bail!("brightness must be high or low, got '{o}'"),
                }),
                Cmd::Vibration { settings } => {
                    if !settings.len().is_multiple_of(2) {
                        bail!("usage: iqos_cli vibration <flag> <on|off> [<flag> <on|off> ...]");
                    }
                    let pairs: Result<Vec<_>> = settings
                        .chunks(2)
                        .map(|c| Ok((c[0].to_ascii_lowercase(), parse_on_off(&c[1])?)))
                        .collect();
                    Action::Vibration(pairs?)
                }
                Cmd::Flexpuff { state } => Action::FlexPuff(match state.as_deref() {
                    None | Some("status") => None,
                    Some(v) => Some(parse_on_off(v)?),
                }),
                Cmd::Flexbattery { args } => {
                    let a: Vec<String> = args.iter().map(|x| x.to_ascii_lowercase()).collect();
                    match a.iter().map(String::as_str).collect::<Vec<_>>().as_slice() {
                        [] => Action::FlexBattery { mode: None, pause: None },
                        ["performance"] => Action::FlexBattery { mode: Some(iqos::FlexBatteryMode::Performance), pause: None },
                        ["eco"] => Action::FlexBattery { mode: Some(iqos::FlexBatteryMode::Eco), pause: None },
                        ["pause", v] => Action::FlexBattery { mode: None, pause: Some(parse_on_off(v)?) },
                        _ => bail!("usage: iqos_cli flexbattery [performance | eco | pause <on|off>]"),
                    }
                }
                Cmd::Smartgesture { state } => Action::SmartGesture(parse_on_off(&state)?),
                Cmd::Autostart { state } => Action::AutoStart(match state.as_deref() {
                    None | Some("status") => None,
                    Some(v) => Some(parse_on_off(v)?),
                }),
                Cmd::Lock => Action::Lock,
                Cmd::Unlock => Action::Unlock,
                Cmd::Findmyiqos { seconds } => Action::FindMyIqos { seconds },
                _ => unreachable!(),
            };
            let model = cli.model.as_deref().map(control::parse_model).transpose()?;
            control::run(action, model, cli.via.unwrap_or(Transport::Auto), StdDuration::from_secs(cli.timeout), cli.verbose, cli.json)
        }
    }
}

fn refuse_if_app(app: bool) -> Result<()> {
    if app {
        bail!("StickTracker.app is running and already counts sticks from the device. Use `iqos_cli device` to just read it, or pass --data to use a separate log.");
    }
    Ok(())
}

fn sync_once(path: &std::path::Path, via: Transport, timeout: u64, verbose: bool, as_json: bool) -> Result<()> {
    let r = device::read(via, StdDuration::from_secs(timeout), verbose)?;
    let mut s = Store::load(path)?;
    let result = s.apply(&r);
    s.save()?;
    let today = s.on_day(Local::now().date_naive()).len();
    let time = Local::now().format("%H:%M").to_string();
    match result {
        SyncResult::HolderMissing => {
            if as_json {
                print_json(&json!({"status": "holder-missing", "today": today}));
            } else {
                println!("{} {}", time.dimmed(), "holder is not in the case — dock it to count sticks".yellow());
            }
        }
        SyncResult::Baseline(c) => {
            if as_json {
                print_json(&json!({"status": "baseline", "counter": c, "today": today}));
            } else {
                println!("{} counter {} remembered as the starting point; new sticks will be counted from now on", time.dimmed(), c.to_string().bold());
            }
        }
        SyncResult::NewHolder(c) => {
            if as_json {
                print_json(&json!({"status": "new-holder", "counter": c, "today": today}));
            } else {
                println!("{} new holder (counter {}) — counting starts from now", time.dimmed(), c.to_string().bold());
            }
        }
        SyncResult::Counted { counter, new } => {
            if as_json {
                print_json(&json!({"status": "ok", "counter": counter, "new": new.len(), "today": today}));
            } else if new.is_empty() {
                println!("{} no new sticks (counter {counter}), today: {today}", time.dimmed());
            } else {
                let times: Vec<String> = new.iter().map(|d| format!("~{}", hm(d))).collect();
                println!(
                    "{} {} new stick(s) at {} {} — today: {}",
                    time.dimmed(),
                    new.len().to_string().green().bold(),
                    times.join(", "),
                    "(estimated)".dimmed(),
                    today.to_string().bold()
                );
            }
        }
    }
    Ok(())
}

// MARK: - Output

fn print_json(v: &Value) {
    println!("{}", serde_json::to_string_pretty(v).unwrap());
}

fn hm(d: &DateTime<Utc>) -> String {
    d.with_timezone(&Local).format("%H:%M").to_string()
}

fn day_label(d: NaiveDate) -> String {
    d.format("%a %d %b").to_string()
}

fn ago(d: Duration) -> String {
    let m = d.num_minutes();
    match m {
        ..=0 => "just now".into(),
        1..=59 => format!("{m} min"),
        60..=1439 if m % 60 == 0 => format!("{} h", m / 60),
        60..=1439 => format!("{} h {} min", m / 60, m % 60),
        _ => format!("{} d {} h", m / 1440, m / 60 % 24),
    }
}

fn bar(value: usize, top: usize, width: usize, limit: u32) -> String {
    if top == 0 {
        return String::new();
    }
    let n = ((value as f64 / top as f64) * width as f64).round().min(width as f64) as usize;
    let filled = "█".repeat(n);
    let filled = if limit > 0 && value > limit as usize {
        filled.red()
    } else if limit > 0 && value as f64 >= limit as f64 * 0.8 {
        filled.yellow()
    } else {
        filled.green()
    };
    format!("{filled}{}", "░".repeat(width - n).dimmed())
}

fn status(s: &Store, as_json: bool) -> Result<()> {
    let now = Local::now();
    let today_date = now.date_naive();
    let today = s.on_day(today_date).len();
    let week = s.count_since(start_of_week(today_date));
    let month = s.count_since(start_of_month(today_date));
    let limit = s.limit();
    let last = s.events.last().copied();
    let tracked = s
        .events
        .first()
        .map(|f| (today_date - f.with_timezone(&Local).date_naive()).num_days() + 1)
        .unwrap_or(1)
        .clamp(1, 7);
    let avg7 = s.count_since(start_of_day(today_date - Duration::days(tracked - 1))) as f64 / tracked as f64;
    let interval = s.average_interval(1);
    let spending = month as f64 * s.stick_price();

    if as_json {
        let mut o = json!({
            "today": today, "limit": limit, "week": week, "month": month,
            "monthSpending": (spending * 100.0).round() / 100.0, "currency": s.currency(),
            "averagePerDay7": (avg7 * 10.0).round() / 10.0, "total": s.events.len(),
        });
        if let Some(l) = last {
            o["lastStick"] = json!(l.to_rfc3339_opts(chrono::SecondsFormat::Secs, true));
            o["minutesSinceLast"] = json!((Utc::now() - l).num_minutes());
        }
        if let Some(i) = interval {
            o["averageIntervalMinutesToday"] = json!(i.num_minutes());
        }
        print_json(&o);
        return Ok(());
    }
    if s.events.is_empty() {
        println!("No sticks recorded yet. Record one with `iqos_cli add` or count them from the device with `iqos_cli sync`.");
        return Ok(());
    }
    let label = |t: &str| format!("{t:<10}").dimmed();
    let mut line = format!("{}{}", label("Today"), today.to_string().bold());
    if limit > 0 {
        let note = if today > limit as usize {
            format!("over by {}", today - limit as usize).red().to_string()
        } else if today == limit as usize {
            "limit reached".yellow().to_string()
        } else {
            format!("{} left", limit as usize - today).dimmed().to_string()
        };
        line += &format!(" / {limit}  {}  {note}", bar(today, today.max(limit as usize), 20, limit));
    }
    println!("{line}");
    if let Some(l) = last {
        println!("{}{} ago  {}", label("Last"), ago(Utc::now() - l), format!("at {}", hm(&l)).dimmed());
    }
    if let Some(i) = interval {
        println!("{}{} {}", label("Interval"), ago(i), "average today".dimmed());
    }
    println!("{}{week}", label("Week"));
    println!(
        "{}{month}  {} {:.0} {}  {}",
        label("Month"),
        "·".dimmed(),
        spending,
        s.currency(),
        format!("({:.1} packs)", month as f64 / s.pack_size().max(1) as f64).dimmed()
    );
    println!("{}{avg7:.1} {}", label("Per day"), format!("average over {tracked} d").dimmed());
    Ok(())
}

fn list_day(s: &Store, day: NaiveDate, as_json: bool) -> Result<()> {
    let list = s.on_day(day);
    if as_json {
        let rows: Vec<Value> = list
            .iter()
            .map(|e| json!({"time": e.to_rfc3339_opts(chrono::SecondsFormat::Secs, true), "source": if s.is_auto(e) { "device" } else { "manual" }}))
            .collect();
        print_json(&Value::Array(rows));
        return Ok(());
    }
    println!("{}  {}", day_label(day).bold(), format!("{} stick{}", list.len(), if list.len() == 1 { "" } else { "s" }).dimmed());
    let any_auto = list.iter().any(|e| s.is_auto(e));
    for (i, e) in list.iter().enumerate() {
        let gap = if i > 0 { format!("  +{}", ago(*e - list[i - 1])).dimmed().to_string() } else { String::new() };
        let (time, src) = if s.is_auto(e) {
            (format!("~{}", hm(e)), "device".dimmed().to_string())
        } else {
            (format!(" {}", hm(e)), "manual".to_string())
        };
        println!("  {time}  {src}{gap}");
    }
    if any_auto {
        println!("{}", "~ device-counted: the device doesn't record times, so these are estimates".dimmed());
    }
    Ok(())
}

fn history(s: &Store, days: u32, as_json: bool) -> Result<()> {
    let today = Local::now().date_naive();
    let rows: Vec<(NaiveDate, usize)> = (0..days as i64)
        .rev()
        .map(|off| {
            let d = today - Duration::days(off);
            (d, s.on_day(d).len())
        })
        .collect();
    if as_json {
        print_json(&Value::Array(rows.iter().map(|(d, n)| json!({"date": d.to_string(), "count": n})).collect()));
        return Ok(());
    }
    let limit = s.limit();
    let top = rows.iter().map(|r| r.1).max().unwrap_or(0).max(limit as usize).max(1);
    for (d, n) in &rows {
        println!("{}  {n:>3}  {}", day_label(*d).dimmed(), bar(*n, top, 30, limit));
    }
    if limit > 0 {
        println!("{}", format!("limit {limit} per day").dimmed());
    }
    Ok(())
}

fn export(s: &Store, as_json: bool) -> Result<()> {
    let src = |e: &DateTime<Utc>| if s.is_auto(e) { "device" } else { "manual" };
    if as_json {
        let rows: Vec<Value> =
            s.events.iter().map(|e| json!({"time": e.to_rfc3339_opts(chrono::SecondsFormat::Secs, true), "source": src(e)})).collect();
        print_json(&Value::Array(rows));
    } else {
        println!("timestamp,source");
        for e in &s.events {
            println!("{},{}", e.to_rfc3339_opts(chrono::SecondsFormat::Secs, true), src(e));
        }
    }
    Ok(())
}

fn print_reading(r: &device::Reading, as_json: bool) {
    if as_json {
        let mut o = json!({
            "name": r.name, "link": r.link.name(), "date": r.date.to_rfc3339_opts(chrono::SecondsFormat::Secs, true),
            "counters": r.counters, "holderDocked": r.stick_counter().is_some(),
        });
        if let Some((_, v)) = r.stick_counter() {
            o["stickCounter"] = json!(v);
        }
        if let Some(b) = r.battery {
            o["battery"] = json!(b);
        }
        let x = &r.extras;
        o["holderSerial"] = json!(x.holder_serial);
        o["caseSerial"] = json!(x.case_serial);

        print_json(&o);
        return;
    }
    println!("{}  {}", r.name.bold(), format!("via {}", r.link.name()).dimmed());
    match r.stick_counter() {
        Some((k, v)) => println!("Stick counter  {}  {}", v.to_string().bold(), format!("({k}, lifetime sticks on this holder)").dimmed()),
        None => println!("{}", "Holder is not in the case — the stick counter lives in the holder. Dock it and retry.".yellow()),
    }
    let x = &r.extras;
    let tail = |s: &Option<String>| s.as_deref().map(|v| format!("…{}", &v[v.len().saturating_sub(4)..]));
    if let Some(b) = r.battery {
        println!("Battery        {b}%");
    }
    if let Some(h) = tail(&x.holder_serial) {
        println!("{}", format!("Holder         {h}  (counts are kept per holder)").dimmed());
    }
    let all: Vec<String> = r.counters.iter().map(|(k, v)| format!("{k}={v}")).collect();
    println!("{}", format!("Counters       {}", all.join(" ")).dimmed());
}

fn config(path: &std::path::Path, key: Option<String>, value: Option<String>, as_json: bool) -> Result<()> {
    let mut s = Store::load(path)?;
    match (key.as_deref(), value) {
        (None, _) => {
            if as_json {
                print_json(&json!({"limit": s.limit(), "packPrice": s.pack_price(), "packSize": s.pack_size(), "currency": s.currency(), "data": path}));
            } else {
                println!("limit       {}", if s.limit() == 0 { "none".to_string() } else { s.limit().to_string() });
                println!("pack-price  {} {}", s.pack_price(), s.currency());
                println!("pack-size   {}", s.pack_size());
                println!("currency    {}", s.currency());
                println!("{}", format!("data        {}", path.display()).dimmed());
            }
            return Ok(());
        }
        (Some(k), None) => bail!("missing value for '{k}'"),
        (Some("limit"), Some(v)) => s.set("dailyLimit", json!(v.parse::<u32>().context("limit must be a whole number (0 = none)")?)),
        (Some("pack-price"), Some(v)) => s.set("packPrice", json!(v.replace(',', ".").parse::<f64>().context("pack-price must be a number")?)),
        (Some("pack-size"), Some(v)) => s.set("sticksPerPack", json!(v.parse::<u32>().ok().filter(|n| *n > 0).context("pack-size must be 1 or more")?)),
        (Some("currency"), Some(v)) => s.set("currency", json!(v)),
        (Some(k), Some(_)) => bail!("unknown setting '{k}' (limit, pack-price, pack-size, currency)"),
    }
    if mac_app::is_running() && path == store::default_path().as_path() {
        eprintln!("{}", "note: StickTracker.app is running and may overwrite settings; change them in the app instead.".yellow());
    }
    s.save()?;
    println!("Saved.");
    Ok(())
}

// MARK: - Input

fn parse_time(s: &str) -> Result<DateTime<Utc>> {
    if let Ok(d) = DateTime::parse_from_rfc3339(s) {
        return Ok(d.with_timezone(&Utc));
    }
    let t = NaiveTime::parse_from_str(s, "%H:%M").with_context(|| format!("cannot read time '{s}'; use HH:MM or ISO 8601"))?;
    Local
        .from_local_datetime(&Local::now().date_naive().and_time(t))
        .earliest()
        .map(|d| d.with_timezone(&Utc))
        .context("that time does not exist today")
}

fn parse_day(s: &str) -> Result<NaiveDate> {
    let today = Local::now().date_naive();
    match s {
        "today" => Ok(today),
        "yesterday" => Ok(today - Duration::days(1)),
        _ => NaiveDate::parse_from_str(s, "%Y-%m-%d").with_context(|| format!("cannot read date '{s}'; use YYYY-MM-DD")),
    }
}

// MARK: - StickTracker.app (macOS)

/// While the menu-bar app runs it owns the data file, so edits go through its `sticktracker://` links.
mod mac_app {
    use anyhow::Result;

    #[cfg(target_os = "macos")]
    pub fn is_running() -> bool {
        std::process::Command::new("pgrep")
            .args(["-x", "StickTracker"])
            .output()
            .map(|o| o.status.success())
            .unwrap_or(false)
    }

    #[cfg(not(target_os = "macos"))]
    pub fn is_running() -> bool {
        false
    }

    pub fn open(url: &str) -> Result<()> {
        let ok = std::process::Command::new("open").arg("-g").arg(url).status()?.success();
        anyhow::ensure!(ok, "could not reach StickTracker.app");
        std::thread::sleep(std::time::Duration::from_millis(800)); // let the app save
        Ok(())
    }
}
