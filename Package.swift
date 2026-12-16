// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Remile",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Remile", targets: ["Remile"])],
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0")],
    targets: [
        .executableTarget(name: "Remile", dependencies: [.product(name: "Sparkle", package: "Sparkle")]),
        .testTarget(name: "RemileTests", dependencies: ["Remile"])
    ]
)
