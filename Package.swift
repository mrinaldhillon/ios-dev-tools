// swift-tools-version: 6.2
import PackageDescription

// One package for the whole suite. No package dependencies: Foundation and Apple's frameworks only.
let package = Package(
    name: "ios-dev-tools",
    platforms: [.macOS(.v26)],
    targets: [
        // What every tool shares: running a command, refusing, serving MCP over stdio.
        .target(name: "ToolKit"),
        .testTarget(name: "ToolKitTests", dependencies: ["ToolKit"]),

        // The device plugin: simulators and phones.
        .target(name: "DeviceKit", dependencies: ["ToolKit"]),
        .executableTarget(name: "ios-device", dependencies: ["DeviceKit", "ToolKit"]),
        .testTarget(name: "DeviceKitTests", dependencies: ["DeviceKit", "ToolKit"]),

        // The ios-docs plugin: facts about Apple's APIs from the installed iOS SDK.
        .target(name: "DocsKit", dependencies: ["ToolKit"], linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "ios-docs", dependencies: ["DocsKit", "ToolKit"]),
        .testTarget(name: "DocsKitTests", dependencies: ["DocsKit", "ToolKit"]),

        // The xcode-bridge plugin: Xcode's own MCP tools, opened and kept on one project.
        .target(name: "XcodeKit", dependencies: ["ToolKit"]),
        .executableTarget(name: "ios-xcode", dependencies: ["XcodeKit", "ToolKit"]),
        .testTarget(name: "XcodeKitTests", dependencies: ["XcodeKit", "ToolKit"]),

        // The swift-language-server plugin: Xcode's sourcekit-lsp, told what Claude Code leaves out.
        .target(name: "LanguageServerKit", dependencies: ["ToolKit"]),
        .executableTarget(name: "ios-lsp", dependencies: ["LanguageServerKit", "ToolKit"]),
        .testTarget(name: "LanguageServerKitTests", dependencies: ["LanguageServerKit", "ToolKit"]),
    ]
)
