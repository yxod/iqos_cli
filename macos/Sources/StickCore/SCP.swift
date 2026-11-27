import Foundation

/// Протокол команд IQOS (SCP). Одинаков для Bluetooth и USB.
/// Кадр начинается с префикса 0x00; байт [2] — заголовок (бит 0x80 — ответ, 0x20 — ошибка,
/// 0x10 — расширенный кадр с длиной в [3] и CRC-16 в конце; иначе в конце CRC-8).
public enum SCP {
    /// Запрос телеметрии: записи по 8 байт из расширенного идентификатора 0x0101.
    /// Байт [1] — адрес: ILUMA i PRIME по USB отвечает только на 0xC0, ILUMA i по Bluetooth — на 0xC9.
    /// CRC считается с байта [2], поэтому адрес можно менять без пересчёта.
    public static let telemetryCommand: [UInt8] = [0x00, 0xC0, 0x10, 0x02, 0x01, 0x01, 0x75, 0xD6]
    public static let telemetryCommandAlt: [UInt8] = [0x00, 0xC9, 0x10, 0x02, 0x01, 0x01, 0x75, 0xD6]

    /// Classic register read `get(net, reg)`: `[00, net, reg & 3, reg >> 2, crc8]`. Read-only.
    public static func registerRead(_ net: UInt8, _ reg: UInt16) -> [UInt8] {
        let a: [UInt8] = [UInt8(reg & 3), UInt8(reg >> 2)]
        return [0x00, net, a[0], a[1], crc8(a[...])]
    }
    /// Holder and case serial numbers (ASCII). Battery isn't readable over USB: C0:8E and C9:90 are LED brightness.
    public static let holderSerial = registerRead(0xC9, 0x0C)
    public static let caseSerial = registerRead(0xC0, 0x0C)

    /// Payload of a successful classic register answer (between the header and the CRC).
    public static func registerPayload(_ f: [UInt8]) -> [UInt8]? {
        guard f.count >= 5, !isExtended(f), !isDeviceError(f), f[2] & 0x80 != 0, isValid(f) else { return nil }
        return Array(f[4..<(f.count - 1)])
    }

    public static func payloadASCII(_ p: [UInt8]) -> String? {
        let s = String(p.prefix { $0 != 0 }.filter { $0 > 0x20 && $0 < 0x7F }.map { Character(UnicodeScalar($0)) })
        return s.isEmpty ? nil : s
    }

    public static func payloadPercent(_ p: [UInt8]) -> Int? {
        guard p.count >= 2 else { return nil }
        let v = Int(p[0]) | Int(p[1]) << 8
        return v <= 100 ? v : nil
    }

    public static func isExtended(_ f: [UInt8]) -> Bool { f.count > 2 && f[2] & 0x10 != 0 }

    public static func crc8(_ bytes: ArraySlice<UInt8>) -> UInt8 {
        var crc: UInt8 = 0
        for b in bytes {
            crc ^= b
            for _ in 0..<8 { crc = crc & 0x80 != 0 ? (crc << 1) ^ 0x07 : crc << 1 }
        }
        return crc
    }

    /// CRC-16/OPENSAFETY-B (полином 0x755B, начальное значение 0).
    public static func crc16(_ bytes: ArraySlice<UInt8>) -> UInt16 {
        var crc: UInt16 = 0
        for b in bytes {
            crc ^= UInt16(b) << 8
            for _ in 0..<8 { crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x755B : crc << 1 }
        }
        return crc
    }

    /// Проверка длины и контрольной суммы целого кадра.
    public static func isValid(_ f: [UInt8]) -> Bool {
        guard f.first == 0, f.count >= 5 else { return false }
        if isExtended(f) {
            let end = 4 + Int(f[3])
            guard f.count == end + 2 else { return false }
            return crc16(f[2..<end]) == UInt16(f[end]) | UInt16(f[end + 1]) << 8
        }
        let lengths = [5, 9, 19, 29]
        guard f.count == lengths[Int((f[2] >> 2) & 3)] else { return false }
        return crc8(f[2..<(f.count - 1)]) == f[f.count - 1]
    }

