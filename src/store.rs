//! The stick log. Same JSON format as StickTracker.app's `data.json`; unknown fields are preserved.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use anyhow::{Context, Result};
use chrono::{DateTime, Datelike, Duration, Local, NaiveDate, SecondsFormat, TimeZone, Timelike, Utc};
use serde_json::{json, Map, Value};

use crate::device::Reading;

/// Default location: shared with StickTracker.app on macOS, per-user data dir elsewhere.
pub fn default_path() -> PathBuf {
    if cfg!(target_os = "macos") {
        dirs::home_dir().unwrap_or_default().join("Library/Application Support/StickTracker/data.json")
    } else {
        dirs::data_dir().unwrap_or_else(|| PathBuf::from(".")).join("iqos_cli").join("data.json")
    }
}

pub struct Store {
    path: PathBuf,
    root: Map<String, Value>,
    pub events: Vec<DateTime<Utc>>,
    pub auto: Vec<DateTime<Utc>>,
}

fn parse_dates(v: Option<&Value>) -> Vec<DateTime<Utc>> {
    v.and_then(Value::as_array)
        .map(|a| {
            a.iter()
                .filter_map(Value::as_str)
                .filter_map(|s| DateTime::parse_from_rfc3339(s).ok())
                .map(|d| d.with_timezone(&Utc))
                .collect()
        })
        .unwrap_or_default()
}

fn stamp(d: &DateTime<Utc>) -> Value {
    Value::String(d.to_rfc3339_opts(SecondsFormat::Secs, true))
}

impl Store {
    pub fn load(path: &Path) -> Result<Store> {
        let root = match std::fs::read(path) {
            Ok(data) => serde_json::from_slice::<Value>(&data)
                .with_context(|| format!("{} is not valid JSON", path.display()))?
                .as_object()
                .cloned()
                .unwrap_or_default(),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Map::new(),
            Err(e) => return Err(e).with_context(|| format!("cannot read {}", path.display())),
        };
        let mut events = parse_dates(root.get("events"));
        events.sort();
        let auto = parse_dates(root.get("autoEvents"));
        Ok(Store { path: path.to_path_buf(), root, events, auto })
    }

    pub fn save(&mut self) -> Result<()> {
        self.events.sort();
        self.root.insert("events".into(), Value::Array(self.events.iter().map(stamp).collect()));
        self.root.insert("autoEvents".into(), Value::Array(self.auto.iter().map(stamp).collect()));
        if let Some(dir) = self.path.parent() {
            std::fs::create_dir_all(dir)?;
        }
        let tmp = self.path.with_extension("json.tmp");
        std::fs::write(&tmp, serde_json::to_vec_pretty(&Value::Object(self.root.clone()))?)?;
        std::fs::rename(&tmp, &self.path).with_context(|| format!("cannot write {}", self.path.display()))
    }

    // MARK: settings

    fn settings(&self) -> Option<&Map<String, Value>> {
        self.root.get("settings").and_then(Value::as_object)
    }

    fn settings_mut(&mut self) -> &mut Map<String, Value> {
        let s = self.root.entry("settings").or_insert_with(|| json!({}));
        if !s.is_object() {
            *s = json!({});
        }
        s.as_object_mut().unwrap()
    }

    pub fn limit(&self) -> u32 {
        self.settings().and_then(|s| s.get("dailyLimit")).and_then(Value::as_u64).unwrap_or(0) as u32
    }
    pub fn pack_price(&self) -> f64 {
        self.settings().and_then(|s| s.get("packPrice")).and_then(Value::as_f64).unwrap_or(0.0)
    }
    pub fn pack_size(&self) -> u32 {
        self.settings().and_then(|s| s.get("sticksPerPack")).and_then(Value::as_u64).unwrap_or(20) as u32
    }
    pub fn currency(&self) -> String {
        self.settings().and_then(|s| s.get("currency")).and_then(Value::as_str).unwrap_or("₴").to_string()
    }
    pub fn setting(&self, key: &str) -> Option<&Value> {
        self.settings().and_then(|s| s.get(key))
    }
    pub fn set(&mut self, key: &str, value: Value) {
        self.settings_mut().insert(key.to_string(), value);
    }
    pub fn stick_price(&self) -> f64 {
        if self.pack_size() > 0 {
            self.pack_price() / self.pack_size() as f64
        } else {
            0.0
        }
    }

    // MARK: queries (local time)

