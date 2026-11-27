import StickCore
import Foundation
import SwiftUI
import WidgetKit

struct TrackerSettings: Codable, Equatable {
    var dailyLimit: Int = 15        // 0 — без лимита
    var packPrice: Double = 110     // цена пачки, ₴
    var sticksPerPack: Int = 20
    var autoCount: Bool = true      // считать стики по затяжкам с устройства
    var unitsPerStick: Int = 1      // на сколько вырастает счётчик за один стик (у C0-1E/C9-20 — на 1)
    var pollMinutes: Int = 10       // как часто опрашивать устройство
    var bluetoothPolling: Bool = false // опрашивать по Bluetooth автоматически (каждое подключение может вызывать запрос)
    var counterTag: String = ""     // какой счётчик считать («адрес-тег»); "" — авто (C9-8E)
    var menuBarSinceLast: Bool = true // показывать в строке меню время с последнего стика
    var notifyLimit: Bool = true      // уведомлять о приближении к лимиту и его превышении
    var notifyBattery: Bool = true    // уведомлять о низком заряде устройства
    var batteryThreshold: Int = 20    // порог «низкого» заряда, %
    var notifyAchievements: Bool = true // уведомлять о новых достижениях
    var currency: String = "₴"        // знак валюты для цен и расходов

    init() {}
    // Новые поля могут отсутствовать в старом файле — берём значения по умолчанию.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TrackerSettings()
        dailyLimit = try c.decodeIfPresent(Int.self, forKey: .dailyLimit) ?? d.dailyLimit
        packPrice = try c.decodeIfPresent(Double.self, forKey: .packPrice) ?? d.packPrice
        sticksPerPack = try c.decodeIfPresent(Int.self, forKey: .sticksPerPack) ?? d.sticksPerPack
        autoCount = try c.decodeIfPresent(Bool.self, forKey: .autoCount) ?? d.autoCount
        unitsPerStick = try c.decodeIfPresent(Int.self, forKey: .unitsPerStick) ?? d.unitsPerStick
        pollMinutes = try c.decodeIfPresent(Int.self, forKey: .pollMinutes) ?? d.pollMinutes
        bluetoothPolling = try c.decodeIfPresent(Bool.self, forKey: .bluetoothPolling) ?? d.bluetoothPolling
        counterTag = try c.decodeIfPresent(String.self, forKey: .counterTag) ?? d.counterTag
        menuBarSinceLast = try c.decodeIfPresent(Bool.self, forKey: .menuBarSinceLast) ?? d.menuBarSinceLast
        notifyLimit = try c.decodeIfPresent(Bool.self, forKey: .notifyLimit) ?? d.notifyLimit
        notifyBattery = try c.decodeIfPresent(Bool.self, forKey: .notifyBattery) ?? d.notifyBattery
        batteryThreshold = try c.decodeIfPresent(Int.self, forKey: .batteryThreshold) ?? d.batteryThreshold
        notifyAchievements = try c.decodeIfPresent(Bool.self, forKey: .notifyAchievements) ?? d.notifyAchievements
        currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? d.currency
    }
}

/// Last known counter of one holder (keyed by its serial number). Same format as `iqos_cli`.
struct HolderState: Codable, Equatable {
    var tag: String
    var total: Int
    var date: Date
}

private struct StoredData: Codable {
    var events: [Date] = []
    var settings = TrackerSettings()
    var lastPuffTotal: Int?
    var lastCounterTag: String?
    var pendingPuffs: Int = 0
    var autoEvents: [Date] = []
    var lastCounters: [String: Int] = [:]
    var lastCounterDate: Date?
    var achievements: [String: Date] = [:]
    var holders: [String: HolderState] = [:]

