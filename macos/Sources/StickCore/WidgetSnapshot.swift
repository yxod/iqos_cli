import Foundation

/// Общий формат данных приложения и виджета (этот файл компилируется в оба).
public struct WidgetSnapshot: Codable {
    public var events: [Date]
    public var dailyLimit: Int
    public var packPrice: Double
    public var sticksPerPack: Int
    public var updated: Date
    public var currency: String?

    /// Настоящая домашняя папка: у виджета в песочнице NSHomeDirectory() указывает в контейнер.
    public init(events: [Date], dailyLimit: Int, packPrice: Double, sticksPerPack: Int, updated: Date, currency: String? = nil) {
        self.events = events; self.dailyLimit = dailyLimit; self.packPrice = packPrice
        self.sticksPerPack = sticksPerPack; self.updated = updated; self.currency = currency
    }

    public static var url: URL {
        let home = getpwuid(getuid()).flatMap { String(validatingUTF8: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home)
            .appendingPathComponent("Library/Application Support/StickTracker/widget.json")
    }
}
