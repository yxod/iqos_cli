import StickCore
import SwiftUI
import Charts
import AppKit
import ServiceManagement
import UniformTypeIdentifiers

// MARK: - Оформление

enum Theme {
    /// English UI with the system region's formats (24-hour clock, decimal separator, first weekday).
    static let locale = Locale(identifier: "en_" + (Locale.current.region?.identifier ?? "GB"))
    static let width: CGFloat = 340
    /// Одна высота для всех экранов: окно в строке меню плохо меняет размер на лету и обрезает верх.
    static let height: CGFloat = 640
    static let padding: CGFloat = 14
    static let radius: CGFloat = 12
    static let spacing: CGFloat = 10

    /// Цвет прогресса: спокойный, пока далеко до лимита, тёплый ближе к нему, красный — сверх.
    static func progressColor(count: Int, limit: Int) -> Color {
        guard limit > 0 else { return .accentColor }
        let f = Double(count) / Double(limit)
        if f >= 1 { return .red }
        if f >= 0.8 { return .orange }
        return .accentColor
    }
}

/// Карточка с мягким фоном и тонкой обводкой — одинаково читается в светлой и тёмной теме.
struct Card<Content: View>: View {
    var padding: CGFloat = 12
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .fill(Color.primary.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
            )
    }
}

/// Иконка в цветном круге.
struct IconBadge: View {
    let symbol: String
    var color: Color = .accentColor
    var size: CGFloat = 26

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(Circle().fill(color.opacity(0.15)))
    }
}

// MARK: - Корень

struct PopoverView: View {
    @EnvironmentObject var store: StickStore
    @EnvironmentObject var ui: UIState

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            Group {
                switch ui.screen {
                case .settings: SettingsPane(close: { ui.screen = .main })
                case .history: HistoryPane(close: { ui.screen = .main; ui.cancelEditing() })
                case .achievements: AchievementsPane(close: { ui.screen = .main })
                case .main: MainPane(openSettings: { ui.screen = .settings },
                                     openHistory: { ui.openHistory(today: store.now) },
                                     openAchievements: { ui.screen = .achievements })
                }
            }
            .padding(Theme.padding)
            .frame(width: Theme.width, alignment: .top)
        }
        .id(ui.screen) // при переключении экрана — снова с самого верха
        .frame(width: Theme.width, height: Theme.height, alignment: .top)
        .environment(\.locale, Theme.locale)
    }
}

/// Главная кнопка: всегда залита акцентным цветом (даже в неактивном окне).
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.accentColor.gradient)
                    .opacity(configuration.isPressed ? 0.8 : 1)
            )
            .shadow(color: Color.accentColor.opacity(0.25), radius: 4, y: 1)
    }
}

/// Второстепенная кнопка той же высоты.
struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.12 : 0.07))
            )
    }
}

/// Кнопка-ссылка для второстепенных действий.
/// Небольшая нейтральная кнопка-«таблетка» с иконкой.
struct PillButtonStyle: ButtonStyle {
    var color: Color = .primary
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .medium))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule().fill(color.opacity(configuration.isPressed ? 0.16 : 0.08)))
            .contentShape(Capsule())
    }
}

