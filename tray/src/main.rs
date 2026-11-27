//! StickTracker for Windows — a system-tray stick counter for IQOS ILUMA.
//!
//! The tray icon shows today's count, colored by the daily limit. The menu shows today's
//! stats and lets you log or undo a stick, sync the device and change settings. While the
//! charger case is on USB it is read every 2 minutes. It shares the data file with `iqos_cli`.

#![cfg_attr(windows, windows_subsystem = "windows")]

mod dashboard;
mod icon;

use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use chrono::{Local, Utc};
use serde_json::json;
use tao::event::{Event, StartCause};
use tao::event_loop::{ControlFlow, EventLoopBuilder, EventLoopProxy};
use tray_icon::menu::{CheckMenuItem, Menu, MenuEvent, MenuItem, PredefinedMenuItem, Submenu};
use tray_icon::{TrayIcon, TrayIconBuilder};

use iqos_cli::device::{self, Transport};
use iqos_cli::store::{self, start_of_month, start_of_week, Store, SyncResult};

const USB_POLL: Duration = Duration::from_secs(120);
const LIMITS: [u32; 11] = [0, 5, 8, 10, 12, 15, 18, 20, 25, 30, 40];

enum UserEvent {
    Menu(MenuEvent),
    /// A sync finished: (message for the status line, today's count before, whether it was manual).
    Synced(Result<String, String>, usize, bool),
}

struct App {
    path: PathBuf,
    proxy: EventLoopProxy<UserEvent>,
    busy: Arc<AtomicBool>,
    tray: Option<TrayIcon>,
    today: MenuItem,
    last: MenuItem,
    week: MenuItem,
    device: MenuItem,
    log: MenuItem,
    undo: MenuItem,
    sync_usb: MenuItem,
    sync_ble: MenuItem,
    dashboard: MenuItem,
    limits: Vec<(u32, CheckMenuItem)>,
    pack_price: MenuItem,
    pack_size: MenuItem,
    currency: MenuItem,
    notify: CheckMenuItem,
    autostart: CheckMenuItem,
    open_data: MenuItem,
    quit: MenuItem,
    status: String,
    menu: Menu,
}

fn load(path: &std::path::Path) -> Store {
    Store::load(path).unwrap_or_else(|_| Store::load(&std::env::temp_dir().join("iqos_tray_empty.json")).unwrap())
}

fn ago(minutes: i64) -> String {
    match minutes {
        ..=0 => "just now".into(),
        1..=59 => format!("{minutes} min ago"),
        60..=1439 => format!("{} h {} min ago", minutes / 60, minutes % 60),
        _ => format!("{} d ago", minutes / 1440),
    }
}

fn autolaunch() -> Option<auto_launch::AutoLaunch> {
    let exe = std::env::current_exe().ok()?;
    auto_launch::AutoLaunchBuilder::new()
        .set_app_name("StickTracker")
        .set_app_path(exe.to_str()?)
        .build()
        .ok()
}

fn notify(title: &str, body: &str) {
    let _ = notify_rust::Notification::new().summary(title).body(body).appname("StickTracker").show();
}

/// Warn once when today's count crosses "2 left", the limit, or goes over it.
fn limit_notification(s: &Store, before: usize, after: usize) {
    let limit = s.limit() as usize;
    let enabled = s_bool(s, "notifyLimit", true);
    if !enabled || limit == 0 || after <= before {
        return;
    }
    if before <= limit && after > limit {
        notify("Limit exceeded", &format!("Already {after} of {limit} today. Maybe take a break?"));
    } else if before < limit && after >= limit {
        notify("Daily limit reached", &format!("{after} of {limit} sticks."));
    } else if limit > 3 && before < limit - 2 && after >= limit - 2 {
        notify("Almost at your limit", &format!("{} of {limit} left for today.", limit - after));
    }
}

/// Warns about a low case or holder battery, at most every 6 hours.
fn low_battery_notification(s: &Store, battery: Option<u8>) {
    static LAST: std::sync::Mutex<Option<Instant>> = std::sync::Mutex::new(None);
    if !s_bool(s, "notifyBattery", true) {
        return;
    }
    let threshold = s.setting("batteryThreshold").and_then(serde_json::Value::as_u64).unwrap_or(20) as u8;
    let Some(level) = battery.filter(|b| *b <= threshold) else { return };
    let mut last = LAST.lock().unwrap();
    if last.is_some_and(|t| t.elapsed() < Duration::from_secs(6 * 3600)) {
        return;
    }
    *last = Some(Instant::now());
    notify("IQOS battery low", &format!("{level}% left. Put the case on charge."));
}

