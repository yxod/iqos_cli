import StickCore
import SwiftUI

// MARK: - История: календарь месяца и отметки выбранного дня

struct HistoryPane: View {
    @EnvironmentObject var store: StickStore
    @EnvironmentObject var ui: UIState
    let close: () -> Void

    var body: some View {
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
                Text("History").font(.system(size: 15, weight: .semibold))
                Spacer()
            }
            MonthCalendar()
            DayEvents()
        }
    }
}

struct MonthCalendar: View {
    @EnvironmentObject var store: StickStore
    @EnvironmentObject var ui: UIState

    private static let weekdays = ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"]
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)

    var body: some View {
        let month = ui.historyMonth
        let grid = store.monthGrid(for: month)
        let days = grid.compactMap { $0 }
        let counts = Dictionary(uniqueKeysWithValues: days.map { ($0, store.count(onDayOf: $0)) })
        let limit = store.settings.dailyLimit
        let scale = Double(limit > 0 ? limit : max(1, counts.values.max() ?? 1))
        let isCurrentMonth = store.isSameDay(store.startOfMonth(month), store.startOfMonth(store.now))

        Card {
            VStack(spacing: 8) {
                HStack {
                    Text(Self.monthTitle(month))
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    monthButton("chevron.left", help: "Previous month") { ui.historyMonth = store.addMonths(-1, to: month) }
                    monthButton("chevron.right", help: "Next month") { ui.historyMonth = store.addMonths(1, to: month) }
                        .disabled(isCurrentMonth)
                }

                LazyVGrid(columns: columns, spacing: 4) {
                    ForEach(Self.weekdays, id: \.self) { d in
                        Text(d).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.tertiary)
                    }
                    ForEach(Array(grid.enumerated()), id: \.offset) { _, day in
                        if let day {
                            DayCell(day: day, count: counts[day] ?? 0, scale: scale, limit: limit)
                        } else {
                            Color.clear.frame(height: 34)
                        }
                    }
                }

                summary(days: days, counts: counts, limit: limit)
            }
        }
    }

    /// «Ноябрь 2026» — именительный падеж (LLLL), а не «ноября».
    private static func monthTitle(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Theme.locale
        f.dateFormat = "LLLL yyyy"
        return f.string(from: d).capitalizedFirst
    }

    private func monthButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.primary.opacity(0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func summary(days: [Date], counts: [Date: Int], limit: Int) -> some View {
        let today = store.startOfDay(store.now)
        let passed = days.filter { $0 <= today }
        let tracked = passed.filter { d in store.events.first.map { store.startOfDay($0) <= d } ?? false }
        let total = passed.reduce(0) { $0 + (counts[$1] ?? 0) }
        let avg = tracked.isEmpty ? 0 : Double(total) / Double(tracked.count)
        let over = limit > 0 ? passed.filter { (counts[$0] ?? 0) > limit }.count : 0
        return HStack(spacing: 6) {
            SummaryCell(value: "\(total)", title: "this month")
            SummaryCell(value: avg.ru(1), title: "per day")
            if limit > 0 {
                SummaryCell(value: "\(over)", title: "over limit", alert: over > 0)
            }
        }
    }
}

/// Итог месяца: число и подпись под ним.
struct SummaryCell: View {
    let value: String
    let title: String
    var alert = false

    var body: some View {
        VStack(spacing: 1) {
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(alert ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
            Text(title).font(.system(size: 9.5)).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.04)))
    }
}

struct DayCell: View {
    @EnvironmentObject var store: StickStore
    @EnvironmentObject var ui: UIState
    let day: Date
    let count: Int
    let scale: Double
    let limit: Int

    var body: some View {
        let isFuture = day > store.now
        let isToday = store.isSameDay(day, store.now)
        let selected = store.isSameDay(day, ui.selectedDay)
        Button {
            ui.selectedDay = day
            ui.cancelEditing()
        } label: {
            VStack(spacing: 0) {
                Text("\(Calendar.current.component(.day, from: day))")
                    .font(.system(size: 11, weight: isToday ? .bold : .medium))
                    .foregroundStyle(isFuture ? AnyShapeStyle(.quaternary) : (isToday ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary)))
                Text(count > 0 ? "\(count)" : " ")
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(over ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            }
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(fill))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isFuture)
    }

    private var over: Bool { limit > 0 && count > limit }

    /// Чем больше стиков, тем насыщеннее клетка; сверх лимита — красная.
    private var fill: Color {
        if count == 0 { return Color.primary.opacity(0.035) }
        if over { return Color.red.opacity(0.28) }
        return Color.accentColor.opacity(0.12 + 0.38 * min(1, Double(count) / scale))
    }
}