struct LinkButtonStyle: ButtonStyle {
    var color: Color = .accentColor
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(color)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

extension Double {
    func ru(_ digits: Int) -> String {
        formatted(.number.precision(.fractionLength(digits)).locale(Theme.locale))
    }
}

// MARK: - Главный экран

struct MainPane: View {
    @EnvironmentObject var store: StickStore
    @EnvironmentObject var ui: UIState
    let openSettings: () -> Void
    let openHistory: () -> Void
    var openAchievements: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            header
            TodayCard()
            actions
            DeviceCard()
            ChartCard()
            StatsGrid()
            AchievementsStrip(open: openAchievements)
            footer
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 1) {
                Text("StickTracker").font(.system(size: 15, weight: .semibold))
                Text(store.now.formatted(Date.FormatStyle(locale: Theme.locale).weekday(.wide).day().month(.wide)).capitalizedFirst)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            headerButton("trophy", help: "Achievements", action: openAchievements)
            headerButton("calendar", help: "History", action: openHistory)
            headerButton("gearshape", help: "Settings", action: openSettings)
        }
    }

    private func headerButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button(action: store.addStick) {
                Label("Log a Stick", systemImage: "plus")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            .keyboardShortcut(.return, modifiers: [])

            Button(action: store.undoLast) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(store.events.isEmpty)
            .help("Undo the last stick")
        }
    }

    private var footer: some View {
        HStack {
            Text("Total logged: \(store.totalCount)")
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .font(.caption)
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 2)
        .padding(.top, 2)
    }
}

// MARK: Сегодня

struct TodayCard: View {
    @EnvironmentObject var store: StickStore

    var body: some View {
        let limit = store.settings.dailyLimit
        let count = store.todayCount
        let color = Theme.progressColor(count: count, limit: limit)

        Card(padding: 14) {
            HStack(spacing: 16) {
                ProgressRing(progress: limit > 0 ? Double(count) / Double(limit) : 0,
                             color: color, showsTrack: limit > 0) {
                    VStack(spacing: -2) {
                        Text("\(count)")
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(count >= limit && limit > 0 ? .red : .primary)
                        if limit > 0 {
                            Text("of \(limit)")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 92, height: 92)

                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Today").font(.system(size: 13, weight: .semibold))
                        Text(limitText(count: count, limit: limit))
                            .font(.caption)
                            .foregroundStyle(count >= limit && limit > 0 ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    }
                    Divider()
                    InfoLine(symbol: "clock", title: "Since last", value: sinceLast)
                        .help("Time since your last stick")
                    InfoLine(symbol: "timer", title: "Interval", value: store.averageIntervalToday.map { formatShort(Int($0 / 60)) } ?? "—")
                        .help("Average gap between sticks today")
                    InfoLine(symbol: "calendar", title: "This week", value: store.averageInterval(days: 7).map { formatShort(Int($0 / 60)) } ?? "—")
                        .help("Average gap over 7 days (night excluded)")
                }
            }
        }
    }

    private func limitText(count: Int, limit: Int) -> String {
        guard limit > 0 else { return "No limit set" }
        if count > limit { return "Over the limit by \(count - limit)" }
        if count == limit { return "Daily limit reached" }
        return "\(limit - count) left before the limit"
    }

    private var sinceLast: String {
        guard let last = store.lastStick else { return "—" }
        let mins = Int(store.now.timeIntervalSince(last) / 60)
        return mins < 1 ? "just now" : formatShort(mins)
    }
}

struct InfoLine: View {
    let symbol: String
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 12)
            Text(title).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 4)
            Text(value).fontWeight(.medium).monospacedDigit().lineLimit(1).layoutPriority(1)
        }
        .font(.system(size: 11.5))
    }
}

struct ProgressRing<Label: View>: View {
    let progress: Double
    let color: Color
    var showsTrack = true
    var lineWidth: CGFloat = 9
    @ViewBuilder var label: Label

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: lineWidth)
            if showsTrack {
                Circle()
                    .trim(from: 0, to: min(max(progress, 0), 1))
                    .stroke(color.gradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.35), value: progress)
            }
            label
        }
        .padding(lineWidth / 2)
    }
}

// MARK: Устройство

struct DeviceCard: View {
    @EnvironmentObject var store: StickStore
    @EnvironmentObject var device: IQOSDevice

    var body: some View {
        Card {
            HStack(spacing: 10) {
                IconBadge(symbol: icon, color: iconColor, size: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                    statusLine
                }
                Spacer(minLength: 6)
                trailing
            }
        }
    }

    private var title: String {
        if let n = device.deviceName, !n.isEmpty { return n }
        return "IQOS device"
    }

