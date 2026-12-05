// swift-tools-version:5.9
import PackageDescription

// Three targets, two layers:
//
//   AgentLumeEngine  sandbox-pure rendering: config model, display geometry,
//                    Metal + CoreAnimation aura surfaces, haptics, window
//                    locator. No subprocesses, no launchd, no sqlite3, so it
//                    links cleanly into a sandboxed Mac App Store SwiftUI app.
//   AgentLumeCore    orchestration + I/O: hooks, setup, launchd, sqlite, CLI
//                    model. Depends on the engine and re-exports it.
//   AgentLume        the MIT command-line executable.
//
let package = Package(
    name: "agent-lume",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "agent-lume", targets: ["AgentLume"]),
        .library(name: "AgentLumeCore", targets: ["AgentLumeCore"]),
        .library(name: "AgentLumeEngine", targets: ["AgentLumeEngine"]),
    ],
    targets: [
        .target(
            name: "AgentLumeEngine",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreImage"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("Metal"),
                .linkedFramework("IOKit"),
            ]
        ),
        .target(
            name: "AgentLumeCore",
            dependencies: ["AgentLumeEngine"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreImage"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("Metal"),
                .linkedFramework("IOKit"),
                .linkedLibrary("sqlite3"),
            ]
        ),
        .executableTarget(name: "AgentLume", dependencies: ["AgentLumeCore"], path: "Sources/agent-lume"),
        .testTarget(name: "AgentLumeCoreTests", dependencies: ["AgentLumeCore"]),
    ]
)