    init(events: [Date], settings: TrackerSettings, lastPuffTotal: Int?, lastCounterTag: String?, pendingPuffs: Int, autoEvents: [Date]) {
        self.events = events; self.settings = settings
        self.lastPuffTotal = lastPuffTotal; self.lastCounterTag = lastCounterTag
        self.pendingPuffs = pendingPuffs; self.autoEvents = autoEvents
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        events = try c.decodeIfPresent([Date].self, forKey: .events) ?? []
        settings = try c.decodeIfPresent(TrackerSettings.self, forKey: .settings) ?? TrackerSettings()
        lastPuffTotal = try c.decodeIfPresent(Int.self, forKey: .lastPuffTotal)
        lastCounterTag = try c.decodeIfPresent(String.self, forKey: .lastCounterTag)
        pendingPuffs = try c.decodeIfPresent(Int.self, forKey: .pendingPuffs) ?? 0
        autoEvents = try c.decodeIfPresent([Date].self, forKey: .autoEvents) ?? []
        lastCounters = try c.decodeIfPresent([String: Int].self, forKey: .lastCounters) ?? [:]
        lastCounterDate = try c.decodeIfPresent(Date.self, forKey: .lastCounterDate)
        achievements = try c.decodeIfPresent([String: Date].self, forKey: .achievements) ?? [:]
        holders = try c.decodeIfPresent([String: HolderState].self, forKey: .holders) ?? [:]
    }
}

struct DayStat: Identifiable {
    let day: Date
    let count: Int
    var id: Date { day }
}

@MainActor
final class StickStore: ObservableObject {
    @Published private(set) var events: [Date] = []
    @Published var settings = TrackerSettings() {
        didSet {
            guard settings != oldValue else { return }
            save()
            if !isDemo, (settings.notifyLimit && !oldValue.notifyLimit) || (settings.notifyBattery && !oldValue.notifyBattery) {
                Notifier.requestAccess()
            }
        }
    }
    /// Обновляется раз в минуту, чтобы счётчики «сегодня» и «с последнего» не залипали.
    @Published private(set) var now = Date()
    /// Последний известный общий счётчик затяжек устройства и затяжки, ещё не превращённые в стики.
    @Published private(set) var lastPuffTotal: Int?
    @Published private(set) var pendingPuffs = 0
    private var lastCounterTag: String?
    /// Значения всех счётчиков при прошлом чтении — чтобы смена счётчика не сбивала отсчёт.
    private var lastCounters: [String: Int] = [:]
    /// Когда выбранный счётчик был прочитан в прошлый раз — между этим моментом и текущим чтением и были выкурены новые стики.
    private var lastCounterDate: Date?
    /// Counter baseline per holder serial: switching holders doesn't produce phantom sticks.
    private var holders: [String: HolderState] = [:]
    /// Отметки, добавленные автоматически по данным устройства.
    @Published private(set) var autoEvents: [Date] = []

    let device: IQOSDevice
    private var lastSyncAttempt: Date?
    private let isDemo: Bool
    /// Последний удалённый стик — чтобы его можно было вернуть.
    @Published private(set) var lastDeleted: (date: Date, wasAuto: Bool)?
    /// Когда получено каждое достижение (id → дата).
    @Published private(set) var unlocked: [String: Date] = [:]
    /// Когда последний раз предупреждали о заряде — не чаще раза в 6 часов.
    private var lastBatteryWarning: Date?

    private let fileURL: URL
    private var timer: Timer?
    /// Неделя с понедельника, как принято у нас, независимо от региона системы.
    private var cal: Calendar {
        var c = Calendar.current
        c.firstWeekday = 2
        c.minimumDaysInFirstWeek = 4
        return c
    }

