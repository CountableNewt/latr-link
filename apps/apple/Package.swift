// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LatrNativeCore",
    platforms: [.iOS(.v18), .macOS(.v14)],
    products: [.library(name: "LatrNativeCore", targets: ["LatrNativeCore"])],
    dependencies: [.package(url: "https://tangled.org/samclemente.me/latr-kit", from: "0.1.0")],
    targets: [
        .target(name: "LatrNativeCore", dependencies: [.product(name: "LatrKit", package: "latr-kit")], path: "Core", linkerSettings: [.linkedLibrary("sqlite3")]),
        .testTarget(name: "LatrNativeCoreTests", dependencies: ["LatrNativeCore"], path: "Tests/Core")
    ],
    swiftLanguageModes: [.v6]
)
