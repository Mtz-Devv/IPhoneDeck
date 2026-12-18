// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "iPhoneDeckAgent",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "iPhoneDeckAgent",
            targets: ["iPhoneDeckAgent"]
        )
    ],
    targets: [
        .executableTarget(
            name: "iPhoneDeckAgent",
            path: "Sources/iPhoneDeckAgent",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Network"),
                .linkedFramework("IOKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Security"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("CryptoKit")
            ]
        ),
        .testTarget(
            name: "iPhoneDeckAgentTests",
            dependencies: ["iPhoneDeckAgent"],
            path: "Tests/iPhoneDeckAgentTests"
        )
    ]
)
