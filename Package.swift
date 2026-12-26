// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "HoldDeck",
    platforms: [.macOS("14.4")],
    targets: [
        // Pure logic: audio processing, tempo and touch tracking. Covered by HoldDeckChecks.
        .target(name: "HoldDeckCore"),
        .executableTarget(name: "HoldDeck", dependencies: ["HoldDeckCore"]),
        // A plain executable, because XCTest does not ship with the Command Line Tools.
        .executableTarget(name: "HoldDeckChecks", dependencies: ["HoldDeckCore"]),
    ]
)
