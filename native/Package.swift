// swift-tools-version: 6.0
import PackageDescription

/// Open Filmly 原生核心库与全套单元测试工程（零第三方包依赖，纯 Apple 系统框架构建）。
let package = Package(
    name: "OpenFilmlyCore",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(
            name: "OpenFilmlyCore",
            targets: ["OpenFilmlyCore"]
        ),
    ],
    targets: [
        .target(
            name: "OpenFilmlyCore",
            path: "Sources/OpenFilmlyCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("Security"),
                .linkedFramework("Network"),
                .linkedFramework("StoreKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("ImageIO"),
                .linkedFramework("CryptoKit"),
            ]
        ),
        .testTarget(
            name: "OpenFilmlyCoreTests",
            dependencies: ["OpenFilmlyCore"],
            path: "Tests/OpenFilmlyCoreTests"
        ),
    ]
)
