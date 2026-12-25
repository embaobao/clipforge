// swift-tools-version: 6.0
import PackageDescription
import Foundation

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
// 预编译 Rust 核心静态库：路径相对 Package.swift 标准化为绝对路径，避免不同工作目录下链接失败。
// 生成方式：在 crates/clipforge-core 下执行 cargo build --release。
let coreReleaseDir = URL(fileURLWithPath: packageRoot)
    .appendingPathComponent("../../crates/clipforge-core/target/release")
    .standardizedFileURL.path
let coreLinkerSettings: [LinkerSetting] = [
    .unsafeFlags(["-L\(coreReleaseDir)", "-lclipforge_core", "-lresolv", "-liconv"])
]

let package = Package(
    name: "ClipForgeNative",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ClipForgeNative", targets: ["ClipForgeNative"])
    ],
    targets: [
        .target(
            name: "CClipForgeCore",
            path: "Sources/CClipForgeCore",
            publicHeadersPath: "include"
        ),
        .executableTarget(
            name: "ClipForgeNative",
            dependencies: ["CClipForgeCore"],
            path: "Sources/ClipForgeNative",
            resources: [.copy("Resources")],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("EventKit"),
                .linkedFramework("Security"),
                // 裸 SPM 二进制没有 .app Info.plist，这里把 TCC 用途说明嵌入 __TEXT __info_plist
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "\(packageRoot)/Resources/Info.plist"
                ])
            ] + coreLinkerSettings
        ),
        .testTarget(
            name: "ClipForgeNativeTests",
            dependencies: ["ClipForgeNative", "CClipForgeCore"],
            path: "Tests/ClipForgeNativeTests",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: coreLinkerSettings
        )
    ]
)
