// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "Spokn",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Spokn", targets: ["Spokn"])],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8", traits: ["TTS"]),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.8.0")
    ],
    targets: [
        .executableTarget(name: "Spokn", dependencies: [.product(name: "FluidAudio", package: "FluidAudio"), .product(name: "Sparkle", package: "Sparkle")], path: "native/Sources/Spokn", swiftSettings: [.defaultIsolation(MainActor.self)], linkerSettings: [
            .linkedFramework("AppKit"), .linkedFramework("AVFoundation"),
            .linkedFramework("NaturalLanguage"), .linkedFramework("Carbon"), .linkedFramework("ServiceManagement")
        ]),
        .testTarget(name: "SpoknTests", dependencies: ["Spokn"], path: "native/Tests/SpoknTests", swiftSettings: [.defaultIsolation(MainActor.self)])
    ]
)
