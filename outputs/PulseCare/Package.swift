// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "PulseCare", platforms: [.macOS(.v13)], products: [
    .library(name: "PulseCore", targets: ["PulseCore"]),
    .executable(name: "PulseCare", targets: ["PulseCare"]),
    .executable(name: "pulsectl", targets: ["PulseCLI"])
], targets: [
    .systemLibrary(name: "CSQLite"),
    .target(name: "PulseCore", dependencies: ["CSQLite"]),
    .executableTarget(name: "PulseCare", dependencies: ["PulseCore"]),
    .executableTarget(name: "PulseCLI", dependencies: ["PulseCore"]),
    .testTarget(name: "PulseCoreTests", dependencies: ["PulseCore"]),
    .testTarget(name: "PulseAppTests", dependencies: ["PulseCare", "PulseCore"])
])
