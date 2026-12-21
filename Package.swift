// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Busted",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "Busted", targets: ["Busted"])],
    targets: [
        .target(name: "BustedCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "Busted", dependencies: ["BustedCore"]),
        .testTarget(name: "BustedCoreTests", dependencies: ["BustedCore"])
    ],
    swiftLanguageModes: [.v5]
)