    private var icon: String {
        if isError { return "exclamationmark.triangle.fill" }
        return device.usbAttached ? "cable.connector" : "antenna.radiowaves.left.and.right"
    }

    private var iconColor: Color {
        if isError { return .orange }
        return device.isRemembered ? .accentColor : .secondary
    }

    @ViewBuilder private var trailing: some View {
        if device.isBusy {
            ProgressView().controlSize(.small).frame(width: 26, height: 26)
        } else if device.isRemembered {
            Button(action: store.syncDeviceNow) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.primary.opacity(0.07)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Refresh from the device")
        } else {
            Button("Find", action: store.syncDeviceNow).controlSize(.small)
        }
    }

    private var isError: Bool {
        switch device.phase {
        case .failed, .unauthorized, .poweredOff: return true
        default: return false
        }
    }

    @ViewBuilder private var statusLine: some View {
        switch device.phase {
        case .scanning: statusText("Searching… wake the device")
        case .connecting: statusText("Connecting…")
        case .reading: statusText("Reading…")
        case .unauthorized: statusText("No Bluetooth access — allow it in System Settings", error: true)
        case .poweredOff: statusText("Bluetooth is off", error: true)
        case .failed(let m): statusText(m, error: true)
        case .idle:
            if let r = device.lastReading {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Chip(text: r.link == .usb ? "USB" : "BT", symbol: r.link == .usb ? "cable.connector" : "dot.radiowaves.right")
                            .help(r.link == .usb ? "Read over the cable" : "Read over Bluetooth")
                        if let b = r.caseBattery ?? r.battery {
                            Chip(text: "\(b)%", symbol: batterySymbol(b))
                                .help("Charger case battery")
                        }

                        Text(ago(r.date))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    if r.counters[store.activeCounterTag(in: r)] == nil, !r.counters.isEmpty {
                        Label("Holder not in the case", systemImage: "info.circle")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                            .help("The stick counter lives in the holder: put it in the case and refresh")
                    }
                }
            } else {
                statusText(device.isRemembered ? "Not synced yet" : "Connect a cable or press Find")
            }
        }
    }

    private func statusText(_ s: String, error: Bool = false) -> some View {
        Text(s)
            .font(.system(size: 11))
            .foregroundStyle(error ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func ago(_ d: Date) -> String {
        let mins = Int(store.now.timeIntervalSince(d) / 60)
        if mins < 1 { return "just now" }
        if mins < 60 { return "\(mins) min ago" }
        if mins < 24 * 60 { return "\(mins / 60) h ago" }
        return "\(mins / 1440) d ago"
    }

    private func batterySymbol(_ b: Int) -> String {
        switch b {
        case ..<13: return "battery.0"
        case ..<38: return "battery.25"
        case ..<63: return "battery.50"
        case ..<88: return "battery.75"
        default: return "battery.100"
        }
    }
}

struct Chip: View {
    let text: String
    var symbol: String?

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .semibold)) }
            Text(text).font(.system(size: 10.5, weight: .medium))
        }
        .lineLimit(1)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
    }
}

// MARK: График

struct ChartCard: View {
    @EnvironmentObject var store: StickStore
    @EnvironmentObject var ui: UIState

    var body: some View {
        let range = ui.range
        let data = store.daily(days: range)
        let limit = store.settings.dailyLimit
        let today = Calendar.current.startOfDay(for: store.now)
        let maxY = max(data.map(\.count).max() ?? 0, limit, 4)

        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Picker("", selection: $ui.chartMode) {
                        Text("By day").tag(0)
                        Text("By hour").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 150)
                    Spacer()
                    Picker("", selection: $ui.range) {
                        Text("7 d").tag(7)
                        Text("30 d").tag(30)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 92)
                }

