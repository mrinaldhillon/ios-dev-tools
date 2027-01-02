// swift-tools-version: 6.4
import PackageDescription

// One package for the whole suite. Three of its package dependencies are Apple's and for the xcsym plugin: its build system, which
// knows how an Xcode project's files are compiled, the reader of the compiler's index, and the parser of Swift source. Each is
// pinned to the release whose number is that of Xcode's Swift (`xcrun swift --version`), since they work with the build service,
// the index library and the compiler inside the installed Xcode: change them together, and the versions in the plugin's
// THIRD-PARTY.txt, then run scripts/live-lsp. The fourth is the Model Context Protocol's own SDK, which every server is built on.
let package = Package(
    name: "ios-dev-tools",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-build.git", revision: "d14e22d4e6e4032f7bf60cfe517d4536de127f11"), // swift-6.4.4-RELEASE
        .package(url: "https://github.com/swiftlang/indexstore-db.git", revision: "64aa0b26913249c4e7c21d351a215fba02702003"), // swift-6.4.4-RELEASE
        .package(url: "https://github.com/swiftlang/swift-syntax.git", exact: "604.0.0"), // the same commit as swift-6.4.4-RELEASE
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "1.0.0"),
    ],
    targets: [
        // What every tool shares: what a tool is, running a command, refusing.
        .target(name: "ToolKit"),
        // The tools as an MCP server and as commands. Apart, so that a program which serves none does not hold the protocol's SDK.
        .target(name: "ServerKit", dependencies: ["ToolKit", .product(name: "MCP", package: "swift-sdk")]),
        // The suite's version, apart: a program that does not hold it stays the same file from release to release.
        .target(name: "SuiteVersion"),
        // Where the tests write, and that it goes.
        .target(name: "TestSupport", path: "Tests/TestSupport"),
        .testTarget(name: "ToolKitTests", dependencies: ["ServerKit", "TestSupport", "ToolKit", .product(name: "MCP", package: "swift-sdk")]),

        // The device plugin: simulators and phones.
        .target(name: "DeviceKit", dependencies: ["ToolKit"]),
        .executableTarget(name: "ios-device", dependencies: ["DeviceKit", "ServerKit", "SuiteVersion", "ToolKit"]),
        .testTarget(name: "DeviceKitTests", dependencies: ["DeviceKit", "TestSupport", "ToolKit"]),

        // The ios-docs plugin: facts about Apple's APIs from the installed iOS SDK.
        .target(name: "DocsKit", dependencies: ["SuiteVersion", "ToolKit"], linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "ios-docs", dependencies: ["DocsKit", "ServerKit", "SuiteVersion", "ToolKit"]),
        .testTarget(name: "DocsKitTests", dependencies: ["DocsKit", "TestSupport", "ToolKit"]),

        // The xcode-bridge plugin: Xcode's own MCP tools, opened and kept on one project.
        .target(name: "XcodeKit", dependencies: ["SuiteVersion", "ToolKit"]),
        .executableTarget(name: "ios-xcode", dependencies: ["XcodeKit", "SuiteVersion", "ToolKit"]),
        .testTarget(name: "XcodeKitTests", dependencies: ["XcodeKit", "TestSupport", "ToolKit"]),

        // The xcsym plugin: Xcode's sourcekit-lsp, told what Claude Code leaves out, and a project's index, kept and read.
        .target(name: "LanguageServerKit", dependencies: ["ToolKit"]),
        .testTarget(name: "LanguageServerKitTests", dependencies: ["LanguageServerKit", "TestSupport", "ToolKit"]),
        .target(name: "SymbolKit", dependencies: [
            "LanguageServerKit", "ToolKit",
            .product(name: "IndexStoreDB", package: "indexstore-db"), .product(name: "IndexStore", package: "indexstore-db"),
            .product(name: "SwiftParser", package: "swift-syntax"), .product(name: "SwiftSyntax", package: "swift-syntax"),
        ]),
        .executableTarget(name: "xcsym", dependencies: ["LanguageServerKit", "ServerKit", "SuiteVersion", "SymbolKit", "ToolKit"]),
        // Told of an Xcode project's files by Xcode's build service. A program of its own: the library is large, and only
        // a session that asked for the files of app targets starts it.
        .executableTarget(name: "xcsym-bsp", dependencies: ["LanguageServerKit", "ToolKit", .product(name: "SwiftBuild", package: "swift-build")]),
        // With the program, which some tests run as Claude Code does.
        .testTarget(name: "SymbolKitTests", dependencies: ["LanguageServerKit", "SuiteVersion", "SymbolKit", "TestSupport", "ToolKit", "xcsym"], exclude: ["Fixtures", "GroundTruth"]),

        // The xcode-cloud plugin: Xcode Cloud's builds, through the App Store Connect API.
        .target(name: "XcodeCloudKit", dependencies: ["ToolKit"]),
        .executableTarget(name: "ios-cloud", dependencies: ["ServerKit", "SuiteVersion", "ToolKit", "XcodeCloudKit"]),
        .testTarget(name: "XcodeCloudKitTests", dependencies: ["XcodeCloudKit", "TestSupport", "ToolKit"]),

        // What the plugins put before an agent: the texts' limits in words.
        .testTarget(name: "PluginTests", dependencies: ["DeviceKit", "DocsKit", "LanguageServerKit", "SymbolKit", "ToolKit", "XcodeCloudKit", "XcodeKit"]),
    ]
)

// Every target of the suite, the tests too, is compiled with these.
let shared: [SwiftSetting] = [
    .treatAllWarnings(as: .error),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]
for target in package.targets { target.swiftSettings = shared }
