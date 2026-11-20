import WidgetKit
import SwiftUI

// Виджет рабочего стола «Трекер стиков». Данные берёт из widget.json, который пишет приложение.

private let ru = Locale(identifier: "en_" + (Locale.current.region?.identifier ?? "GB"))

private var calendar: Calendar {
    var c = Calendar.current
    c.firstWeekday = 2
    c.minimumDaysInFirstWeek = 4
    return c
}

struct StickEntry: TimelineEntry {
    let date: Date
    let snap: WidgetSnapshot?

    var events: [Date] { snap?.events ?? [] }
    var limit: Int { snap?.dailyLimit ?? 0 }
    var today: Int { events.filter { calendar.isDate($0, inSameDayAs: date) }.count }
    var last: Date? { events.last.flatMap { $0 <= date ? $0 : nil } ?? events.last }

    var week: Int {
        let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date
        return events.filter { $0 >= start && $0 <= date.addingTimeInterval(86400) }.count
    }
    var month: Int {
        let start = calendar.dateInterval(of: .month, for: date)?.start ?? date
        return events.filter { $0 >= start }.count
    }
    var spending: Double {
        guard let s = snap, s.sticksPerPack > 0 else { return 0 }
        return Double(month) * s.packPrice / Double(s.sticksPerPack)
    }
    /// Последние 7 дней, включая сегодня.
    var daily: [(day: Date, count: Int)] {
        let start = calendar.startOfDay(for: date)
        return (0..<7).reversed().map { off in
            let d = calendar.date(byAdding: .day, value: -off, to: start) ?? start
            return (d, events.filter { calendar.isDate($0, inSameDayAs: d) }.count)
        }
    }
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> StickEntry { StickEntry(date: Date(), snap: Self.sample) }

    func getSnapshot(in context: Context, completion: @escaping (StickEntry) -> Void) {
        let snap = Self.load()
        completion(StickEntry(date: Date(), snap: context.isPreview && snap == nil ? Self.sample : snap))
    }

    /// Записи на каждую минуту ближайших двух часов — чтобы «прошло …» шло без перезагрузок.
    func getTimeline(in context: Context, completion: @escaping (Timeline<StickEntry>) -> Void) {
        let snap = Self.load()
        let now = Date()
        let start = calendar.date(bySetting: .second, value: 0, of: now) ?? now
        let entries = (0..<120).map { StickEntry(date: start.addingTimeInterval(Double($0) * 60), snap: snap) }
        completion(Timeline(entries: entries, policy: .after(start.addingTimeInterval(115 * 60))))
    }

    static func load() -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: WidgetSnapshot.url) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(WidgetSnapshot.self, from: data)
    }

    static var sample: WidgetSnapshot {
        let now = Date()
        var ev: [Date] = []
        for d in 0..<7 { for k in 0..<(9 + d % 4) { ev.append(now.addingTimeInterval(-Double(d) * 86400 - Double(k) * 3600 - 2400)) } }
        return WidgetSnapshot(events: ev.sorted(), dailyLimit: 15, packPrice: 110, sticksPerPack: 20, updated: now)
    }
}

// MARK: - Вид

private func progressColor(_ count: Int, _ limit: Int) -> Color {
    guard limit > 0 else { return .accentColor }
    let f = Double(count) / Double(limit)
    return f >= 1 ? .red : (f >= 0.8 ? .orange : .accentColor)
}

private func since(_ last: Date?, now: Date) -> String {
    guard let last else { return "—" }
    let m = max(0, Int(now.timeIntervalSince(last) / 60))
    if m < 1 { return "just now" }
    if m < 60 { return "\(m) min" }
    if m < 24 * 60 { return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) m" }
    return "\(m / 1440) d \(m / 60 % 24) h"
}

private let addURL = URL(string: "sticktracker://add")!
private let openURL = URL(string: "sticktracker://open")!

/// Кнопка «+»: отмечает стик через приложение.
struct AddButton: View {
    var label = false
    var body: some View {
        Link(destination: addURL) {
            HStack(spacing: 3) {
                Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                if label { Text("Stick").font(.system(size: 11, weight: .semibold)) }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, label ? 9 : 0)
            .frame(minWidth: 24, minHeight: 24)
            .background(Capsule().fill(Color.accentColor.gradient))
        }
    }
}

private func money(_ v: Double) -> String {
    v.formatted(.number.precision(.fractionLength(0)).locale(ru))
}