                if ui.chartMode == 1 {
                    HourlyChart(hours: store.hourly(days: range), days: range)
                } else {
                Chart {
                    ForEach(data) { d in
                        BarMark(x: .value("Day", d.day, unit: .day),
                                y: .value("Sticks", d.count),
                                width: .ratio(range == 7 ? 0.55 : 0.7))
                            .foregroundStyle(barColor(d, limit: limit, today: today))
                            .cornerRadius(range == 7 ? 4 : 2)
                            .annotation(position: .top, spacing: 2) {
                                if range == 7, d.count > 0 {
                                    Text("\(d.count)")
                                        .font(.system(size: 9, weight: .medium))
                                        .foregroundStyle(.secondary)
                                }
                            }
                    }
                    if limit > 0 {
                        RuleMark(y: .value("Limit", limit))
                            .foregroundStyle(Color.red.opacity(0.55))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    }
                }
                .chartYScale(domain: 0...(Double(maxY) * 1.18))
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                        AxisGridLine().foregroundStyle(Color.primary.opacity(0.07))
                        AxisValueLabel().font(.system(size: 9))
                    }
                }
                .chartXAxis {
                    if range == 7 {
                        AxisMarks(values: .stride(by: .day)) { v in
                            AxisValueLabel(centered: true) {
                                if let d = v.as(Date.self) {
                                    Text(d.formatted(Date.FormatStyle(locale: Theme.locale).weekday(.abbreviated)).capitalizedFirst)
                                }
                            }
                            .font(.system(size: 9.5))
                        }
                    } else {
                        AxisMarks(values: .stride(by: .day, count: 7)) { v in
                            AxisValueLabel {
                                if let d = v.as(Date.self) {
                                    Text(d.formatted(Date.FormatStyle(locale: Theme.locale).day().month(.twoDigits)))
                                }
                            }
                            .font(.system(size: 9.5))
                        }
                    }
                }
                .frame(height: 118)
                }
            }
        }
    }

    private func barColor(_ d: DayStat, limit: Int, today: Date) -> Color {
        if limit > 0, d.count > limit { return .red.opacity(d.day == today ? 0.9 : 0.6) }
        return d.day == today ? .accentColor : .accentColor.opacity(0.4)
    }
}

/// Распределение стиков по часам суток + сводка по четвертям дня (как 6-часовые интервалы в официальном приложении).
struct HourlyChart: View {
    let hours: [Int]
    let days: Int

    private static let parts: [(String, String, Range<Int>)] = [
        ("Night", "moon.stars", 0..<6), ("Morning", "sunrise", 6..<12),
        ("Day", "sun.max", 12..<18), ("Evening", "sunset", 18..<24),
    ]

    var body: some View {
        let total = max(1, hours.reduce(0, +))
        let peak = hours.indices.max { hours[$0] < hours[$1] } ?? 0
        VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(0..<24, id: \.self) { h in
                    BarMark(x: .value("Hour", h), y: .value("Sticks", Double(hours[h]) / Double(days)), width: .fixed(8))
                        .foregroundStyle(h == peak && hours[h] > 0 ? Color.accentColor : Color.accentColor.opacity(0.4))
                        .cornerRadius(2)
                }
            }
            .chartXScale(domain: -0.5...23.5)
            .chartXAxis {
                AxisMarks(values: [0, 6, 12, 18]) { v in
                    AxisValueLabel { if let h = v.as(Int.self) { Text("\(h):00") } }
                        .font(.system(size: 9.5))
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine().foregroundStyle(Color.primary.opacity(0.07))
                    AxisValueLabel().font(.system(size: 9))
                }
            }
            .frame(height: 92)

            HStack(spacing: 6) {
                ForEach(Self.parts, id: \.0) { name, symbol, range in
                    let n = range.reduce(0) { $0 + hours[$1] }
                    VStack(spacing: 2) {
                        Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                        Text("\(Int((Double(n) / Double(total) * 100).rounded()))%")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        Text(name).font(.system(size: 9.5)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.04)))
                }
            }
            Text("Average sticks per hour over \(days) days · times are approximate")
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
        }
    }
}

