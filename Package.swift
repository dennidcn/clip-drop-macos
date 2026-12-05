// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ClipDrop",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ClipDropCore", targets: ["ClipDropCore"]),
        .executable(name: "ClipDrop", targets: ["ClipDrop"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.7.0")
    ],
    targets: [
        .target(
            name: "ClipDropCore",
            dependencies: [],
            path: "Sources/ClipDropCore"
        ),
        .executableTarget(
            name: "ClipDrop",
            dependencies: [
                "ClipDropCore",
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/ClipDrop",
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
            ]
        ),
        .testTarget(
            name: "ClipDropCoreTests",
            dependencies: ["ClipDropCore"],
            path: "Tests/ClipDropCoreTests"
        )
    ]
)
