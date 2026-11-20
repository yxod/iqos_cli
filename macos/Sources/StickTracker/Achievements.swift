import StickCore
import Foundation
import SwiftUI

/// Достижение и его прогресс.
struct Achievement: Identifiable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
    let color: Color
    /// Текущее значение и цель (для полосы прогресса).
    let value: Double
    let target: Double
    var unit: String = ""
    /// Недоступно, пока не выполнено условие (например, не задан лимит).
    var blockedReason: String?

    var done: Bool { blockedReason == nil && value >= target }
    var progress: Double { target > 0 ? min(1, max(0, value / target)) : 0 }
}

/// Подсчёт достижений по отметкам. Считаются только завершённые дни (до вчера включительно)
/// с начала учёта — сегодняшний день ещё может «испортиться».
struct AchievementEngine {
    let events: [Date]
    let limit: Int
    let stickPrice: Double
    let now: Date
    let cal: Calendar
    var currency: String = "₴"

    struct Day {
        let start: Date
        let times: [Date]
        var count: Int { times.count }
    }

    /// Завершённые дни с первого дня учёта до вчера.
    var days: [Day] {
        guard let first = events.first else { return [] }
        let today = cal.startOfDay(for: now)
        var out: [Day] = []
        var d = cal.startOfDay(for: first)
        var i = events.startIndex
        while d < today {
            let next = cal.date(byAdding: .day, value: 1, to: d) ?? d.addingTimeInterval(86400)
            var times: [Date] = []
            while i < events.endIndex, events[i] < next {
                if events[i] >= d { times.append(events[i]) }
                i += 1
            }
            out.append(Day(start: d, times: times))
            d = next
        }
        return out
    }

    /// Лучшая и текущая (заканчивающаяся вчера) серия дней, удовлетворяющих условию.
    static func streak(_ days: [Day], _ ok: (Day) -> Bool) -> (best: Int, current: Int) {
        var best = 0, run = 0
        for d in days {
            run = ok(d) ? run + 1 : 0
            best = max(best, run)
        }
        return (best, run)
    }

    func inLimit(_ d: Day) -> Bool { limit > 0 && d.count <= limit }

    var limitStreak: (best: Int, current: Int) { Self.streak(days, inLimit) }

    /// Средний расход в первые 7 дней учёта — точка отсчёта для «копилки».
    var baseline: Double? {
        let ds = days
        guard ds.count >= 8 else { return nil }
        return Double(ds.prefix(7).reduce(0) { $0 + $1.count }) / 7
    }

    /// Сколько сэкономлено после первой недели по сравнению с ней (может быть отрицательным).
    var saved: Double {
        guard let base = baseline else { return 0 }
        return days.dropFirst(7).reduce(0) { $0 + (base - Double($1.count)) } * stickPrice
    }

    /// Самый долгий перерыв днём (между стиками одного дня), в часах.
    var longestDayBreak: Double {
        var best: TimeInterval = 0
        for d in days + [Day(start: cal.startOfDay(for: now), times: events.filter { cal.isDate($0, inSameDayAs: now) })] {
            for (a, b) in zip(d.times, d.times.dropFirst()) { best = max(best, b.timeIntervalSince(a)) }
        }
        return best / 3600
    }

    func hour(_ d: Date) -> Int { cal.component(.hour, from: d) }

