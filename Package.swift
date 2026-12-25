// swift-tools-version: 6.0
import PackageDescription

// 桌面端仅依赖系统框架，模拟器工具由运行环境提供。
let package = Package(
    name: "UIHub", platforms: [.macOS(.v14)],
    targets: [
        .target(name: "FrameMemory"),
        .executableTarget(name: "UIHub", dependencies: ["FrameMemory"]),
        .testTarget(name: "UIHubTests", dependencies: ["UIHub"])
    ],
    swiftLanguageModes: [.v5]
)