// MARK: Показатели

struct StatsGrid: View {
    @EnvironmentObject var store: StickStore

    var body: some View {
        let packs = Double(store.monthCount) / Double(max(1, store.settings.sticksPerPack))
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                StatTile(symbol: "calendar", title: "Week", value: "\(store.weekCount)")
                StatTile(symbol: "calendar.badge.clock", title: "Month", value: "\(store.monthCount)")
                StatTile(symbol: "chart.line.uptrend.xyaxis", title: "Per day", value: store.weeklyAverage.ru(1))
            }
            GridRow {
                StatTile(symbol: "shippingbox", title: "Packs", value: packs.ru(1))
                StatTile(symbol: "banknote", title: "Spent", value: store.monthSpending.ru(0) + " " + store.settings.currency)
                StatTile(symbol: "tag", title: "Per stick", value: store.stickPrice.ru(1) + " " + store.settings.currency)
            }
        }
    }
}

struct StatTile: View {
    let symbol: String
    let title: String
    let value: String

    var body: some View {
        Card(padding: 9) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold))
                    Text(title).font(.system(size: 10.5))
                }
                .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
    }
}

// MARK: - Настройки

struct SettingsPane: View {
    @EnvironmentObject var store: StickStore
    @EnvironmentObject var device: IQOSDevice
    @EnvironmentObject var ui: UIState
    let close: () -> Void