    var all: [Achievement] {
        let ds = days
        let streak = limitStreak
        let noLimit: String? = limit > 0 ? nil : "Set a daily limit in Settings"
        let needWeek: String? = baseline == nil ? "Needs a week of tracking" : nil

        // Дни заметно ниже среднего за предыдущую неделю.
        var belowAvg = 0
        if ds.count > 7 {
            for i in 7..<ds.count {
                let avg = Double(ds[(i - 7)..<i].reduce(0) { $0 + $1.count }) / 7
                if Double(ds[i].count) <= avg - 3 { belowAvg += 1 }
            }
        }
        // Завершённые недели (пн–вс): была ли неделя на 10% лучше предыдущей.
        var betterWeek = 0
        let weekStarts = ds.filter { cal.component(.weekday, from: $0.start) == cal.firstWeekday }
        var weekly: [Int] = []
        for ws in weekStarts {
            let week = ds.filter { $0.start >= ws.start && $0.start < ws.start.addingTimeInterval(7 * 86400 - 3600) }
            if week.count == 7 { weekly.append(week.reduce(0) { $0 + $1.count }) }
        }
        for (a, b) in zip(weekly, weekly.dropFirst()) where a > 0 && Double(b) <= Double(a) * 0.9 { betterWeek += 1 }

        let lateMornings = ds.filter { d in d.times.first.map { hour($0) >= 10 } ?? false }.count
        let quiet = Self.streak(ds) { d in !d.times.contains { hour($0) >= 23 || hour($0) < 6 } }
        let halfDays = limit > 0 ? ds.filter { $0.count > 0 && Double($0.count) <= Double(limit) / 2 }.count : 0
        // «Чистый день» — ноль стиков между днями, когда учёт точно шёл.
        let lastActive = ds.lastIndex { $0.count > 0 } ?? -1
        let clean = ds.enumerated().filter { $0.offset < lastActive && $0.element.count == 0 }.count
        let breakH = longestDayBreak
        let save = max(0, saved)

        return [
            Achievement(id: "limit1", title: "Within Limit", detail: "Get through a day without exceeding your limit",
                        symbol: "checkmark.seal.fill", color: .green,
                        value: Double(streak.best), target: 1, unit: "d", blockedReason: noLimit),
            Achievement(id: "limit7", title: "Disciplined Week", detail: "7 days in a row within your limit",
                        symbol: "calendar.badge.checkmark", color: .teal,
                        value: Double(streak.best), target: 7, unit: "d", blockedReason: noLimit),
            Achievement(id: "limit30", title: "Month Under Control", detail: "30 days in a row within your limit",
                        symbol: "crown.fill", color: .yellow,
                        value: Double(streak.best), target: 30, unit: "d", blockedReason: noLimit),
            Achievement(id: "half", title: "Halfway", detail: "A day at no more than half of your limit",
                        symbol: "circle.lefthalf.filled", color: .mint,
                        value: Double(halfDays), target: 1, blockedReason: noLimit),
            Achievement(id: "clean", title: "Clean Day", detail: "A whole day without a single stick",
                        symbol: "sparkles", color: .cyan,
                        value: Double(clean), target: 1),
            Achievement(id: "below", title: "Below Average", detail: "A day with 3+ fewer sticks than last week's average",
                        symbol: "arrow.down.right.circle.fill", color: .blue,
                        value: Double(belowAvg), target: 1, blockedReason: ds.count > 7 ? nil : "Needs a week of tracking"),
            Achievement(id: "week", title: "Better Than Last Week", detail: "A week (Mon–Sun) 10% below the previous one",
                        symbol: "chart.line.downtrend.xyaxis", color: .indigo,
                        value: Double(betterWeek), target: 1, blockedReason: weekly.count >= 2 || betterWeek > 0 ? nil : "Needs two full weeks"),
            Achievement(id: "morning", title: "Easy Morning", detail: "3 days with the first stick no earlier than 10:00",
                        symbol: "sunrise.fill", color: .orange,
                        value: Double(lateMornings), target: 3, unit: "d"),
            Achievement(id: "nights", title: "Quiet Nights", detail: "7 days in a row with no sticks from 23:00 to 6:00",
                        symbol: "moon.stars.fill", color: .purple,
                        value: Double(quiet.best), target: 7, unit: "d"),
            Achievement(id: "break4", title: "Patience", detail: "A 4-hour break between sticks during the day",
                        symbol: "hourglass", color: .brown,
                        value: breakH, target: 4, unit: "h"),
            Achievement(id: "break6", title: "Marathon", detail: "A 6-hour break between sticks during the day",
                        symbol: "figure.run", color: .pink,
                        value: breakH, target: 6, unit: "h"),
            Achievement(id: "save500", title: "Piggy Bank", detail: "Save 500 \(currency) compared with your first week",
                        symbol: "banknote.fill", color: .green,
                        value: save, target: 500, unit: currency, blockedReason: needWeek),
            Achievement(id: "save2000", title: "Big Piggy Bank", detail: "Save 2000 \(currency) compared with your first week",
                        symbol: "dollarsign.circle.fill", color: .yellow,
                        value: save, target: 2000, unit: currency, blockedReason: needWeek),
        ]
    }
}

