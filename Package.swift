// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Kommit",
    platforms: [.macOS(.v15)],
    targets: [.executableTarget(name: "Kommit", path: "Sources/Kommit")],
    swiftLanguageModes: [.v5]
)
