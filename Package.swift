// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "WindowGear",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "WindowGear", targets: ["WindowGear"])
    ],
    targets: [
        .executableTarget(
            name: "WindowGear",
            path: "Sources/WindowGear",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon")
            ]
        ),
        .testTarget(
            name: "WindowGearTests",
            dependencies: ["WindowGear"],
            path: "Tests/WindowGearTests"
        )
    ]
)