    private static let pollOptions = [0, 1, 2, 5, 10, 15, 30, 60]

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
                Text("Settings").font(.system(size: 15, weight: .semibold))
                Spacer()
            }

            SettingsSection("Goal") {
                SettingsRow(symbol: "target", color: .red, title: "Daily limit",
                            subtitle: store.settings.dailyLimit == 0 ? "No limit" : nil) {
                    NumberStepper(value: $store.settings.dailyLimit, range: 0...60,
                                  display: store.settings.dailyLimit == 0 ? "—" : "\(store.settings.dailyLimit)")
                }
            }

            SettingsSection("Pack") {
                SettingsRow(symbol: "shippingbox.fill", color: .brown, title: "Sticks per pack") {
                    NumberStepper(value: $store.settings.sticksPerPack, range: 1...40, display: "\(store.settings.sticksPerPack)")
                }
                Divider().padding(.leading, 32)
                SettingsRow(symbol: "banknote.fill", color: .green, title: "Pack price") {
                    HStack(spacing: 4) {
                        TextField("", value: $store.settings.packPrice, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 72)
                        TextField("", text: $store.settings.currency)
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.center)
                            .frame(width: 34)
                            .help("Currency symbol")
                    }
                }
            }

            SettingsSection("Device") {
                SettingsRow(symbol: "sensor.tag.radiowaves.forward.fill", color: .blue, title: "Count sticks from the device",
                            subtitle: "Over USB or Bluetooth") {
                    Toggle("", isOn: $store.settings.autoCount).toggleStyle(.switch).controlSize(.small).labelsHidden()
                }
                Divider().padding(.leading, 32)
                SettingsRow(symbol: "arrow.triangle.2.circlepath", color: .teal, title: "Polling",
                            subtitle: store.settings.pollMinutes == 0 ? "Manual only" : "Every 2 min on the cable") {
                    Picker("", selection: $store.settings.pollMinutes) {
                        ForEach(Self.pollOptions, id: \.self) { m in
                            Text(m == 0 ? "Manual" : "\(m) min").tag(m)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                Divider().padding(.leading, 32)
                SettingsRow(symbol: "dot.radiowaves.left.and.right", color: .blue, title: "Bluetooth polling",
                            subtitle: store.settings.bluetoothPolling ? "Each connection may show a prompt" : "Only with the Refresh button") {
                    Toggle("", isOn: $store.settings.bluetoothPolling).toggleStyle(.switch).controlSize(.small).labelsHidden()
                }
                Divider().padding(.leading, 32)
                SettingsRow(symbol: "number", color: .indigo, title: "Counter",
                            subtitle: "Auto — \(store.activeCounterTag(in: device.lastReading))") {
                    Picker("", selection: $store.settings.counterTag) {
                        Text("Auto").tag("")
                        ForEach((device.lastReading?.counters ?? [:]).sorted { $0.key < $1.key }, id: \.key) { k, v in
                            Text("\(k) · \(v)").tag(k)
                        }
                        if !store.settings.counterTag.isEmpty, device.lastReading?.counters[store.settings.counterTag] == nil {
                            Text(store.settings.counterTag).tag(store.settings.counterTag)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if !store.settings.counterTag.isEmpty || store.settings.unitsPerStick != 1 {
                    Divider().padding(.leading, 32)
                    SettingsRow(symbol: "plusminus", color: .purple, title: "Units per stick") {
                        NumberStepper(value: $store.settings.unitsPerStick, range: 1...30, display: "\(store.settings.unitsPerStick)")
                    }
                }
                Divider().padding(.leading, 32)
                HStack(spacing: 14) {
                    Button { NSWorkspace.shared.open(IQOSDevice.logURL) } label: {
                        Label("Device log", systemImage: "doc.text.magnifyingglass")
                    }
                    .buttonStyle(PillButtonStyle(color: .indigo))
                    Spacer()
                    if device.isRemembered {
                        Button("Forget device", action: device.forget)
                            .buttonStyle(LinkButtonStyle(color: .secondary))
                    }
                }
                .padding(.vertical, 9)
            }

            SettingsSection("Notifications") {
                SettingsRow(symbol: "bell.badge.fill", color: .orange, title: "Limit",
                            subtitle: "Almost there and over the limit") {
                    Toggle("", isOn: $store.settings.notifyLimit).toggleStyle(.switch).controlSize(.small).labelsHidden()
                }
                Divider().padding(.leading, 32)
                SettingsRow(symbol: "trophy.fill", color: .yellow, title: "Achievements",
                            subtitle: "When you unlock one") {
                    Toggle("", isOn: $store.settings.notifyAchievements).toggleStyle(.switch).controlSize(.small).labelsHidden()
                }
                Divider().padding(.leading, 32)
                SettingsRow(symbol: "battery.25", color: .red, title: "Low battery",
                            subtitle: "Battery is read over Bluetooth") {
                    Toggle("", isOn: $store.settings.notifyBattery).toggleStyle(.switch).controlSize(.small).labelsHidden()
                }
                if store.settings.notifyBattery {
                    Divider().padding(.leading, 32)
                    SettingsRow(symbol: "percent", color: .pink, title: "Battery threshold") {
                        NumberStepper(value: $store.settings.batteryThreshold, range: 5...50, step: 5,
                                      display: "\(store.settings.batteryThreshold)%")
                    }
                }
                if ui.notificationsDenied, store.settings.notifyLimit || store.settings.notifyBattery {
                    Divider().padding(.leading, 32)
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("Blocked in macOS").foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Button("Open…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                        }
                        .buttonStyle(LinkButtonStyle())
                    }
                    .font(.system(size: 11))
                    .padding(.vertical, 8)
                }
            }
            .onAppear {
                Notifier.authorizationStatus { ui.notificationsDenied = $0 == .denied }
            }

            SettingsSection("App") {
                SettingsRow(symbol: "menubar.rectangle", color: .blue, title: "Time in the menu bar",
                            subtitle: "Time since your last stick") {
                    Toggle("", isOn: $store.settings.menuBarSinceLast).toggleStyle(.switch).controlSize(.small).labelsHidden()
                }
                Divider().padding(.leading, 32)
                SettingsRow(symbol: "power", color: .gray, title: "Launch at login") {
                    Toggle("", isOn: $ui.launchAtLogin).toggleStyle(.switch).controlSize(.small).labelsHidden()
                        .onChange(of: ui.launchAtLogin) { on in
                            do {
                                if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            } catch {
                                ui.launchAtLogin = SMAppService.mainApp.status == .enabled
                            }
                        }
                }
                Divider().padding(.leading, 32)
                HStack(spacing: 14) {
                    Button(action: exportCSV) {
                        Label("Export CSV…", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(PillButtonStyle(color: .teal))
                    Spacer()
                    Button("Delete all sticks…", role: .destructive) { ui.confirmReset = true }
                        .buttonStyle(LinkButtonStyle(color: .red))
                }
                .padding(.vertical, 9)
            }
            .confirmationDialog("Delete all sticks?", isPresented: $ui.confirmReset) {
                Button("Delete", role: .destructive, action: store.resetAll)
            } message: {
                Text("This cannot be undone.")
            }

            Text("Your data stays on this Mac.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
        }
    }

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "sticks.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            try? store.csv.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            Card(padding: 0) {
                VStack(alignment: .leading, spacing: 0) { content }
                    .padding(.horizontal, 10)
            }
        }
    }
}

struct SettingsRow<Control: View>: View {
    let symbol: String
    let color: Color
    let title: String
    var subtitle: String?
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(color.gradient))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5))
                if let subtitle {
                    Text(subtitle).font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            control
        }
        .padding(.vertical, 7)
    }
}