fn s_bool(s: &Store, key: &str, default: bool) -> bool {
    s.setting(key).and_then(serde_json::Value::as_bool).unwrap_or(default)
}

impl App {
    fn new(path: PathBuf, proxy: EventLoopProxy<UserEvent>) -> App {
        let info = |t: &str| MenuItem::new(t, false, None);
        let item = |t: &str| MenuItem::new(t, true, None);
        let s = load(&path);
        let limits: Vec<(u32, CheckMenuItem)> = LIMITS
            .iter()
            .map(|&l| (l, CheckMenuItem::new(if l == 0 { "No limit".to_string() } else { l.to_string() }, true, s.limit() == l, None)))
            .collect();
        let app = App {
            path,
            proxy,
            busy: Arc::new(AtomicBool::new(false)),
            tray: None,
            today: info("Today"),
            last: info("Last"),
            week: info("Week"),
            device: info("Device: —"),
            log: item("Log a stick"),
            undo: item("Undo last stick"),
            sync_usb: item("Sync now (USB)"),
            sync_ble: item("Sync via Bluetooth"),
            dashboard: item("Open statistics…"),
            limits,
            pack_price: item("Pack price…"),
            pack_size: item("Sticks per pack…"),
            currency: item("Currency…"),
            notify: CheckMenuItem::new("Limit notifications", true, s_bool(&s, "notifyLimit", true), None),
            autostart: CheckMenuItem::new(
                "Start with the system",
                true,
                autolaunch().and_then(|a| a.is_enabled().ok()).unwrap_or(false),
                None,
            ),
            open_data: item("Open data folder"),
            quit: item("Quit"),
            status: String::new(),
            menu: Menu::new(),
        };
        let limit_menu = Submenu::new("Daily limit", true);
        for (_, c) in &app.limits {
            let _ = limit_menu.append(c);
        }
        let settings = Submenu::new("Settings", true);
        let _ = settings.append_items(&[
            &limit_menu,
            &app.pack_price,
            &app.pack_size,
            &app.currency,
            &PredefinedMenuItem::separator(),
            &app.notify,
            &app.autostart,
            &PredefinedMenuItem::separator(),
            &app.open_data,
        ]);
        let _ = app.menu.append_items(&[
            &app.today,
            &app.last,
            &app.week,
            &PredefinedMenuItem::separator(),
            &app.log,
            &app.undo,
            &PredefinedMenuItem::separator(),
            &app.device,
            &app.sync_usb,
            &app.sync_ble,
            &PredefinedMenuItem::separator(),
            &app.dashboard,
            &settings,
            &PredefinedMenuItem::separator(),
            &app.quit,
        ]);
        app
    }

    fn create_tray(&mut self) {
        let tray = TrayIconBuilder::new()
            .with_menu(Box::new(self.menu.clone()))
            .with_menu_on_left_click(true)
            .with_tooltip("StickTracker")
            .with_icon(icon::render(0, icon::Tone::Idle))
            .build();
        match tray {
            Ok(t) => self.tray = Some(t),
            Err(e) => {
                eprintln!("cannot create the tray icon: {e}");
                std::process::exit(1);
            }
        }
        self.refresh();
    }

