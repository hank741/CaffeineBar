// swift-tools-version:6.0
import Foundation
import PackageDescription

// 本机只安装了 Command Line Tools（没有 Xcode.app）。在这种环境下 swift-testing 的
// 宏插件目录不会被自动加入搜索路径，`swift test` 会报
// "external macro implementation type 'TestingMacros.TestDeclarationMacro' could not be found"。
// 这里在插件目录存在时手动补上 -plugin-path；装了完整 Xcode 的机器上该目录不存在，
// 条件不成立，不会添加任何 flag，行为照常。
let commandLineToolsTestingPluginPath =
    "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"

let testTargetSwiftSettings: [SwiftSetting] = FileManager.default
    .fileExists(atPath: commandLineToolsTestingPluginPath)
    ? [.unsafeFlags(["-plugin-path", commandLineToolsTestingPluginPath])]
    : []

let package = Package(
    name: "CaffeineBar",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "CaffeineBar", targets: ["CaffeineBar"])
    ],
    targets: [
        .executableTarget(
            name: "CaffeineBar",
            path: "Sources/CaffeineBar"
        ),
        .testTarget(
            name: "CaffeineBarTests",
            dependencies: ["CaffeineBar"],
            path: "Tests/CaffeineBarTests",
            swiftSettings: testTargetSwiftSettings
        )
    ]
)
