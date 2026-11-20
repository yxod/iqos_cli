import StickCore
import SwiftUI
import AppKit

/// Отрисовка панели с демо-данными в PNG (запуск: StickTracker --snapshot <папка>).
/// Нужна, чтобы проверять интерфейс без скриншотов экрана.
@MainActor
enum Snapshot {
    static func run(to dir: String) {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let store = StickStore(demo: true)
        store.refreshAchievements()
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if CommandLine.arguments.contains("--stress") {
            store.seedStress()
            store.device.setDemoState(
                reading: IQOSDevice.Reading(battery: 100, puffCount: nil, counters: ["C0-1E": 3569],
                                            link: .ble, date: Date().addingTimeInterval(-11 * 3600 - 23 * 60)),
                usb: false)
        }

        let screens: [(String, UIState.Screen, Int)] = [("main", .main, 0), ("main-hourly", .main, 1), ("settings", .settings, 0), ("history", .history, 0), ("history-edit", .history, 2), ("achievements", .achievements, 0)]
        for (name, screen, mode) in screens {
            for dark in [false, true] {
                let ui = UIState()
                ui.chartMode = mode
                if screen == .history { ui.openHistory(today: Date()) } else { ui.screen = screen }
                if mode == 2, let last = store.events(onDayOf: Date()).last {
                    // Состояние правки: удалённый стик с кнопкой «Вернуть» и редактор времени.
                    if store.lastDeleted == nil { store.removeEvent(last) }
                    if let e = store.events(onDayOf: Date()).last { ui.startEditing(e) }
                }
                let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
                let full = CommandLine.arguments.contains("--full")
                let root = Group {
                    if full {
                        // Вся высота экрана без прокрутки — чтобы проверить нижние части.
                        Group {
                            switch ui.screen {
                            case .main: MainPane(openSettings: {}, openHistory: {})
                            case .settings: SettingsPane(close: {})
                            case .history: HistoryPane(close: {})
                            case .achievements: AchievementsPane(close: {})
                            }
                        }
                        .padding(Theme.padding)
                        .frame(width: Theme.width)
                        .environment(\.locale, Theme.locale)
                    } else {
                        PopoverView()
                    }
                }
                    .environmentObject(store)
                    .environmentObject(ui)
                    .environmentObject(store.device)
                    .background(Color(nsColor: .windowBackgroundColor))
                let host = NSHostingView(rootView: root)
                host.appearance = appearance
                let size = host.fittingSize
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = appearance
                window.contentView = host
                host.frame = NSRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
                host.cacheDisplay(in: host.bounds, to: rep)
                let path = "\(dir)/\(name)-\(dark ? "dark" : "light").png"
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                print(path, Int(size.width), "×", Int(size.height))
            }
        }
    }
}