struct DayEvents: View {
    @EnvironmentObject var store: StickStore
    @EnvironmentObject var ui: UIState

    var body: some View {
        let day = ui.selectedDay
        let list = store.events(onDayOf: day)
        let isToday = store.isSameDay(day, store.now)

        VStack(alignment: .leading, spacing: 8) {
            if let d = store.lastDeleted {
                HStack(spacing: 8) {
                    Image(systemName: "trash").foregroundStyle(.secondary)
                    Text("Deleted the \(time(d.date)) stick").foregroundStyle(.secondary)
                    Spacer()
                    Button("Restore", action: store.restoreDeleted).buttonStyle(LinkButtonStyle())
                    Button(action: store.dismissDeleted) {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
                .font(.system(size: 11.5))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.orange.opacity(0.12)))
            }

            Card(padding: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(isToday ? "Today" : day.formatted(Date.FormatStyle(locale: Theme.locale).weekday(.wide).day().month(.wide)).capitalizedFirst)
                                .font(.system(size: 13, weight: .semibold))
                            Text(list.isEmpty ? "No sticks" : "\(list.count) \(sticksWord(list.count))")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !ui.adding {
                            Button { ui.startAdding(on: day, now: store.now, isToday: isToday) } label: {
                                Label("Add", systemImage: "plus")
                            }
                            .buttonStyle(PillButtonStyle(color: .accentColor))
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)

                    if ui.adding {
                        Divider()
                        TimeEditor(range: range(for: day), confirm: "Add") {
                            store.addEvent(at: ui.draftTime)
                            ui.cancelEditing()
                        }
                    }

                    ForEach(Array(list.enumerated().reversed()), id: \.element) { i, e in
                        Divider()
                        if ui.editing == e {
                            TimeEditor(range: range(for: day), confirm: "Save") {
                                store.moveEvent(e, to: ui.draftTime)
                                ui.cancelEditing()
                            }
                        } else {
                            EventRow(date: e, previous: i > 0 ? list[i - 1] : nil)
                        }
                    }
                }
            }
        }
    }

    /// Время можно ставить только внутри выбранного дня и не в будущем.
    private func range(for day: Date) -> ClosedRange<Date> {
        let start = store.startOfDay(day)
        let end = min(start.addingTimeInterval(24 * 3600 - 60), Date())
        return start...max(start, end)
    }

    private func time(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: Theme.locale).hour().minute()) }
}

struct EventRow: View {
    @EnvironmentObject var store: StickStore
    @EnvironmentObject var ui: UIState
    let date: Date
    let previous: Date?

    var body: some View {
        HStack(spacing: 8) {
            Text((store.isAuto(date) ? "~" : "") + date.formatted(Date.FormatStyle(locale: Theme.locale).hour().minute()))
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .frame(width: 44, alignment: .leading)
            if store.isAuto(date) {
                Chip(text: "auto", symbol: "sensor.tag.radiowaves.forward")
                    .help("Counted from the device counter. The device doesn't record when a stick was smoked, so this time is an estimate.")
            } else {
                Chip(text: "manual", symbol: "hand.tap")
            }
            if let p = previous {
                Text("+\(formatShort(Int(date.timeIntervalSince(p) / 60)))")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            iconButton("pencil", help: "Change time") { ui.startEditing(date) }
            iconButton("trash", help: "Delete", color: .red) { store.removeEvent(date) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private func iconButton(_ symbol: String, help: String, color: Color = .secondary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 22, height: 22)
                .background(Circle().fill(color.opacity(0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Строка выбора времени с кнопками подтверждения и отмены.
struct TimeEditor: View {
    @EnvironmentObject var ui: UIState
    let range: ClosedRange<Date>
    let confirm: String
    let save: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            DatePicker("", selection: $ui.draftTime, in: range, displayedComponents: .hourAndMinute)
                .datePickerStyle(.stepperField)
                .labelsHidden()
                .fixedSize()
                .environment(\.locale, Theme.locale)
            Spacer()
            Button("Cancel", action: ui.cancelEditing)
                .buttonStyle(LinkButtonStyle(color: .secondary))
            Button(confirm, action: save)
                .buttonStyle(PillButtonStyle(color: .accentColor))
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.06))
    }
}

/// 1 стик, 2 стика, 5 стиков.
func sticksWord(_ n: Int) -> String {
    let m10 = n % 10, m100 = n % 100
    _ = (m10, m100)
    return n == 1 ? "stick" : "sticks"
}