    pub fn on_day(&self, day: NaiveDate) -> Vec<DateTime<Utc>> {
        self.events.iter().filter(|e| e.with_timezone(&Local).date_naive() == day).copied().collect()
    }

    pub fn count_since(&self, start: DateTime<Local>) -> usize {
        self.events.iter().filter(|e| e.with_timezone(&Local) >= start).count()
    }

    pub fn is_auto(&self, d: &DateTime<Utc>) -> bool {
        self.auto.contains(d)
    }

    /// Average gap between neighbouring sticks of the same day over the last `days` days.
    pub fn average_interval(&self, days: i64) -> Option<Duration> {
        let start = start_of_day(Local::now().date_naive() - Duration::days(days - 1));
        let recent: Vec<_> = self.events.iter().filter(|e| e.with_timezone(&Local) >= start).collect();
        let gaps: Vec<i64> = recent
            .windows(2)
            .filter(|w| w[0].with_timezone(&Local).date_naive() == w[1].with_timezone(&Local).date_naive())
            .map(|w| (*w[1] - *w[0]).num_seconds())
            .collect();
        (!gaps.is_empty()).then(|| Duration::seconds(gaps.iter().sum::<i64>() / gaps.len() as i64))
    }

    // MARK: edits

    pub fn add(&mut self, at: DateTime<Utc>) {
        self.events.push(at);
        self.events.sort();
    }

    pub fn undo(&mut self) -> Option<DateTime<Utc>> {
        let last = self.events.pop()?;
        self.auto.retain(|d| *d != last);
        Some(last)
    }

    // MARK: device sync

    /// Counter used to count sticks: the manual choice, or the holder's 0x8E counter.
    fn counter_tag(&self, r: &Reading) -> Option<String> {
        if let Some(t) = self.settings().and_then(|s| s.get("counterTag")).and_then(Value::as_str) {
            if !t.is_empty() {
                return Some(t.to_string());
            }
        }
        r.stick_counter().map(|(k, _)| k.to_string())
    }

    /// Converts the counter increase since the previous reading into sticks. Returns the new ones.
    pub fn apply(&mut self, r: &Reading) -> SyncResult {
        let mut last_counters: BTreeMap<String, u64> = self
            .root
            .get("lastCounters")
            .and_then(|v| serde_json::from_value(v.clone()).ok())
            .unwrap_or_default();
        let previous = last_counters.clone();
        for (k, v) in &r.counters {
            last_counters.insert(k.clone(), *v as u64);
        }
        self.root.insert("lastCounters".into(), json!(last_counters));

        let Some(tag) = self.counter_tag(r).filter(|t| r.counters.contains_key(t)) else {
            return SyncResult::HolderMissing;
        };
        let total = r.counters[&tag] as i64;
        let legacy_date = self
            .root
            .get("lastCounterDate")
            .and_then(Value::as_str)
            .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
            .map(|d| d.with_timezone(&Utc));
        let legacy_tag = self.root.get("lastCounterTag").and_then(Value::as_str).map(str::to_string);
        let legacy_total = self.root.get("lastPuffTotal").and_then(Value::as_i64);

        // Each holder keeps its own lifetime counter, so the baseline is tracked per holder serial.
        let mut holders = self.root.get("holders").and_then(Value::as_object).cloned().unwrap_or_default();
        let mut new_holder = false;
        let (last_total, previous_date) = match r.extras.holder_serial.as_deref() {
            Some(serial) => match holders.get(serial) {
                Some(h) if h.get("tag").and_then(Value::as_str) == Some(tag.as_str()) => (
                    h.get("total").and_then(Value::as_i64),
                    h.get("date")
                        .and_then(Value::as_str)
                        .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
                        .map(|d| d.with_timezone(&Utc)),
                ),
                Some(_) => (None, None),
                // First reading with a serial: the existing single-counter state belongs to this holder.
                None if holders.is_empty() && legacy_tag.as_deref() == Some(tag.as_str()) => (legacy_total, legacy_date),
                None => {
                    new_holder = true;
                    (None, None)
                }
            },
            None if legacy_tag.as_deref() == Some(tag.as_str()) => (legacy_total, legacy_date),
            // The counter changed (manual choice): start from its value at the previous reading, if known.
            None => (previous.get(&tag).map(|v| *v as i64), legacy_date),
        };
        if let Some(serial) = &r.extras.holder_serial {
            holders.insert(serial.clone(), json!({"tag": tag, "total": total, "date": stamp(&r.date)}));
            self.root.insert("holders".into(), Value::Object(holders));
        }
        self.root.insert("lastCounterDate".into(), stamp(&r.date));
        self.root.insert("lastCounterTag".into(), json!(tag));
        self.root.insert("lastPuffTotal".into(), json!(total));
        self.root.insert("pendingPuffs".into(), json!(0));

        if new_holder {
            return SyncResult::NewHolder(total as u32);
        }
        let Some(last) = last_total.filter(|l| total >= *l) else {
            return SyncResult::Baseline(total as u32);
        };
        let per = self.settings().and_then(|s| s.get("unitsPerStick")).and_then(Value::as_i64).unwrap_or(1).max(1);
        let new = ((total - last) / per) as usize;
        let stamps = self.stamps(new, previous_date, r.date);
        for d in &stamps {
            self.events.push(*d);
            self.auto.push(*d);
        }
        self.events.sort();
        SyncResult::Counted { counter: total as u32, new: stamps }
    }