// MARK: - Экран достижений

struct AchievementsPane: View {
    @EnvironmentObject var store: StickStore
    let close: () -> Void

    var body: some View {
        let list = store.achievements
        let done = list.filter { store.unlocked[$0.id] != nil }.count
        let streak = store.achievementEngine.limitStreak

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Button(action: close) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                Text("Achievements").font(.system(size: 15, weight: .semibold))
                Spacer()
            }

            Card(padding: 14) {
                HStack(spacing: 14) {
                    ProgressRing(progress: Double(done) / Double(max(1, list.count)), color: .yellow, lineWidth: 7) {
                        Image(systemName: "trophy.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(.yellow.gradient)
                    }
                    .frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(done) of \(list.count)")
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                        if store.settings.dailyLimit > 0 {
                            InfoLine(symbol: "flame", title: "Streak in limit", value: "\(streak.current) d")
                            InfoLine(symbol: "star", title: "Best", value: "\(streak.best) d")
                        } else {
                            Text("Set a limit to unlock streaks")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(list) { a in
                    AchievementTile(a: a, unlockedAt: store.unlocked[a.id])
                }
            }

            Text("Only finished days count — today joins your streak tomorrow.")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct AchievementTile: View {
    let a: Achievement
    let unlockedAt: Date?

    var body: some View {
        let got = unlockedAt != nil
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    Image(systemName: got ? a.symbol : "lock.fill")
                        .font(.system(size: got ? 15 : 12, weight: .semibold))
                        .foregroundStyle(got ? AnyShapeStyle(a.color.gradient) : AnyShapeStyle(.tertiary))
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(got ? a.color.opacity(0.16) : Color.primary.opacity(0.06)))
                    Spacer(minLength: 0)
                    if let d = unlockedAt {
                        Text(d.formatted(Date.FormatStyle(locale: Theme.locale).day().month(.abbreviated)))
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                Text(a.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .foregroundStyle(got ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                Text(a.blockedReason ?? a.detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !got, a.blockedReason == nil {
                    VStack(alignment: .leading, spacing: 3) {
                        ProgressView(value: a.progress)
                            .progressViewStyle(.linear)
                            .tint(a.color)
                            .controlSize(.mini)
                        Text(progressText)
                            .font(.system(size: 9.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
        }
        .opacity(got || a.blockedReason == nil ? 1 : 0.7)
        .help(a.detail)
    }

    private var progressText: String {
        let fmt: (Double) -> String = { v in
            a.unit == "h" ? v.ru(1) : String(Int(v.rounded(.down)))
        }
        let unit = a.unit.isEmpty ? "" : " \(a.unit)"
        return "\(fmt(min(a.value, a.target))) of \(fmt(a.target))\(unit)"
    }
}

/// Полоска на главном экране: сколько достижений и текущая серия.
struct AchievementsStrip: View {
    @EnvironmentObject var store: StickStore
    let open: () -> Void

    var body: some View {
        let list = store.achievements
        let done = list.filter { store.unlocked[$0.id] != nil }.count
        let next = list.first { store.unlocked[$0.id] == nil && $0.blockedReason == nil }
        Button(action: open) {
            Card(padding: 10) {
                HStack(spacing: 10) {
                    IconBadge(symbol: "trophy.fill", color: .yellow, size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Achievements · \(done) of \(list.count)")
                            .font(.system(size: 12.5, weight: .semibold))
                        if let next {
                            Text("Next: \(next.title) · \(Int(next.progress * 100))%")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
