// swift-tools-version: 6.0
import Foundation
import PackageDescription

/// 若本地 `native/Vendor/Llama/llama.xcframework` 已就绪，则自动静态链接进 `OpenFilmlyCore`（Metal GPU 加速，iOS/macOS 通用）。
let llamaFrameworkRelativePath = "Vendor/Llama/llama.xcframework"
let llamaFrameworkAbsolutePath = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent(llamaFrameworkRelativePath)
    .path
let hasLocalLlamaFramework = FileManager.default.fileExists(atPath: llamaFrameworkAbsolutePath)

var packageTargets: [Target] = []
if hasLocalLlamaFramework {
    packageTargets.append(
        .binaryTarget(
            name: "llama",
            path: llamaFrameworkRelativePath
        )
    )
}

packageTargets.append(
    .target(
        name: "OpenFilmlyCore",
        dependencies: hasLocalLlamaFramework ? ["llama"] : [],
        path: "Sources/OpenFilmlyCore",
        linkerSettings: [
            .linkedLibrary("sqlite3"),
            .linkedLibrary("c++"),
            .linkedFramework("Security"),
            .linkedFramework("Network"),
            .linkedFramework("StoreKit"),
            .linkedFramework("AVFoundation"),
            .linkedFramework("ImageIO"),
            .linkedFramework("CryptoKit"),
            .linkedFramework("Metal"),
            .linkedFramework("Accelerate"),
        ]
    )
)

packageTargets.append(
    .testTarget(
        name: "OpenFilmlyCoreTests",
        dependencies: ["OpenFilmlyCore"],
        path: "Tests/OpenFilmlyCoreTests"
    )
)

/// Open Filmly 原生核心库与全套单元测试工程（内置可选端侧 llama.xcframework，纯 Apple 系统框架构建）。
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
    targets: packageTargets
)