/// Значение с кнопками «−/+».
struct NumberStepper: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step: Int = 1
    let display: String

    var body: some View {
        HStack(spacing: 6) {
            Text(display)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .frame(minWidth: 22, alignment: .trailing)
            Stepper("", value: $value, in: range, step: step).labelsHidden()
        }
    }
}

// MARK: - Вспомогательное

func formatMinutes(_ m: Int) -> String {
    if m < 60 { return "\(m) min" }
    let h = m / 60, r = m % 60
    if h < 24 { return r == 0 ? "\(h) h" : "\(h) h \(r) min" }
    return "\(h / 24) d \(h % 24) h"
}

/// Компактно для узких мест: 42 мин, 12 ч 50 м, 3 д 4 ч.
func formatShort(_ m: Int) -> String {
    if m < 60 { return "\(m) min" }
    let h = m / 60, r = m % 60
    if h < 24 { return r == 0 ? "\(h) h" : "\(h) h \(r) m" }
    return "\(h / 24) d \(h % 24) h"
}

/// Короткая запись для строки меню: 42м, 1ч05, 2д.
func formatCompact(_ m: Int) -> String {
    if m < 60 { return "\(m)m" }
    if m < 24 * 60 { return "\(m / 60)h\(String(format: "%02d", m % 60))" }
    return "\(m / 1440)d"
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Состояние интерфейса (вместо @State — его макрос недоступен без полного Xcode).
@MainActor
final class UIState: ObservableObject {
    enum Screen: Hashable { case main, settings, history, achievements }
    @Published var screen: Screen = .main
    @Published var notificationsDenied = false
    // История
    @Published var historyMonth = Date()
    @Published var selectedDay = Date()
    @Published var editing: Date?   // какая отметка сейчас редактируется
    @Published var adding = false   // добавляется новая отметка
    @Published var draftTime = Date()

    func openHistory(today: Date) {
        historyMonth = today
        selectedDay = today
        cancelEditing()
        screen = .history
    }

    func startEditing(_ d: Date) {
        adding = false
        draftTime = d
        editing = d
    }

    /// Новая отметка: сегодня — текущее время, в прошлые дни — полдень.
    func startAdding(on day: Date, now: Date, isToday: Bool) {
        editing = nil
        draftTime = isToday ? now : Calendar.current.startOfDay(for: day).addingTimeInterval(12 * 3600)
        adding = true
    }

    func cancelEditing() {
        editing = nil
        adding = false
    }
    @Published var range = 7
    @Published var chartMode = 0 // 0 — по дням, 1 — по часам
    @Published var confirmReset = false
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
}