    /// demo: true — демо-данные во временном файле, без устройства и опроса (для снимков интерфейса).
    init(demo: Bool = false) {
        isDemo = demo
        device = IQOSDevice(demo: demo)
        if demo {
            fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("sticktracker-demo.json")
            seedDemo()
            return
        }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StickTracker", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("data.json")
        load()
        exportForWidget()
        device.onReading = { [weak self] r in
            Task { @MainActor in
                guard let self else { return }
                let before = self.todayCount
                self.applyDevice(r)
                self.notifyLimitIfCrossed(from: before)
                self.notifyBatteryIfLow(case: r.caseBattery ?? r.battery, holder: nil)
            }
        }
        if settings.notifyLimit || settings.notifyBattery { Notifier.requestAccess() }
        NotificationCenter.default.addObserver(forName: AppDelegate.urlNotification, object: nil, queue: .main) { [weak self] n in
            guard let url = n.object as? URL else { return }
            Task { @MainActor in self?.handleLink(url) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let dayChanged = !self.cal.isDate(self.now, inSameDayAs: Date())
                self.now = Date()
                if dayChanged { self.refreshAchievements() } // вчерашний день завершён — его можно засчитать
                self.pollDeviceIfDue()
            }
        }
        pollDeviceIfDue()
    }

    /// Тяжёлый случай для проверки вёрстки: лимит превышен, последний стик давно, длинные значения.
    func seedStress() {
        guard isDemo else { return }
        events.removeAll(); autoEvents.removeAll()
        let today = cal.startOfDay(for: Date())
        for k in 0..<18 { events.append(today.addingTimeInterval(60 + Double(k) * 120)) } // 18 стиков за ночь
        autoEvents = Array(events.prefix(9))
        for d in 1...40 {
            let day = cal.date(byAdding: .day, value: -d, to: today)!
            for k in 0..<(18 + d % 9) { events.append(day.addingTimeInterval(7 * 3600 + Double(k) * 2700)) }
        }
        events.sort()
        settings.packPrice = 1234.5
        settings.sticksPerPack = 20
        now = today.addingTimeInterval(13 * 3600 + 25 * 60)
    }

    private func seedDemo() {
        let today = cal.startOfDay(for: Date())
        let perDay = [11, 14, 9, 13, 16, 12, 10, 15, 13, 8, 12, 14, 17, 11, 9, 13, 12, 10, 14, 16, 12, 11, 13, 9, 15, 12, 10, 13, 14]
        for (i, n) in perDay.enumerated() {
            guard let day = cal.date(byAdding: .day, value: -(perDay.count - i), to: today) else { continue }
            for k in 0..<n { events.append(day.addingTimeInterval(8 * 3600 + Double(k) * 3600)) }
        }
        let now = Date()
        for m in [400, 330, 260, 190, 120, 85, 42] { events.append(now.addingTimeInterval(-Double(m) * 60)) }
        events.sort()
        settings.packPrice = 125
    }

    // MARK: действия

    func addStick() {
        let before = todayCount
        events.append(Date())
        now = Date()
        save()
        notifyLimitIfCrossed(from: before)
    }

