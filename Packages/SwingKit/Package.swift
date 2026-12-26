// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SwingKit",
    platforms: [.iOS(.v17), .watchOS(.v10), .macOS(.v14)],
    products: [
        .library(name: "SwingCore", targets: ["SwingCore"]),
        .library(name: "SwingAnalytics", targets: ["SwingAnalytics"]),
        .library(name: "SwingSimulation", targets: ["SwingSimulation"]),
        .library(name: "SwingSensors", targets: ["SwingSensors"]),
        .library(name: "SwingStore", targets: ["SwingStore"]),
        .library(name: "SwingAudio", targets: ["SwingAudio"]),
        .library(name: "SwingCamera", targets: ["SwingCamera"]),
        .library(name: "SwingSession", targets: ["SwingSession"]),
    ],
    targets: [
        .target(name: "SwingCore"),
        .target(name: "SwingAnalytics", dependencies: ["SwingCore"]),
        .target(name: "SwingSimulation", dependencies: ["SwingCore"]),
        .target(name: "SwingSensors", dependencies: ["SwingCore"]),
        .target(name: "SwingStore", dependencies: ["SwingCore"]),
        .target(name: "SwingAudio", dependencies: ["SwingCore"]),
        .target(name: "SwingCamera", dependencies: ["SwingCore"]),
        .target(name: "SwingSession", dependencies: ["SwingCore"]),
        // Symlink to Watch/Logic: compiled into the watch app, and here only so it can be tested on a Mac.
        .target(name: "WatchLogic", dependencies: ["SwingCore"]),
        .testTarget(name: "WatchLogicTests", dependencies: ["WatchLogic"]),
        // Runs the watch's and the iPhone's halves of the link against each other.
        .testTarget(name: "LinkTests", dependencies: ["WatchLogic", "SwingSensors"]),
        .testTarget(name: "SwingCoreTests", dependencies: ["SwingCore"]),
        .testTarget(name: "SwingAnalyticsTests", dependencies: ["SwingAnalytics", "SwingSimulation"]),
        .testTarget(name: "SwingSimulationTests", dependencies: ["SwingSimulation"]),
        .testTarget(name: "SwingSensorsTests", dependencies: ["SwingSensors", "SwingAudio"]),
        .testTarget(name: "SwingCameraTests", dependencies: ["SwingCamera"]),
        .testTarget(name: "SwingStoreTests", dependencies: ["SwingStore"]),
        .testTarget(name: "SwingSessionTests", dependencies: ["SwingSession", "SwingAnalytics", "SwingSimulation", "SwingStore"]),
    ],
    swiftLanguageModes: [.v6]
)
