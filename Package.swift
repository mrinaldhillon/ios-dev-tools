// swift-tools-version: 6.2
import PackageDescription

// One package for the whole suite. One package dependency, for one program: Apple's build system, which knows how an Xcode
// project's files are compiled. Its library talks to the build service inside the installed Xcode, so it is pinned to the
// release whose number is that of Xcode's Swift (`xcrun swift --version`): change the two together, and the
// versions in the plugin's THIRD-PARTY.txt, then run scripts/live-lsp.
let package = Package(
    name: "ios-dev-tools",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-build.git", revision: "d14e22d4e6e4032f7bf60cfe517d4536de127f11"), // swift-6.4.4-RELEASE
    ],
    targets: [
        // What every tool shares: running a command, refusing, serving MCP over stdio.
        .target(name: "ToolKit"),
        // The suite's version, apart: a program that does not hold it stays the same file from release to release.
        .target(name: "SuiteVersion"),
        .testTarget(name: "ToolKitTests", dependencies: ["ToolKit"]),

        // The device plugin: simulators and phones.
        .target(name: "DeviceKit", dependencies: ["ToolKit"]),
        .executableTarget(name: "ios-device", dependencies: ["DeviceKit", "SuiteVersion", "ToolKit"]),
        .testTarget(name: "DeviceKitTests", dependencies: ["DeviceKit", "ToolKit"]),

        // The ios-docs plugin: facts about Apple's APIs from the installed iOS SDK.
        .target(name: "DocsKit", dependencies: ["SuiteVersion", "ToolKit"], linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "ios-docs", dependencies: ["DocsKit", "SuiteVersion", "ToolKit"]),
        .testTarget(name: "DocsKitTests", dependencies: ["DocsKit", "ToolKit"]),

        // The xcode-bridge plugin: Xcode's own MCP tools, opened and kept on one project.
        .target(name: "XcodeKit", dependencies: ["SuiteVersion", "ToolKit"]),
        .executableTarget(name: "ios-xcode", dependencies: ["XcodeKit", "SuiteVersion", "ToolKit"]),
        .testTarget(name: "XcodeKitTests", dependencies: ["XcodeKit", "ToolKit"]),

        // The swift-language-server plugin: Xcode's sourcekit-lsp, told what Claude Code leaves out.
        .target(name: "LanguageServerKit", dependencies: ["ToolKit"]),
        .executableTarget(name: "ios-lsp", dependencies: ["LanguageServerKit", "SuiteVersion", "ToolKit"]),
        // Told of an Xcode project's files by Xcode's build service. A program of its own: the library is large, and only
        // a session that asked for the files of app targets starts it.
        .executableTarget(name: "ios-build-server", dependencies: ["LanguageServerKit", "ToolKit", .product(name: "SwiftBuild", package: "swift-build")]),
        .testTarget(name: "LanguageServerKitTests", dependencies: ["LanguageServerKit", "ToolKit"]),

        // The xcode-cloud plugin: Xcode Cloud's builds, through the App Store Connect API.
        .target(name: "XcodeCloudKit", dependencies: ["ToolKit"]),
        .executableTarget(name: "ios-cloud", dependencies: ["XcodeCloudKit", "SuiteVersion", "ToolKit"]),
        .testTarget(name: "XcodeCloudKitTests", dependencies: ["XcodeCloudKit", "ToolKit"]),

        // What the plugins put before an agent: the texts' limits in words.
        .testTarget(name: "PluginTests", dependencies: ["DeviceKit", "DocsKit", "LanguageServerKit", "ToolKit", "XcodeCloudKit", "XcodeKit"]),
    ]
)
