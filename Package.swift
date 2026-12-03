// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ServerMonitor",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ServerMonitorCore", targets: ["ServerMonitorCore"]),
        .executable(name: "ServerMonitor", targets: ["ServerMonitor"])
    ],
    targets: [
        .target(
            name: "ServerMonitorCore",
            path: "Sources/ServerMonitorCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Foundation")
            ]
        ),
        .executableTarget(
            name: "ServerMonitor",
            dependencies: ["ServerMonitorCore"],
            path: "Sources/ServerMonitor",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Foundation")
            ]
        ),
        .testTarget(
            name: "ServerMonitorTests",
            dependencies: ["ServerMonitorCore"],
            path: "Tests/ServerMonitorTests"
        )
    ]
)