    /// When `count` sticks between two readings were most likely smoked.
    /// Up to 3 h: evenly. Longer: following the usual hourly pattern of the last 30 days.
    /// Without history or a start: at the reading time.
    pub fn stamps(&self, count: usize, start: Option<DateTime<Utc>>, end: DateTime<Utc>) -> Vec<DateTime<Utc>> {
        if count == 0 {
            return vec![];
        }
        let at_end: Vec<_> = (0..count).map(|i| end + Duration::seconds(i as i64 - count as i64 + 1)).collect();
        let Some(start) = start.filter(|s| *s < end) else { return at_end };
        let gap = (end - start).num_seconds() as f64;
        if gap <= 3.0 * 3600.0 {
            return (0..count)
                .map(|i| start + Duration::milliseconds((gap * 1000.0 * (i as f64 + 0.5) / count as f64) as i64))
                .collect();
        }
        let mut profile = [0f64; 24];
        let from = start - Duration::days(30);
        for e in self.events.iter().filter(|e| **e >= from && **e < start) {
            profile[e.with_timezone(&Local).hour() as usize] += 1.0;
        }
        let total: f64 = profile.iter().sum();
        if total == 0.0 {
            return at_end;
        }
        let floor = total / 24.0 * 0.03;
        let minutes = (gap / 60.0) as i64;
        let mut cumulative = Vec::with_capacity(minutes as usize);
        let mut acc = 0.0;
        for m in 0..minutes {
            let h = (start + Duration::minutes(m)).with_timezone(&Local).hour() as usize;
            acc += profile[h] + floor;
            cumulative.push(acc);
        }
        let mut out: Vec<DateTime<Utc>> = Vec::with_capacity(count);
        let mut m = 0usize;
        for i in 0..count {
            let target = acc * (i as f64 + 0.5) / count as f64;
            while m + 1 < cumulative.len() && cumulative[m] < target {
                m += 1;
            }
            let mut d = start + Duration::minutes(m as i64) + Duration::seconds(30);
            if let Some(prev) = out.last() {
                d = d.max(*prev + Duration::minutes(1));
            }
            out.push(d.min(end));
        }
        out
    }
}

pub enum SyncResult {
    /// The holder is not docked — its counter is unavailable, nothing counted.
    HolderMissing,
    /// First reading of this counter — remembered as the starting point.
    Baseline(u32),
    /// A holder seen for the first time — its counter is remembered as the starting point.
    NewHolder(u32),
    Counted { counter: u32, new: Vec<DateTime<Utc>> },
}

pub fn start_of_day(d: NaiveDate) -> DateTime<Local> {
    Local
        .from_local_datetime(&d.and_hms_opt(0, 0, 0).unwrap())
        .earliest()
        .unwrap_or_else(|| Local.from_utc_datetime(&d.and_hms_opt(0, 0, 0).unwrap()))
}

pub fn start_of_week(d: NaiveDate) -> DateTime<Local> {
    start_of_day(d - Duration::days(d.weekday().num_days_from_monday() as i64))
}

