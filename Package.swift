// swift-tools-version:5.9
import PackageDescription

/// Linux 逻辑校验包：仅把「纯逻辑层」(Core) 与单元测试纳入 Swift Package，
/// 供无 macOS 的环境（如 Linux 容器 `swift test`）真正编译并运行单测。
///
/// 注意：iOS 应用本体仍由 `TimeChime.xcodeproj` 定义（UI/Audio/Schedule 层依赖
/// SwiftUI/AVFoundation/UserNotifications，只能在 Apple 平台编译）；本文件不参与
/// Xcode 构建，Xcode 打开工程时自动识别的 Swift Package 不影响任何 target。
let package = Package(
    name: "TimeChimeLogicCheck",
    targets: [
        .target(
            name: "TimeChime",
            path: "TimeChime/Core"
        ),
        .testTarget(
            name: "TimeChimeTests",
            dependencies: ["TimeChime"],
            path: "TimeChimeTests"
        )
    ]
)
