import StickCore
import SwiftUI
import ServiceManagement

@main
struct StickTrackerApp: App {
    @StateObject private var store = StickStore()
    @StateObject private var ui = UIState()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        let args = CommandLine.arguments
        if args.contains("--selftest") { exit(SelfTest.run() ? 0 : 1) }
        if let i = args.firstIndex(of: "--snapshot") {
            let dir = i + 1 < args.count ? args[i + 1] : FileManager.default.currentDirectoryPath
            MainActor.assumeIsolated { Snapshot.run(to: dir) }
            exit(0)
        }
        // Приложение могли переставить (например, в /Applications) — обновляем запуск при входе на текущий путь.
        if SMAppService.mainApp.status == .enabled { try? SMAppService.mainApp.register() }
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environmentObject(store)
                .environmentObject(ui)
                .environmentObject(store.device)
        } label: {
            MenuBarLabel(count: store.todayCount,
                         overLimit: store.settings.dailyLimit > 0 && store.todayCount >= store.settings.dailyLimit,
                         sinceLast: store.settings.menuBarSinceLast
                            ? store.lastStick.map { formatCompact(max(0, Int(store.now.timeIntervalSince($0) / 60))) }
                            : nil)
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuBarLabel: View {
    let count: Int
    let overLimit: Bool
    var sinceLast: String?
    var body: some View {
        Image(systemName: overLimit ? "exclamationmark.circle.fill" : (count > 0 ? "flame.fill" : "flame"))
        Text(sinceLast.map { "\(count) · \($0)" } ?? "\(count)").monospacedDigit()
    }
}

/// Ссылки из виджета и утилиты `sticks`:
/// sticktracker://add[?at=<ISO 8601>] — отметить стик, sticktracker://undo — отменить последний,
/// sticktracker://open — открыть панель.
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let urlNotification = Notification.Name("StickTrackerURL")

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "sticktracker" {
            NotificationCenter.default.post(name: Self.urlNotification, object: url)
        }
    }

    /// Открыть окно трекера в строке меню (у MenuBarExtra нет API — нажимаем на его кнопку).
    @MainActor static func openPanel() {
        for w in NSApp.windows where String(describing: type(of: w)).contains("StatusBarWindow") {
            if let button = w.contentView?.subviews.compactMap({ $0 as? NSStatusBarButton }).first
                ?? (w.contentView as? NSStatusBarButton) {
                button.performClick(nil)
                return
            }
        }
    }
}
