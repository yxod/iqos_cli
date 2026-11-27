import StickCore
import Foundation

/// Проверка разбора протокола на эталонных кадрах (запуск: StickTracker --selftest).
enum SelfTest {
    static func run() -> Bool {
        var ok = true
        func check(_ cond: Bool, _ name: String) { print(cond ? "OK   " : "FAIL ", name); ok = ok && cond }

        let req = SCP.telemetryCommandAlt
        // Реальный ответ ILUMA i PRIME по USB на команду с адресом 0xC0.
        let prime: [UInt8] = [0x00, 0xC0, 0x90, 0x2A, 0x01, 0x01, 0x00, 0x00, 0x00, 0x00, 0xE2, 0x0D, 0x00, 0x1E,
                              0x01, 0x00, 0x00, 0x00, 0xA6, 0x02, 0x00, 0x1D, 0x02, 0x00, 0x00, 0x00, 0x4F, 0x04,
                              0x00, 0x17, 0x03, 0x00, 0x00, 0x00, 0x5A, 0x00, 0x00, 0x18, 0x04, 0x00, 0x00, 0x00,
                              0x07, 0x00, 0x00, 0x14, 0xDE, 0x8D]
        check(SCP.isValid(prime) && SCP.matches(command: SCP.telemetryCommand, response: prime), "ответ ILUMA i PRIME")
        let pc = SCP.telemetryCounters(prime) ?? [:]
        check(pc == [0x1E: 3554, 0x1D: 678, 0x17: 1103, 0x18: 90, 0x14: 7], "счётчики PRIME")
        let resp: [UInt8] = [0x00, 0x08, 0x90, 0x22, 0x01, 0x01, 0x00, 0x00, 0x00, 0x00, 0x0d, 0x05, 0x00, 0x8e,
                             0x01, 0x00, 0x00, 0x00, 0x6c, 0x04, 0x00, 0x20, 0x02, 0x00, 0x00, 0x00, 0x32, 0x04,
                             0x00, 0x17, 0x03, 0x00, 0x00, 0x00, 0x18, 0x00, 0x00, 0x18, 0xb2, 0x28]
        check(SCP.isValid(req), "CRC-16 команды телеметрии")
        check(SCP.isValid(resp), "CRC-16 ответа телеметрии")
        check(SCP.isValid([0x00, 0xC0, 0x00, 0x21, 0xE7]), "CRC-8 короткой команды")
        check(SCP.matches(command: req, response: resp), "ответ соответствует команде")
        var bad = resp; bad[10] ^= 1
        check(!SCP.isValid(bad), "испорченный кадр отклоняется")
        let c = SCP.telemetryCounters(resp) ?? [:]
        check(c[0x8E] == 1293 && c[0x20] == 1132 && c[0x17] == 1074 && c[0x18] == 24, "счётчики: \(c.sorted { $0.key < $1.key })")

        // Bluetooth: тот же кадр в трёх уведомлениях по 20 байт (первый байт — сколько осталось).
        let body = Array(resp.dropFirst())
        var asm = BLEFrameAssembler()
        let parts: [[UInt8]] = [[2] + body[0..<19], [1] + body[19..<38], [0] + body[38...]]
        var out: [UInt8]?
        for p in parts { out = asm.push(p) ?? out }
        check(out == resp, "сборка BLE-уведомлений")
        var asm2 = BLEFrameAssembler()
        check(asm2.push(resp) == resp, "BLE: кадр целиком")

        // USB: упаковка и распаковка.
        let rep = USBFraming.encode(SCP.telemetryCommandAlt) ?? []
        check(rep.count == 64 && Array(rep[0..<9]) == [0x3f, 0x07, 0xc9, 0x10, 0x02, 0x01, 0x01, 0x75, 0xd6], "USB: упаковка команды")
        var usbIn = [UInt8](repeating: 0, count: 64)
        usbIn[0] = 0x3F; usbIn[1] = UInt8(body.count)
        usbIn.replaceSubrange(2..<(2 + body.count), with: body)
        var col = USBFraming.Collector()
        check(col.push(usbIn) == resp, "USB: распаковка ответа")
        var idle = [UInt8](repeating: 0, count: 64); idle[0] = 0x3F; idle[1] = 1
        check(col.push(idle) == nil, "USB: пустой отчёт пропускается")
        // Сегментированный ответ: 2 части по 61 байт максимум.
        let seg1 = [0x40, UInt8(20 + 1), 0x81] + body[0..<20] + [UInt8](repeating: 0, count: 64 - 23)
        let seg2 = [0x40, UInt8(body.count - 20 + 1), 0x00] + body[20...] + [UInt8](repeating: 0, count: 64 - 3 - (body.count - 20))
        var col2 = USBFraming.Collector()
        let first = col2.push(Array(seg1))
        check(first == nil && col2.push(Array(seg2)) == resp, "USB: сборка сегментов")

        // Автоподсчёт: стики между чтениями распределяются по промежутку.
        MainActor.assumeIsolated {
            let store = StickStore(demo: true)
            store.resetAll()
            let t0 = Date().addingTimeInterval(-3600)
            func reading(_ v: Int, _ t: Date, holder: Bool = true) -> IQOSDevice.Reading {
                IQOSDevice.Reading(battery: nil, puffCount: nil,
                                   counters: holder ? ["C9-8E": v, "C0-1E": v + 7] : ["C0-1E": v + 9], link: .usb, date: t)
            }
            store.applyDevice(reading(100, t0))
            check(store.events.isEmpty, "первое чтение — только точка отсчёта")
            store.applyDevice(reading(102, t0.addingTimeInterval(1200)))
            let ev = store.events.map { Int($0.timeIntervalSince(t0)) }
            check(ev == [300, 900], "2 стика за 20 мин легли на 5-ю и 15-ю минуты: \(ev)")
            store.applyDevice(reading(0, t0.addingTimeInterval(1500), holder: false))
            check(store.events.count == 2, "без держателя чтение пропускается")
            store.applyDevice(reading(103, t0.addingTimeInterval(1800)))
            check(store.events.count == 3, "после возвращения держателя стик засчитан")
        }

        // Several holders: each one has its own counter baseline.
        MainActor.assumeIsolated {
            let store = StickStore(demo: true)
            store.resetAll()
            let t0 = Date().addingTimeInterval(-7200)
            func r(_ v: Int, _ serial: String?, _ m: Double) -> IQOSDevice.Reading {
                IQOSDevice.Reading(counters: ["C9-8E": v], link: .usb, date: t0.addingTimeInterval(m * 60), holderSerial: serial)
            }
            store.applyDevice(r(100, nil, 0))
            store.applyDevice(r(101, "A", 10))
            check(store.events.count == 1, "legacy baseline adopted by holder A")
            store.applyDevice(r(5000, "B", 20))
            check(store.events.count == 1, "new holder B is only remembered")
            store.applyDevice(r(103, "A", 30))
            store.applyDevice(r(5001, "B", 40))
            check(store.events.count == 4, "per-holder counting: \(store.events.count)")
        }

        // История: удаление, возврат, перенос, интервалы, календарь.
        MainActor.assumeIsolated {
            let store = StickStore(demo: true)
            store.resetAll()
            let day = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-2 * 86400)
            let t = [9, 10, 12].map { day.addingTimeInterval(Double($0) * 3600) }
            t.forEach(store.addEvent)
            store.addEvent(at: day.addingTimeInterval(86400 + 8 * 3600)) // следующий день
            check(store.averageInterval(days: 5) == 5400, "интервал без ночного перерыва: \(store.averageInterval(days: 5) ?? -1)")
            store.removeEvent(t[1])
            check(store.events(onDayOf: day) == [t[0], t[2]], "удаление стика")
            store.restoreDeleted()
            check(store.events(onDayOf: day) == t && store.lastDeleted == nil, "возврат удалённого")
            let moved = day.addingTimeInterval(11 * 3600)
            store.moveEvent(t[2], to: moved)
            check(store.events(onDayOf: day) == [t[0], t[1], moved], "перенос времени")
            var c = DateComponents(); c.year = 2026; c.month = 11; c.day = 19
            let grid = store.monthGrid(for: Calendar.current.date(from: c)!)
            // 1 ноября 2026 — воскресенье: 6 пустых клеток (пн–сб), 30 дней.
            check(grid.prefix(6).allSatisfy { $0 == nil } && grid[6] != nil && grid.compactMap { $0 }.count == 30 && grid.count % 7 == 0,
                  "сетка месяца с понедельника")
        }
        // Долгий промежуток: стики ложатся на привычные часы, а не на момент чтения.
        MainActor.assumeIsolated {
            let store = StickStore(demo: true)
            store.resetAll()
            let cal = Calendar.current
            let base = cal.startOfDay(for: Date()).addingTimeInterval(-10 * 86400)
            for d in 0..<7 { for h in [7.5, 8.5] { store.addEvent(at: base.addingTimeInterval(Double(d) * 86400 + h * 3600)) } }
            let start = base.addingTimeInterval(7 * 86400 + 22 * 3600)       // 22:00
            let end = start.addingTimeInterval(10 * 3600)                     // 08:00 следующего дня
            let st = store.stamps(count: 2, from: start, to: end).map { cal.component(.hour, from: $0) }
            check(st.allSatisfy { $0 == 7 }, "ночной промежуток: стики утром, в 7 ч: \(st)")
            let short = store.stamps(count: 2, from: start, to: start.addingTimeInterval(1200)).map { Int($0.timeIntervalSince(start)) }
            check(short == [300, 900], "короткий промежуток — равномерно")
            check(store.stamps(count: 1, from: nil, to: end) == [end], "без начала — на момент чтения")
        }