struct Ring: View {
    let count: Int
    let limit: Int
    var size: CGFloat

    var body: some View {
        let color = progressColor(count, limit)
        let line = size * 0.1
        ZStack {
            Circle().stroke(Color.primary.opacity(0.1), lineWidth: line)
            if limit > 0 {
                Circle()
                    .trim(from: 0, to: min(1, Double(count) / Double(limit)))
                    .stroke(color.gradient, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            VStack(spacing: -2) {
                Text("\(count)")
                    .font(.system(size: size * 0.36, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(limit > 0 && count >= limit ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                    .minimumScaleFactor(0.6)
                if limit > 0 {
                    Text("of \(limit)")
                        .font(.system(size: size * 0.12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(line / 2)
        .frame(width: size, height: size)
    }
}

struct SmallView: View {
    let e: StickEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: e.today > 0 ? "flame.fill" : "flame")
                    .foregroundStyle(progressColor(e.today, e.limit))
                Text("Today").fontWeight(.semibold)
                Spacer(minLength: 0)
                AddButton()
            }
            .font(.system(size: 12))
            Spacer(minLength: 0)
            HStack { Spacer(); Ring(count: e.today, limit: e.limit, size: 78); Spacer() }
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                Image(systemName: "clock").font(.system(size: 9, weight: .semibold))
                Text(since(e.last, now: e.date)).monospacedDigit().lineLimit(1)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
        }
    }
}

struct MediumView: View {
    let e: StickEntry

    var body: some View {
        HStack(spacing: 14) {
            VStack(spacing: 6) {
                Ring(count: e.today, limit: e.limit, size: 86)
                HStack(spacing: 3) {
                    Image(systemName: "clock").font(.system(size: 9, weight: .semibold))
                    Text(since(e.last, now: e.date)).monospacedDigit().lineLimit(1)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            }
            .frame(width: 104)

            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    Bars(days: e.daily, limit: e.limit)
                        .padding(.top, 14)
                    AddButton(label: true)
                        .offset(y: -4)
                }
                HStack(spacing: 6) {
                    Stat(title: "Week", value: "\(e.week)")
                    Stat(title: "Month", value: "\(e.month)")
                    Stat(title: "Spent", value: money(e.spending) + " " + (e.snap?.currency ?? "₴"))
                }
            }
        }
    }
}

struct Bars: View {
    let days: [(day: Date, count: Int)]
    let limit: Int

    var body: some View {
        let top = Double(max(days.map(\.count).max() ?? 0, limit, 4))
        HStack(alignment: .bottom, spacing: 5) {
            ForEach(Array(days.enumerated()), id: \.offset) { i, d in
                let isToday = i == days.count - 1
                VStack(spacing: 2) {
                    Text(d.count > 0 ? "\(d.count)" : "")
                        .font(.system(size: 8, weight: .medium))
                        .foregroundStyle(.secondary)
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(color(d.count, isToday: isToday))
                        .frame(height: max(3, 46 * Double(d.count) / top))
                    Text(d.day.formatted(Date.FormatStyle(locale: ru).weekday(.narrow)).uppercased())
                        .font(.system(size: 8.5, weight: isToday ? .bold : .regular))
                        .foregroundStyle(isToday ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 72, alignment: .bottom)
    }

    private func color(_ n: Int, isToday: Bool) -> Color {
        if limit > 0, n > limit { return .red.opacity(isToday ? 0.9 : 0.55) }
        return isToday ? .accentColor : .accentColor.opacity(0.4)
    }
}

struct Stat: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 9)).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StickWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StickEntry

    var body: some View {
        Group {
            if entry.snap == nil {
                VStack(spacing: 6) {
                    Image(systemName: "flame").font(.title2).foregroundStyle(.secondary)
                    Text("Open StickTracker").font(.caption).multilineTextAlignment(.center)
                }
            } else if family == .systemMedium {
                MediumView(e: entry)
            } else {
                SmallView(e: entry)
            }
        }
        .environment(\.locale, ru)
        .containerBackground(.fill.tertiary, for: .widget)
        .widgetURL(openURL)
    }
}

struct StickWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "StickWidget", provider: Provider()) { entry in
            StickWidgetView(entry: entry)
        }
        .configurationDisplayName("StickTracker")
        .description("Today's sticks, your limit and time since the last one.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct StickWidgetBundle: WidgetBundle {
    var body: some Widget { StickWidget() }
}
