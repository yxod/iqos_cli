//! A self-contained statistics page (HTML + inline SVG) opened in the default browser.

use chrono::{Duration, Local, Timelike};
use iqos_cli::store::{start_of_day, start_of_month, start_of_week, Store};

fn esc(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;")
}

pub fn html(s: &Store) -> String {
    let now = Local::now();
    let today_d = now.date_naive();
    let limit = s.limit() as usize;
    let today = s.on_day(today_d).len();
    let week = s.count_since(start_of_week(today_d));
    let month = s.count_since(start_of_month(today_d));
    let cur = esc(&s.currency());

    // Last 30 days.
    let days: Vec<(chrono::NaiveDate, usize)> =
        (0..30).rev().map(|o| today_d - Duration::days(o)).map(|d| (d, s.on_day(d).len())).collect();
    let top = days.iter().map(|d| d.1).max().unwrap_or(0).max(limit).max(4) as f64 * 1.15;
    let (w, h, pad) = (720.0, 200.0, 24.0);
    let bw = (w - pad * 2.0) / days.len() as f64;
    let mut bars = String::new();
    for (i, (d, n)) in days.iter().enumerate() {
        let bh = (h - pad * 2.0) * *n as f64 / top;
        let x = pad + i as f64 * bw + bw * 0.15;
        let y = h - pad - bh;
        let color = if limit > 0 && *n > limit { "#e5484d" } else if *d == today_d { "#2e7de6" } else { "#9cbcf2" };
        bars += &format!(
            r##"<rect x="{x:.1}" y="{y:.1}" width="{:.1}" height="{bh:.1}" rx="3" fill="{color}"><title>{} — {n}</title></rect>"##,
            bw * 0.7,
            d.format("%a %d %b")
        );
        if (days.len() - 1 - i).is_multiple_of(7) {
            bars += &format!(
                r##"<text x="{:.1}" y="{:.1}" font-size="11" text-anchor="middle" fill="#888">{}</text>"##,
                x + bw * 0.35,
                h - 6.0,
                d.format("%d %b")
            );
        }
    }
    if limit > 0 {
        let y = h - pad - (h - pad * 2.0) * limit as f64 / top;
        bars += &format!(
            r##"<line x1="{pad}" x2="{:.1}" y1="{y:.1}" y2="{y:.1}" stroke="#e5484d" stroke-dasharray="4 4" opacity=".6"/>"##,
            w - pad
        );
    }

    // Hour of day over 30 days.
    let from = start_of_day(today_d - Duration::days(29));
    let mut hours = [0usize; 24];
    for e in &s.events {
        let l = e.with_timezone(&Local);
        if l >= from {
            hours[l.hour() as usize] += 1;
        }
    }
    let htop = (*hours.iter().max().unwrap_or(&1)).max(1) as f64;
    let hw = (w - pad * 2.0) / 24.0;
    let mut hbars = String::new();
    for (hr, n) in hours.iter().enumerate() {
        let bh = 120.0 * *n as f64 / htop;
        let x = pad + hr as f64 * hw + hw * 0.2;
        hbars += &format!(
            r##"<rect x="{x:.1}" y="{:.1}" width="{:.1}" height="{bh:.1}" rx="2" fill="#2e7de6" opacity=".75"><title>{hr}:00 — {n}</title></rect>"##,
            140.0 - bh,
            hw * 0.6
        );
        if hr % 6 == 0 {
            hbars += &format!(r##"<text x="{x:.1}" y="158" font-size="11" fill="#888">{hr}:00</text>"##);
        }
    }

    let list: String = s
        .on_day(today_d)
        .iter()
        .rev()
        .map(|e| {
            format!(
                "<li>{}{} <span>{}</span></li>",
                if s.is_auto(e) { "~" } else { "" },
                e.with_timezone(&Local).format("%H:%M"),
                if s.is_auto(e) { "device" } else { "manual" }
            )
        })
        .collect();

    format!(
        r##"<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>StickTracker</title><style>
:root{{color-scheme:light dark;--bg:#f5f6f8;--card:#fff;--muted:#777}}
@media (prefers-color-scheme:dark){{:root{{--bg:#1c1d20;--card:#26282c;--muted:#9a9a9a}}}}
body{{font-family:system-ui,-apple-system,"Segoe UI",sans-serif;background:var(--bg);margin:0;padding:24px}}
main{{max-width:760px;margin:auto}} h1{{font-size:22px;margin:0 0 4px}} .sub{{color:var(--muted);margin-bottom:18px}}
.grid{{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:10px;margin-bottom:14px}}
.card{{background:var(--card);border-radius:12px;padding:14px 16px;box-shadow:0 1px 2px #0001}}
.k{{color:var(--muted);font-size:13px}} .v{{font-size:24px;font-weight:650;margin-top:4px}}
svg{{width:100%;height:auto}} h2{{font-size:15px;margin:0 0 8px}} ul{{list-style:none;padding:0;margin:0;columns:3}}
li{{padding:3px 0;font-variant-numeric:tabular-nums}} li span{{color:var(--muted);font-size:12px}}
</style></head><body><main>
<h1>StickTracker</h1><div class="sub">{date} · generated at {time}</div>
<div class="grid">
<div class="card"><div class="k">Today</div><div class="v">{today}{lim}</div></div>
<div class="card"><div class="k">This week</div><div class="v">{week}</div></div>
<div class="card"><div class="k">This month</div><div class="v">{month}</div></div>
<div class="card"><div class="k">Spent this month</div><div class="v">{spent:.0} {cur}</div></div>
</div>
<div class="card"><h2>Last 30 days</h2><svg viewBox="0 0 {w} {h}">{bars}</svg></div><br>
<div class="card"><h2>By hour of day (30 days)</h2><svg viewBox="0 0 {w} 165">{hbars}</svg>
<p class="k">Approximate: the device doesn't record when a stick was smoked, so times of device-counted sticks are estimated.</p></div><br>
<div class="card"><h2>Today</h2><ul>{list}</ul>
<p class="k">~ estimated time (counted from the device). Counts are exact; times can be off, especially after long gaps between readings.</p></div>
</main></body></html>"##,
        date = now.format("%A, %d %B %Y"),
        time = now.format("%H:%M"),
        lim = if limit > 0 { format!(" <span class=k>/ {limit}</span>") } else { String::new() },
        spent = month as f64 * s.stick_price(),
        list = if list.is_empty() { "<li>No sticks today</li>".to_string() } else { list },
    )
}
