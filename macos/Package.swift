// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "StickTracker",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "StickTracker", targets: ["StickTracker"]),
        .library(name: "StickCore", targets: ["StickCore"]),
    ],
    targets: [
        // Протокол IQOS (SCP), USB/BLE-обмен и общий формат данных.
        .target(name: "StickCore", path: "Sources/StickCore"),
        // Приложение в строке меню.
        .executableTarget(name: "StickTracker", dependencies: ["StickCore"], path: "Sources/StickTracker"),
    ]
)
