// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Freehand",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.17.7")
    ],
    targets: [
        // Pure logic: actions, safety rules, Codex protocol, agent loop. No screen access.
        .target(name: "FreehandCore"),
        // macOS side: capture, input, Accessibility, speech.
        .target(name: "FreehandMac", dependencies: ["FreehandCore", .product(name: "FluidAudio", package: "FluidAudio")]),
        .executableTarget(name: "Freehand", dependencies: ["FreehandCore", "FreehandMac"]),
        // A harmless window with known controls, for trying things out without risk.
        .executableTarget(name: "Playground"),
        // Runs many tasks on a simulated desktop with made-up data, to compare models. Needs no permissions and never touches the real screen.
        .executableTarget(name: "Bench", dependencies: ["FreehandCore"], resources: [.copy("Resources/sim.html")]),
        .testTarget(name: "FreehandCoreTests", dependencies: ["FreehandCore"]),
        .testTarget(name: "FreehandMacTests", dependencies: ["FreehandMac"]),
    ],
    swiftLanguageModes: [.v5]
)
