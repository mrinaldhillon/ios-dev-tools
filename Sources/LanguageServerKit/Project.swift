import Foundation
public import ToolKit

/// What a project's packages are indexed for: the other side of a `#if os(...)` is then not in the index.
public enum Platform: String, CaseIterable, Sendable {
    case iphone, simulator, mac

    var sdk: String? {
        switch self {
        case .iphone: "iphoneos"
        case .simulator: "iphonesimulator"
        case .mac: nil
        }
    }
}

/// What the program reads from the environment, each with what it does: the program's help, and what the plugin's page has to name.
public let settingNames: [(name: String, about: String)] = [
    ("XCSYM_PLATFORM", "iphone, simulator or mac: what packages and app targets are indexed for. Unset, an iPhone where the project's root "
        + "holds an Xcode project for one, else this Mac"),
    ("XCSYM_DISABLE_GET_DIAGNOSTICS=1", "switch `get_diagnostics` off: the command refuses, and the MCP server does not offer the tool"),
    ("XCSYM_DISABLE_PLAN_RENAME=1", "have `plan_rename` refuse every request"),
    ("XCSYM_HOME", "where its own folders are kept (default ~/Library/Application Support/ios-dev-tools/xcsym)"),
    ("XCSYM_DB_DIR", "where the databases go that the symbol tools look up in (default the temporary folder)"),
    ("XCSYM_WATCH=0", "do not tell the language server of files that changed on disk, and keep no index"),
    ("XCSYM_FOLDERS=0", "do not name the project's packages to the language server"),
    ("XCSYM_DIAGNOSTICS=all", "pass on every error, also the false ones of files outside a package"),
]

/// What the caller's environment switches.
public struct Settings: Sendable {
    /// Name every package to the server.
    public var folders = true
    /// Tell the server of files that changed on disk.
    public var watch = true
    /// Clear the errors of files the server has no build settings for.
    public var clear = true
    /// Answer the question for a file's issues.
    public var diagnostics = true
    /// Nil: an iPhone where the project is for one, else this Mac.
    public var platform: Platform?
    /// Where the index of app files is kept, a folder a checkout.
    public var home = NSHomeDirectory() + "/Library/Application Support/ios-dev-tools/xcsym"

    public init(folders: Bool = true, watch: Bool = true, clear: Bool = true, diagnostics: Bool = true, platform: Platform? = nil) {
        self.folders = folders
        self.watch = watch
        self.clear = clear
        self.diagnostics = diagnostics
        self.platform = platform
    }

    /// The settings, and what is wrong with them.
    public static func read(_ environment: [String: String]) -> (settings: Settings, faults: [String]) {
        var settings = Settings(), faults: [String] = []
        settings.folders = environment["XCSYM_FOLDERS"] != "0"
        settings.watch = environment["XCSYM_WATCH"] != "0"
        settings.clear = environment["XCSYM_DIAGNOSTICS"] != "all"
        settings.diagnostics = environment["XCSYM_DISABLE_GET_DIAGNOSTICS"] != "1"
        if let home = environment["XCSYM_HOME"], home.hasPrefix("/") { settings.home = real(home) }
        if let name = environment["XCSYM_PLATFORM"], !name.isEmpty {
            settings.platform = Platform(rawValue: name)
            if settings.platform == nil {
                faults.append("XCSYM_PLATFORM is \(jsonText(name)), which is none of \(Platform.allCases.map(\.rawValue).joined(separator: ", ")): it is not used")
            }
        }
        return (settings, faults)
    }
}

/// The server opens each package it is told of, so a repository with very many is not opened whole.
let mostFolders = 64

/// The folders below `root` that hold a `Package.swift`, real and sorted, without `root` itself. In a git repository
/// they are the files git tracks, in submodules too, or would offer to add; elsewhere, those a walk of a few seconds finds.
/// `fault` is told what may be missing. Without `walks`, a folder outside git has none.
func packages(below root: String, walks: Bool = true, run: Runner, fault: (String) -> Void = { _ in }) -> [String] {
    var found: [String] = []
    /// No program that the repository's own settings name is started: not its file watcher, nor one that fetches a missing file.
    func git(_ words: String...) -> [String]? {
        let argv = ["/usr/bin/git", "-C", root, "--no-optional-locks", "--no-lazy-fetch", "-c", "core.fsmonitor=false",
                    "ls-files", "-z"] + words + ["--", ":(glob)**/Package.swift"]
        guard let done = try? run(argv, 10), done.status == 0 else { return nil }
        return done.stdout.split(separator: 0).map { root + "/" + String(decoding: $0, as: UTF8.self) }
    }
    if let tracked = git("--cached", "--recurse-submodules") ?? git("--cached") {
        let others = git("--others", "--exclude-standard")
        if others == nil { fault("git did not list the files that are not added to it in \(root), so a package that is not added is not named") }
        found = tracked + (others ?? [])
    } else if walks {
        let end = Date().addingTimeInterval(5)
        walk(root, deepest: 8) { path, name, _ in
            if name == "Package.swift" { found.append(path) }
            return Date() < end
        }
        if Date() >= end { fault("\(root) is no git repository and too large to look through, so a package may not be named") }
    }
    let folders = Set(found.map { real(($0 as NSString).deletingLastPathComponent) }.filter(isPackage))
    return folders.subtracting([real(root)]).sorted()
}

/// The Swift packages in a session's folder of which an index is kept where the folder holds no Xcode project: the folder itself and, in
/// a git repository, the packages below it. Outside of one a folder can hold anything, such as all the projects on this Mac.
public func sessionPackages(in directory: String, settings: Settings, run: Runner = SystemCommand.run) -> [String] {
    let root = real(directory)
    return Array(((isPackage(root) ? [root] : []) + (settings.folders ? packages(below: root, walks: false, run: run) : [])).prefix(mostFolders))
}

private let longestProjectFile = 8 << 20

/// Whether a folder holds an Xcode project whose project file names an iPhone SDK.
func isForIPhone(_ root: String) -> Bool {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
    for project in names where project.hasSuffix(".xcodeproj") {
        for file in ["project.pbxproj", "project.xcproj"] { // the format before Xcode 27 and the one since
            let path = "\(root)/\(project)/\(file)"
            var state = stat()
            // A pipe or a device in a file's place would never end the read.
            guard stat(path, &state) == 0, state.st_mode & S_IFMT == S_IFREG, let handle = FileHandle(forReadingAtPath: path) else { continue }
            defer { try? handle.close() }
            let text = String(decoding: (try? handle.read(upToCount: longestProjectFile)) ?? Data(), as: UTF8.self)
            if text.contains("IPHONEOS_DEPLOYMENT_TARGET") || text.firstMatch(of: /SDKROOT"?\s*[=:]\s*"?iphoneos/) != nil { return true }
        }
    }
    return false
}

/// SwiftPM's `triple` and `sdk` for a platform of the selected Xcode; nil for this Mac, or when `xcrun` names none.
func target(for platform: Platform, run: Runner) -> [String: String]? {
    guard let name = platform.sdk else { return nil }
    func asked(_ what: String) -> String? {
        guard let done = try? run(["/usr/bin/xcrun", "--sdk", name, what], 5), done.status == 0 else { return nil }
        return done.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard let sdk = asked("--show-sdk-path"), sdk.hasPrefix("/"),
          let version = asked("--show-sdk-version"), version.wholeMatch(of: /[0-9]+(\.[0-9]+)*/) != nil else { return nil }
    return ["triple": "arm64-apple-ios\(version)" + (platform == .simulator ? "-simulator" : ""), "sdk": sdk]
}