    /// Это ответ именно на нашу команду?
    public static func matches(command c: [UInt8], response r: [UInt8]) -> Bool {
        guard r.count > 3, r[2] & 0x80 != 0, isExtended(c) == isExtended(r) else { return false }
        if isExtended(c) {
            return c.count >= 8 && r.count >= 8 && c[2] & 0x1F == r[2] & 0x1F && c[4] == r[4] && c[5] == r[5]
        }
        return c[2] & 3 == r[2] & 3 && c[3] == r[3]
    }

    public static func isDeviceError(_ r: [UInt8]) -> Bool { r.count > 2 && r[2] & 0x20 != 0 }

    /// Записи телеметрии: тег (байт 7) → значение (байты 4–5, little-endian).
    /// Тег 0x8E принято считать счётчиком затяжек, но точный смысл пока не подтверждён.
    public static func telemetryCounters(_ f: [UInt8]) -> [UInt8: Int]? {
        guard isExtended(f), f.count >= 8, f[4] == 0x01, f[5] == 0x01 else { return nil }
        let payload = Array(f[6..<(f.count - 2)])
        guard payload.count % 8 == 0 else { return nil }
        var out: [UInt8: Int] = [:]
        for i in stride(from: 0, to: payload.count, by: 8) {
            out[payload[i + 7]] = Int(payload[i + 4]) | Int(payload[i + 5]) << 8
        }
        return out
    }

    public static func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined(separator: " ") }
}

/// Сборка кадра из Bluetooth-уведомлений: первый байт каждого — сколько частей ещё осталось.
public struct BLEFrameAssembler {
    public init() {}
    private var bytes: [UInt8] = []
    private var remaining: UInt8?

    public mutating func reset() { bytes = []; remaining = nil }

    /// Возвращает целый кадр (с префиксом 0x00) или nil, если ждём продолжения.
    public mutating func push(_ chunk: [UInt8]) -> [UInt8]? {
        guard let left = chunk.first else { return nil }
        if remaining == nil && left == 0 { return chunk }      // кадр в одном уведомлении
        if let prev = remaining, prev &- 1 != left { reset(); return nil } // сбилась нумерация
        if bytes.isEmpty { bytes = [0] }
        bytes += chunk.dropFirst()
        remaining = left
        guard left == 0 else { return nil }
        defer { reset() }
        return bytes
    }
}

/// USB: кадры SCP передаются в HID-отчётах по 64 байта.
/// 0x3F — кадр целиком: [0x3F, длина, кадр без префикса…]; 0x40 — часть длинного кадра.
public enum USBFraming {
    public static let vendorID = 0x2759
    public static let productID = 0x0003
    public static let reportSize = 64

    public static func encode(_ command: [UInt8]) -> [UInt8]? {
        guard command.first == 0, command.count - 1 <= reportSize - 2 else { return nil }
        let body = command.dropFirst()
        var r = [UInt8](repeating: 0, count: reportSize)
        r[0] = 0x3F
        r[1] = UInt8(body.count)
        r.replaceSubrange(2..<(2 + body.count), with: body)
        return r
    }

    public struct Collector {
        public init() {}
        private var data: [UInt8] = []
        private var next: UInt8?

        /// Принимает отчёт (с ID в первом байте). Возвращает целый кадр с префиксом 0x00.
        public mutating func push(_ r: [UInt8]) -> [UInt8]? {
            guard r.count >= 3 else { return nil }
            switch r[0] {
            case 0x3F:
                let n = Int(r[1])
                if n == 1 && r[2] == 0 { return nil } // пустой «простой» отчёт
                guard n >= 4, n + 2 <= r.count else { return nil }
                return [0] + r[2..<(2 + n)]
            case 0x40:
                guard r.count >= 4 else { return nil }
                let n = Int(r[1])
                guard n >= 2, n + 2 <= r.count else { return nil }
                let first = r[2] & 0x80 != 0, id = r[2] & 0x7F
                if first { data = []; next = id }
                guard next == id else { data = []; next = nil; return nil }
                data += r[3..<(n + 2)]
                if id == 0 { next = nil; defer { data = [] }; return [0] + data }
                next = id - 1
                return nil
            default:
                return nil
            }
        }
    }
}