pub fn start_of_month(d: NaiveDate) -> DateTime<Local> {
    start_of_day(d.with_day(1).unwrap())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::device::Link;

    fn temp() -> PathBuf {
        std::env::temp_dir().join(format!("iqos_cli_test_{}.json", std::process::id() as u128 * 1000 + rand_suffix()))
    }
    fn rand_suffix() -> u128 {
        std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos() % 1000
    }
    fn reading(v: Option<u32>, at: DateTime<Utc>) -> Reading {
        let mut c = BTreeMap::from([("C0-1E".to_string(), 3500u32)]);
        if let Some(v) = v {
            c.insert("C9-8E".into(), v);
        }
        Reading { name: "test".into(), link: Link::Usb, battery: None, counters: c, extras: Default::default(), date: at }
    }

    #[test]
    fn counting_and_spreading() {
        let mut s = Store::load(&temp()).unwrap();
        let t0 = DateTime::from_timestamp(Utc::now().timestamp() - 3600, 0).unwrap();
        assert!(matches!(s.apply(&reading(Some(100), t0)), SyncResult::Baseline(100)));
        match s.apply(&reading(Some(102), t0 + Duration::minutes(20))) {
            SyncResult::Counted { new, .. } => {
                let offs: Vec<i64> = new.iter().map(|d| (*d - t0).num_seconds()).collect();
                assert_eq!(offs, vec![300, 900]);
            }
            _ => panic!("expected sticks"),
        }
        assert!(matches!(s.apply(&reading(None, t0 + Duration::minutes(25))), SyncResult::HolderMissing));
        assert!(matches!(s.apply(&reading(Some(103), t0 + Duration::minutes(30))), SyncResult::Counted { .. }));
        assert_eq!(s.events.len(), 3);
        let last = *s.events.last().unwrap();
        assert_eq!(s.undo(), Some(last));
        assert_eq!(s.events.len(), 2);
    }

    #[test]
    fn counts_each_holder_separately() {
        let mut s = Store::load(&temp()).unwrap();
        let t0 = DateTime::from_timestamp(Utc::now().timestamp() - 7200, 0).unwrap();
        let with = |v: u32, serial: &str, t: DateTime<Utc>| {
            let mut r = reading(Some(v), t);
            r.extras.holder_serial = Some(serial.to_string());
            r
        };
        // Legacy single-counter state is adopted by the first holder that reports a serial.
        assert!(matches!(s.apply(&reading(Some(100), t0)), SyncResult::Baseline(100)));
        assert!(matches!(s.apply(&with(101, "A", t0 + Duration::minutes(10))), SyncResult::Counted { .. }));
        assert_eq!(s.events.len(), 1);
        // A second holder with a very different counter is only remembered, not counted.
        assert!(matches!(s.apply(&with(5000, "B", t0 + Duration::minutes(20))), SyncResult::NewHolder(5000)));
        assert_eq!(s.events.len(), 1);
        // Back to holder A: +2 since its own last reading.
        match s.apply(&with(103, "A", t0 + Duration::minutes(30))) {
            SyncResult::Counted { new, .. } => assert_eq!(new.len(), 2),
            _ => panic!("expected sticks"),
        }
        // Holder B: +1.
        match s.apply(&with(5001, "B", t0 + Duration::minutes(40))) {
            SyncResult::Counted { new, .. } => assert_eq!(new.len(), 1),
            _ => panic!("expected a stick"),
        }
        assert_eq!(s.events.len(), 4);
    }

    #[test]
    fn round_trip_preserves_unknown_fields() {
        let p = temp();
        std::fs::write(&p, r#"{"events":["2026-11-19T12:20:31Z"],"settings":{"dailyLimit":15,"menuBarSinceLast":true},"achievements":{"limit1":"2026-11-20T06:45:48Z"}}"#).unwrap();
        let mut s = Store::load(&p).unwrap();
        assert_eq!(s.limit(), 15);
        s.add(Utc::now());
        s.save().unwrap();
        let back: Value = serde_json::from_slice(&std::fs::read(&p).unwrap()).unwrap();
        assert_eq!(back["events"].as_array().unwrap().len(), 2);
        assert_eq!(back["settings"]["menuBarSinceLast"], json!(true));
        assert!(back["achievements"]["limit1"].is_string());
        let _ = std::fs::remove_file(p);
    }

    #[test]
    fn long_gap_follows_usual_hours() {
        let mut s = Store::load(&temp()).unwrap();
        let base = start_of_day(Local::now().date_naive() - Duration::days(10));
        for d in 0..7 {
            for h in [7.5f64, 8.5] {
                s.add((base + Duration::days(d) + Duration::minutes((h * 60.0) as i64)).with_timezone(&Utc));
            }
        }
        let start = (base + Duration::days(7) + Duration::hours(22)).with_timezone(&Utc);
        let st = s.stamps(2, Some(start), start + Duration::hours(10));
        assert!(st.iter().all(|d| d.with_timezone(&Local).hour() == 7), "{st:?}");
    }
}