    /// Действие из виджета или утилиты `sticks`. Двойной клик «+» за 5 секунд не даёт двух отметок.
    func handleLink(_ url: URL) {
        let at = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "at" }?.value
            .flatMap { ISO8601DateFormatter().date(from: $0) }
        switch url.host {
        case "add":
            if let at {
                addEvent(at: at)
            } else {
                if let last = events.last, Date().timeIntervalSince(last) < 5 { return }
                addStick()
            }
        case "undo":
            undoLast()
        case "open":
            AppDelegate.openPanel()
        default: break
        }
    }

    func undoLast() {
        guard let last = events.popLast() else { return }
        autoEvents.removeAll { $0 == last }
        save()
    }

    /// Добавить стик задним числом.
    func addEvent(at date: Date) {
        events.append(date)
        events.sort()
        now = Date()
        save()
    }

    func removeEvent(_ date: Date) {
        guard let i = events.firstIndex(of: date) else { return }
        events.remove(at: i)
        let wasAuto = autoEvents.contains(date)
        autoEvents.removeAll { $0 == date }
        lastDeleted = (date, wasAuto)
        save()
    }

    func restoreDeleted() {
        guard let d = lastDeleted else { return }
        events.append(d.date)
        events.sort()
        if d.wasAuto { autoEvents.append(d.date) }
        lastDeleted = nil
        save()
    }

    func dismissDeleted() { lastDeleted = nil }

    /// Поправить время отметки (автоотметка остаётся автоотметкой).
    func moveEvent(_ old: Date, to new: Date) {
        guard old != new, let i = events.firstIndex(of: old) else { return }
        events[i] = new
        events.sort()
        if let j = autoEvents.firstIndex(of: old) { autoEvents[j] = new }
        save()
    }

    /// Отметки за конкретный день, по времени.
    func events(onDayOf day: Date) -> [Date] {
        events.filter { cal.isDate($0, inSameDayAs: day) }
    }

    /// Начало месяца и дни сетки календаря (с понедельника; nil — пустая клетка).
    func monthGrid(for month: Date) -> [Date?] {
        guard let interval = cal.dateInterval(of: .month, for: month) else { return [] }
        let first = interval.start
        let lead = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        let days = cal.range(of: .day, in: .month, for: first)?.count ?? 30
        var out: [Date?] = Array(repeating: nil, count: lead)
        for d in 0..<days { out.append(cal.date(byAdding: .day, value: d, to: first)) }
        while out.count % 7 != 0 { out.append(nil) }
        return out
    }

    func startOfMonth(_ d: Date) -> Date { cal.dateInterval(of: .month, for: d)?.start ?? d }
    func addMonths(_ n: Int, to d: Date) -> Date { cal.date(byAdding: .month, value: n, to: d) ?? d }
    func isSameDay(_ a: Date, _ b: Date) -> Bool { cal.isDate(a, inSameDayAs: b) }
    func startOfDay(_ d: Date) -> Date { cal.startOfDay(for: d) }

    // MARK: достижения

    var achievementEngine: AchievementEngine {
        AchievementEngine(events: events, limit: settings.dailyLimit, stickPrice: stickPrice, now: now, cal: cal, currency: settings.currency)
    }

    /// Достижения: сначала полученные (новые выше), затем — по близости к цели.
    var achievements: [Achievement] {
        achievementEngine.all.sorted { a, b in
            switch (unlocked[a.id], unlocked[b.id]) {
            case let (x?, y?): return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.progress > b.progress
            }
        }
    }

    /// Запоминаем новые достижения. Получены один раз — остаются навсегда.
    func refreshAchievements() {
        let fresh = achievementEngine.all.filter { $0.done && unlocked[$0.id] == nil }
        guard !fresh.isEmpty else { return }
        let firstRun = unlocked.isEmpty
        for a in fresh { unlocked[a.id] = Date() }
        saveQuietly()
        guard !isDemo, settings.notifyAchievements else { return }
        if fresh.count == 1, let a = fresh.first {
            Notifier.post(id: "achievement-\(a.id)", title: "🏆 \(a.title)", body: a.detail)
        } else {
            Notifier.post(id: "achievements", title: "🏆 \(fresh.count) new achievements",
                          body: firstRun ? "From your history so far: " + fresh.map(\.title).joined(separator: ", ")
                                         : fresh.map(\.title).joined(separator: ", "))
        }
    }

    /// Сохранение без повторного пересчёта достижений.
    private func saveQuietly() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted]
        var stored = StoredData(events: events, settings: settings, lastPuffTotal: lastPuffTotal, lastCounterTag: lastCounterTag, pendingPuffs: pendingPuffs, autoEvents: autoEvents)
        stored.lastCounters = lastCounters
        stored.lastCounterDate = lastCounterDate
        stored.holders = holders
        stored.achievements = unlocked
        if !isDemo, let data = try? enc.encode(stored) { try? data.write(to: fileURL, options: .atomic) }
    }

    // MARK: уведомления

    /// Предупреждаем один раз, когда счёт за сегодня переходит порог: «осталось 2», «лимит», «превышен».
    private func notifyLimitIfCrossed(from before: Int) {
        guard !isDemo, settings.notifyLimit, settings.dailyLimit > 0 else { return }
        let limit = settings.dailyLimit, after = todayCount
        guard after > before else { return }
        if before <= limit, after > limit {
            Notifier.post(id: "limit", title: "Limit exceeded",
                          body: "Already \(after) of \(limit) today. Maybe take a break?")
        } else if before < limit, after >= limit {
            Notifier.post(id: "limit", title: "Daily limit reached",
                          body: "\(after) of \(limit) sticks.")
        } else if limit > 3, before < limit - 2, after >= limit - 2 {
            Notifier.post(id: "limit", title: "Almost at your limit",
                          body: "\(limit - after) of \(limit) left for today.")
        }
    }

    private func notifyBatteryIfLow(case caseLevel: Int?, holder: Int?) {
        guard !isDemo, settings.notifyBattery else { return }
        let low = [("Case", caseLevel), ("Holder", holder)].compactMap { name, v in
            v.flatMap { $0 <= settings.batteryThreshold ? "\(name) \($0)%" : nil }
        }
        guard !low.isEmpty else { return }
        if let last = lastBatteryWarning, Date().timeIntervalSince(last) < 6 * 3600 { return }
        lastBatteryWarning = Date()
        Notifier.post(id: "battery", title: "IQOS battery low", body: low.joined(separator: ", ") + ". Put it on charge.")
    }

    func resetAll() {
        events.removeAll()
        autoEvents.removeAll()
        pendingPuffs = 0
        save()
    }

    /// Какой счётчик используется для подсчёта (с учётом «авто»).
    func activeCounterTag(in r: IQOSDevice.Reading?) -> String {
        if !settings.counterTag.isEmpty { return settings.counterTag }
        // Проверено на ILUMA i PRIME: C9-8E (держатель) растёт на 1 только за выкуренный стик.
        // C0-1E и C9-20 растут ещё и от пробуждения/извлечения держателя — для подсчёта не годятся.
        // Если держатель не ответил (не в чехле), счётчика в чтении нет — тогда пропускаем, не переключаясь.
        if r?.counters["C9-8E"] != nil || r == nil { return "C9-8E" }
        // Другие модели ILUMA могут отдавать этот счётчик по другому адресу.
        return r?.counters.keys.filter { $0.hasSuffix("-8E") }.sorted().first ?? "C9-8E"
    }

    /// Новые данные с устройства: превращаем прирост выбранного счётчика в стики.
    func applyDevice(_ r: IQOSDevice.Reading) {
        let previous = lastCounters
        lastCounters.merge(r.counters) { _, new in new }
        let tag = activeCounterTag(in: r)
        guard let total = r.counters[tag] else { save(); return } // holder not in the case
        defer { save() }

        // Each holder has its own lifetime counter, so the baseline is kept per holder serial.
        var baseTotal: Int?, baseDate: Date?, newHolder = false
        if let serial = r.holderSerial {
            if let h = holders[serial] {
                if h.tag == tag { baseTotal = h.total; baseDate = h.date }
            } else if holders.isEmpty && lastCounterTag == tag {
                // First reading with a serial: the existing single-counter state belongs to this holder.
                baseTotal = lastPuffTotal; baseDate = lastCounterDate
            } else {
                newHolder = true
            }
            holders[serial] = HolderState(tag: tag, total: total, date: r.date)
        } else if lastCounterTag == tag {
            baseTotal = lastPuffTotal; baseDate = lastCounterDate
        } else {
            // The counter changed (manual choice): start from its value at the previous reading, if known.
            baseTotal = previous[tag]; baseDate = lastCounterDate
        }
        lastCounterTag = tag
        lastPuffTotal = total
        lastCounterDate = r.date
        pendingPuffs = 0

        guard settings.autoCount, !newHolder, let last = baseTotal, total >= last else { return }
        let newSticks = (total - last) / max(1, settings.unitsPerStick)
        guard newSticks > 0 else { return }
        // The device doesn't say when the sticks were smoked, only that it happened between two readings.
        for d in stamps(count: newSticks, from: baseDate, to: r.date) {
            events.append(d)
            autoEvents.append(d)
        }
        events.sort()
        now = Date()
    }

    /// Когда, вероятнее всего, были выкурены `count` стиков между двумя чтениями.
    /// До 3 ч — равномерно. Дольше (ночь, день без кабеля) — по вашему обычному распорядку:
    /// по профилю «стики по часам» за 30 дней. Без истории или без начала промежутка — на момент чтения.
    func stamps(count: Int, from start: Date?, to end: Date) -> [Date] {
        guard count > 0 else { return [] }
        let atEnd = (0..<count).map { end.addingTimeInterval(Double($0 - count + 1)) } // разные метки времени
        guard let start, end > start else { return atEnd }
        let gap = end.timeIntervalSince(start)
        if gap <= 3 * 3600 {
            return (0..<count).map { start.addingTimeInterval(gap * (Double($0) + 0.5) / Double(count)) }
        }
        let profile = hourlyProfile(before: start)
        guard profile.reduce(0, +) > 0 else { return atEnd }
        // Вес каждой минуты промежутка = доля стиков в этот час суток (плюс немного, чтобы «пустые» часы не были невозможны).
        let total = profile.reduce(0, +)
        let floor = total / 24 * 0.03
        let minutes = Int(gap / 60)
        var cumulative = [Double](); cumulative.reserveCapacity(minutes)
        var acc = 0.0
        for m in 0..<minutes {
            acc += profile[cal.component(.hour, from: start.addingTimeInterval(Double(m) * 60))] + floor
            cumulative.append(acc)
        }
        // Стик i — в точке, где накопленный вес достигает (i + 0.5)/count.
        var out: [Date] = []
        var m = 0
        for i in 0..<count {
            let target = acc * (Double(i) + 0.5) / Double(count)
            while m < minutes - 1 && cumulative[m] < target { m += 1 }
            let d = start.addingTimeInterval(Double(m) * 60 + 30)
            out.append(out.last.map { max(d, $0.addingTimeInterval(60)) } ?? d)
        }
        return out.map { min($0, end) }
    }

    /// Сколько стиков приходится на каждый час суток за 30 дней до `date`.
    private func hourlyProfile(before date: Date) -> [Double] {
        let from = date.addingTimeInterval(-30 * 86400)
        var out = [Double](repeating: 0, count: 24)
        for e in events where e >= from && e < date { out[cal.component(.hour, from: e)] += 1 }
        return out
    }

    func syncDeviceNow() {
        lastSyncAttempt = Date()
        device.sync()
    }

    private func pollDeviceIfDue() {
        guard !isDemo, settings.pollMinutes > 0, !device.isBusy else { return }
        // По кабелю — всегда; по Bluetooth — только если включено (иначе только по кнопке «Обновить»).
        guard device.usbAttached || (settings.bluetoothPolling && device.isRemembered) else { return }
        // По кабелю опрос дешёвый — чаще (не реже раза в 2 мин), чтобы время стиков было точнее.
        let minutes = device.usbAttached ? min(settings.pollMinutes, 2) : settings.pollMinutes
        if let last = lastSyncAttempt, Date().timeIntervalSince(last) < Double(minutes) * 60 { return }
        syncDeviceNow()
    }

    /// Сколько стиков приходится на каждый час суток за последние `days` дней.
    func hourly(days: Int) -> [Int] {
        let start = cal.date(byAdding: .day, value: -(days - 1), to: cal.startOfDay(for: now)) ?? now
        var out = [Int](repeating: 0, count: 24)
        for e in events where e >= start { out[cal.component(.hour, from: e)] += 1 }
        return out
    }

    func isAuto(_ d: Date) -> Bool { autoEvents.contains(d) }

    // MARK: статистика

    var todayCount: Int { count(onDayOf: now) }

    func count(onDayOf date: Date) -> Int {
        events.lazy.filter { self.cal.isDate($0, inSameDayAs: date) }.count
    }

    func count(since start: Date) -> Int { events.lazy.filter { $0 >= start }.count }

    var weekCount: Int { count(since: cal.dateInterval(of: .weekOfYear, for: now)?.start ?? now) }
    var monthCount: Int { count(since: cal.dateInterval(of: .month, for: now)?.start ?? now) }

    var lastStick: Date? { events.last }

    /// Последние `days` дней, включая сегодня.
    func daily(days: Int) -> [DayStat] {
        let today = cal.startOfDay(for: now)
        return (0..<days).reversed().compactMap { offset in
            guard let d = cal.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return DayStat(day: d, count: count(onDayOf: d))
        }
    }

    /// Среднее в день за последние 7 дней (считая только дни с начала учёта).
    var weeklyAverage: Double {
        guard let first = events.first else { return 0 }
        let today = cal.startOfDay(for: now)
        let trackedDays = (cal.dateComponents([.day], from: cal.startOfDay(for: first), to: today).day ?? 0) + 1
        let days = max(1, min(7, trackedDays))
        let start = cal.date(byAdding: .day, value: -(days - 1), to: today) ?? today
        return Double(count(since: start)) / Double(days)
    }

    /// Средний интервал между стиками сегодня.
    var averageIntervalToday: TimeInterval? { averageInterval(days: 1) }

    /// Средний интервал между соседними стиками за последние `days` дней.
    /// Считаются только промежутки внутри одного дня — ночной перерыв не искажает среднее.
    func averageInterval(days: Int) -> TimeInterval? {
        let start = cal.date(byAdding: .day, value: -(days - 1), to: cal.startOfDay(for: now)) ?? now
        let recent = events.filter { $0 >= start }
        var total: TimeInterval = 0, n = 0
        for (a, b) in zip(recent, recent.dropFirst()) where cal.isDate(a, inSameDayAs: b) {
            total += b.timeIntervalSince(a); n += 1
        }
        return n > 0 ? total / Double(n) : nil
    }

    var stickPrice: Double { settings.sticksPerPack > 0 ? settings.packPrice / Double(settings.sticksPerPack) : 0 }
    var monthSpending: Double { Double(monthCount) * stickPrice }
    var totalCount: Int { events.count }

    var csv: String {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        return "timestamp\n" + events.map { f.string(from: $0) }.joined(separator: "\n") + "\n"
    }

    // MARK: хранение

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let stored = try? dec.decode(StoredData.self, from: data) {
            events = stored.events.sorted()
            settings = stored.settings
            lastPuffTotal = stored.lastPuffTotal
            lastCounterTag = stored.lastCounterTag
            lastCounters = stored.lastCounters
            lastCounterDate = stored.lastCounterDate
            holders = stored.holders
            pendingPuffs = stored.pendingPuffs
            autoEvents = stored.autoEvents
            unlocked = stored.achievements
        }
    }

    private func save() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted]
        var stored = StoredData(events: events, settings: settings, lastPuffTotal: lastPuffTotal, lastCounterTag: lastCounterTag, pendingPuffs: pendingPuffs, autoEvents: autoEvents)
        stored.lastCounters = lastCounters
        stored.lastCounterDate = lastCounterDate
        stored.holders = holders
        stored.achievements = unlocked
        if let data = try? enc.encode(stored) {
            try? data.write(to: fileURL, options: .atomic)
        }
        if !isDemo { exportForWidget(); refreshAchievements() }
    }

    /// Данные для виджета рабочего стола: отметки за 35 дней и настройки — виджет сам считает «сегодня».
    private func exportForWidget() {
        let since = cal.date(byAdding: .day, value: -35, to: cal.startOfDay(for: Date())) ?? Date()
        let snap = WidgetSnapshot(events: events.filter { $0 >= since }, dailyLimit: settings.dailyLimit,
                                  packPrice: settings.packPrice, sticksPerPack: settings.sticksPerPack, updated: Date(),
                                  currency: settings.currency)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(snap),
              (try? Data(contentsOf: WidgetSnapshot.url)) != data else { return }
        try? data.write(to: WidgetSnapshot.url, options: .atomic)
        WidgetCenter.shared.reloadAllTimelines()
    }
}
