// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "GeminiUsageBar",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "GeminiUsageBar", targets: ["GeminiUsageBar"]),
        .executable(name: "GeminiUsageChecks", targets: ["GeminiUsageChecks"]),
        .library(name: "GeminiUsageCore", targets: ["GeminiUsageCore"]),
    ],
    targets: [
        // Pure logic: models, parsers, network clients, cookie importers. No AppKit/SwiftUI.
        .target(
            name: "GeminiUsageCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // The menu bar app (AppKit + SwiftUI + WebKit).
        .executableTarget(
            name: "GeminiUsageBar",
            dependencies: ["GeminiUsageCore"]
        ),
        // Fixture-based checks for GeminiUsageCore. Run with `swift run GeminiUsageChecks`.
        // (swift-testing/XCTest are unavailable with Command Line Tools only.)
        .executableTarget(
            name: "GeminiUsageChecks",
            dependencies: ["GeminiUsageCore"]
        ),
    ]
)