    /// Re-reads the data file and updates the icon, tooltip and menu texts.
    fn refresh(&mut self) {
        let s = load(&self.path);
        let now = Local::now();
        let today = s.on_day(now.date_naive()).len();
        let limit = s.limit() as usize;
        let tone = if limit == 0 {
            if today == 0 { icon::Tone::Idle } else { icon::Tone::Ok }
        } else if today > limit {
            icon::Tone::Over
        } else if today * 10 >= limit * 8 {
            icon::Tone::Near
        } else if today == 0 {
            icon::Tone::Idle
        } else {
            icon::Tone::Ok
        };
        let since = s.events.last().map(|l| (Utc::now() - *l).num_minutes());
        let today_text = if limit > 0 {
            let note = if today > limit {
                format!("over by {}", today - limit)
            } else {
                format!("{} left", limit - today)
            };
            format!("Today: {today} / {limit}  ·  {note}")
        } else {
            format!("Today: {today}")
        };
        self.today.set_text(&today_text);
        self.last.set_text(match since {
            Some(m) => format!("Last stick: {}", ago(m)),
            None => "No sticks yet".to_string(),
        });
        let week = s.count_since(start_of_week(now.date_naive()));
        let month = s.count_since(start_of_month(now.date_naive()));
        self.week.set_text(format!(
            "Week {week}  ·  Month {month}  ·  {:.0} {}",
            month as f64 * s.stick_price(),
            s.currency()
        ));
        let usb = device::usb_present();
        let busy = self.busy.load(Ordering::Relaxed);
        self.device.set_text(if busy {
            "Device: reading…".to_string()
        } else if !self.status.is_empty() {
            format!("Device: {}", self.status)
        } else if usb {
            "Device: connected over USB".to_string()
        } else {
            "Device: not connected".to_string()
        });
        self.sync_usb.set_enabled(usb && !busy);
        self.sync_ble.set_enabled(!busy);
        self.undo.set_enabled(!s.events.is_empty());
        for (l, c) in &self.limits {
            c.set_checked(*l as usize == limit);
        }
        if let Some(t) = &self.tray {
            let _ = t.set_icon(Some(icon::render(today, tone)));
            let tip = match since {
                Some(m) => format!("StickTracker — {today_text}\nLast stick: {}", ago(m)),
                None => format!("StickTracker — {today_text}"),
            };
            let _ = t.set_tooltip(Some(tip));
        }
    }

    fn edit(&mut self, f: impl FnOnce(&mut Store)) {
        let mut s = load(&self.path);
        f(&mut s);
        if let Err(e) = s.save() {
            notify("StickTracker", &format!("Could not save: {e:#}"));
        }
        self.refresh();
    }

    /// Reads the device in the background and records new sticks.
    fn sync(&mut self, via: Transport, manual: bool) {
        if self.busy.swap(true, Ordering::SeqCst) {
            return;
        }
        let path = self.path.clone();
        let proxy = self.proxy.clone();
        let busy = self.busy.clone();
        let before = load(&path).on_day(Local::now().date_naive()).len();
        std::thread::spawn(move || {
            let result = (|| -> anyhow::Result<String> {
                let r = device::read(via, Duration::from_secs(20), false)?;
                let mut s = Store::load(&path)?;
                let res = s.apply(&r);
                s.save()?;
                let at = Local::now().format("%H:%M");
                low_battery_notification(&s, r.battery);
                let batt = r.battery.map(|b| format!(" · battery {b}%")).unwrap_or_default();
                let msg = match res {
                    SyncResult::HolderMissing => format!("holder not in the case ({at})"),
                    SyncResult::Baseline(_) => format!("counter remembered ({at})"),
                    SyncResult::NewHolder(_) => format!("new holder detected ({at})"),
                    SyncResult::Counted { new, .. } if new.is_empty() => format!("synced {at}"),
                    SyncResult::Counted { new, .. } => format!("+{} stick(s) at {at}", new.len()),
                };
                Ok(msg + &batt)
            })()
            .map_err(|e| format!("{e:#}"));
            busy.store(false, Ordering::SeqCst);
            let _ = proxy.send_event(UserEvent::Synced(result, before, manual));
        });
        self.refresh();
    }

    fn ask(&self, title: &str, current: String) -> Option<String> {
        tinyfiledialogs::input_box("StickTracker", title, &current).map(|v| v.trim().to_string()).filter(|v| !v.is_empty())
    }