        // Достижения.
        do {
            var cal = Calendar.current; cal.firstWeekday = 2
            let today = cal.startOfDay(for: Date())
            var ev: [Date] = []
            // 10 дней: первые 7 — по 16 стиков, затем 3 дня по 8 (в лимите 15), первый стик в 11:00.
            for d in 0..<10 {
                let day = cal.date(byAdding: .day, value: d - 10, to: today)!
                let n = d < 7 ? 16 : 8, startH = d < 7 ? 7.0 : 11.0
                for k in 0..<n { ev.append(day.addingTimeInterval((startH + Double(k) * 0.75) * 3600)) }
            }
            let eng = AchievementEngine(events: ev, limit: 15, stickPrice: 5, now: Date(), cal: cal)
            let a = Dictionary(uniqueKeysWithValues: eng.all.map { ($0.id, $0) })
            check(eng.limitStreak.best == 3 && eng.limitStreak.current == 3, "серия в лимите: \(eng.limitStreak)")
            check(a["limit1"]!.done && !a["limit7"]!.done, "«В рамках» есть, «Неделя» — нет")
            check(a["morning"]!.done, "«Лёгкое утро»: 3 дня с первым стиком после 10:00")
            check(abs(eng.saved - 3 * 8 * 5) < 0.01 && !a["save500"]!.done, "копилка: \(eng.saved) ₴")
            check(!a["half"]!.done, "«Полпути» не засчитано: 8 > 15/2")
            check(AchievementEngine(events: ev, limit: 0, stickPrice: 5, now: Date(), cal: cal).all.first { $0.id == "limit1" }!.blockedReason != nil,
                  "без лимита серии недоступны")
        }

        check([1, 2, 5, 21].map(sticksWord) == ["stick", "sticks", "sticks", "sticks"], "stick plural")
        check([5, 65, 125, 1500, 3000].map(formatCompact) == ["5m", "1h05", "2h05", "1d", "2d"], "compact menu-bar time")

        print(ok ? "Все проверки пройдены" : "ЕСТЬ ОШИБКИ")
        return ok
    }
}