    fn on_menu(&mut self, e: &MenuEvent) -> bool {
        let id = e.id();
        if id == self.quit.id() {
            return false;
        } else if id == self.log.id() {
            let before = load(&self.path).on_day(Local::now().date_naive()).len();
            self.edit(|s| s.add(Utc::now()));
            let s = load(&self.path);
            limit_notification(&s, before, s.on_day(Local::now().date_naive()).len());
        } else if id == self.undo.id() {
            self.edit(|s| {
                s.undo();
            });
        } else if id == self.sync_usb.id() {
            self.sync(Transport::Usb, true);
        } else if id == self.sync_ble.id() {
            self.sync(Transport::Ble, true);
        } else if id == self.dashboard.id() {
            let s = load(&self.path);
            let file = self.path.with_file_name("statistics.html");
            if std::fs::write(&file, dashboard::html(&s)).is_ok() {
                let _ = opener::open(&file);
            }
        } else if id == self.pack_price.id() {
            let s = load(&self.path);
            if let Some(v) = self.ask("Pack price", s.pack_price().to_string()) {
                match v.replace(',', ".").parse::<f64>() {
                    Ok(p) if p >= 0.0 => self.edit(|s| s.set("packPrice", json!(p))),
                    _ => notify("StickTracker", "The pack price must be a number."),
                }
            }
        } else if id == self.pack_size.id() {
            let s = load(&self.path);
            if let Some(v) = self.ask("Sticks per pack", s.pack_size().to_string()) {
                match v.parse::<u32>() {
                    Ok(n) if n > 0 => self.edit(|s| s.set("sticksPerPack", json!(n))),
                    _ => notify("StickTracker", "Sticks per pack must be a whole number."),
                }
            }
        } else if id == self.currency.id() {
            let s = load(&self.path);
            if let Some(v) = self.ask("Currency symbol", s.currency()) {
                self.edit(|s| s.set("currency", json!(v)));
            }
        } else if id == self.notify.id() {
            let on = self.notify.is_checked();
            self.edit(|s| s.set("notifyLimit", json!(on)));
        } else if id == self.autostart.id() {
            let want = self.autostart.is_checked();
            if let Some(a) = autolaunch() {
                let ok = if want { a.enable() } else { a.disable() };
                if ok.is_err() {
                    self.autostart.set_checked(!want);
                }
            }
        } else if id == self.open_data.id() {
            if let Some(dir) = self.path.parent() {
                let _ = std::fs::create_dir_all(dir);
                let _ = opener::open(dir);
            }
        } else if let Some((l, _)) = self.limits.iter().find(|(_, c)| c.id() == id) {
            let l = *l;
            self.edit(|s| s.set("dailyLimit", json!(l)));
        }
        true
    }
}

fn main() {
    let path = std::env::var_os("IQOS_CLI_DATA").map(PathBuf::from).unwrap_or_else(store::default_path);
    // `iqos_tray --dashboard out.html` writes the statistics page and exits (handy for testing).
    let args: Vec<String> = std::env::args().collect();
    if let Some(i) = args.iter().position(|a| a == "--dashboard") {
        let out = args.get(i + 1).map(PathBuf::from).unwrap_or_else(|| PathBuf::from("statistics.html"));
        std::fs::write(&out, dashboard::html(&load(&path))).expect("write the page");
        return;
    }
    let event_loop = EventLoopBuilder::<UserEvent>::with_user_event().build();
    let proxy = event_loop.create_proxy();
    let menu_proxy = proxy.clone();
    MenuEvent::set_event_handler(Some(move |e| {
        let _ = menu_proxy.send_event(UserEvent::Menu(e));
    }));

    let mut app = App::new(path, proxy);
    let mut next_poll = Instant::now() + Duration::from_secs(5);
    let mut next_refresh = Instant::now() + Duration::from_secs(30);

    event_loop.run(move |event, _, control_flow| {
        *control_flow = ControlFlow::WaitUntil(next_poll.min(next_refresh));
        match event {
            Event::NewEvents(StartCause::Init) => app.create_tray(),
            Event::NewEvents(StartCause::ResumeTimeReached { .. }) => {
                let now = Instant::now();
                if now >= next_poll {
                    next_poll = now + USB_POLL;
                    if device::usb_present() {
                        app.sync(Transport::Usb, false);
                    }
                }
                if now >= next_refresh {
                    next_refresh = now + Duration::from_secs(30);
                    app.refresh();
                }
                *control_flow = ControlFlow::WaitUntil(next_poll.min(next_refresh));
            }
            Event::UserEvent(UserEvent::Menu(e)) => {
                if !app.on_menu(&e) {
                    app.tray.take();
                    *control_flow = ControlFlow::Exit;
                }
            }
            Event::UserEvent(UserEvent::Synced(result, before, manual)) => {
                match result {
                    Ok(msg) => {
                        app.status = msg;
                        let s = load(&app.path);
                        limit_notification(&s, before, s.on_day(Local::now().date_naive()).len());
                    }
                    Err(e) => {
                        app.status = "last read failed".into();
                        if manual {
                            notify("StickTracker: device not read", &e);
                        }
                    }
                }
                app.refresh();
            }
            _ => {}
        }
    });
}
