import Foundation
import ToolKit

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

/// What the caller's environment switches.
public struct Settings: Sendable {
    /// Name every package to the server.
    public var folders = true
    /// Tell the server of files that changed on disk.
    public var watch = true
    /// Clear the errors of files the server has no build settings for.
    public var clear = true
    /// Answer the question for a file's issues.
    public var issues = true
    /// Nil: an iPhone where the project is for one, else this Mac.
    public var platform: Platform?
    /// Answer for the files of an Xcode project's targets too, from the build settings Xcode gives.
    public var appFiles = false
    /// The scheme Xcode is asked with. Nil: the first it lists.
    public var scheme: String?
    /// Where the index of app files is kept, a folder a checkout.
    public var home = NSHomeDirectory() + "/Library/Application Support/ios-dev-tools/lsp"

    public init(folders: Bool = true, watch: Bool = true, clear: Bool = true, issues: Bool = true, platform: Platform? = nil) {
        self.folders = folders
        self.watch = watch
        self.clear = clear
        self.issues = issues
        self.platform = platform
    }

    /// The settings, and what is wrong with them.
    public static func read(_ environment: [String: String]) -> (settings: Settings, faults: [String]) {
        var settings = Settings(), faults: [String] = []
        settings.folders = environment["IOS_LSP_FOLDERS"] != "0"
        settings.watch = environment["IOS_LSP_WATCH"] != "0"
        settings.clear = environment["IOS_LSP_DIAGNOSTICS"] != "all"
        settings.issues = environment["IOS_LSP_ISSUES"] != "0"
        settings.appFiles = environment["IOS_LSP_APP_FILES"] == "1"
        if let scheme = environment["IOS_LSP_SCHEME"], !scheme.isEmpty { settings.scheme = scheme }
        if let home = environment["IOS_LSP_HOME"], home.hasPrefix("/") { settings.home = real(home) }
        if let name = environment["IOS_LSP_PLATFORM"], !name.isEmpty {
            settings.platform = Platform(rawValue: name)
            if settings.platform == nil {
                faults.append("IOS_LSP_PLATFORM is \(jsonText(name)), which is none of \(Platform.allCases.map(\.rawValue).joined(separator: ", ")): it is not used")
            }
        }
        return (settings, faults)
    }
}

/// The server opens each package it is told of, so a repository with very many is not opened whole.
let mostFolders = 64

/// The folders below `root` that hold a `Package.swift`, real and sorted, without `root` itself. In a git repository
/// they are the files git tracks, in submodules too, or would offer to add; elsewhere, those a walk of a few seconds finds.
/// `fault` is told what may be missing.
func packages(below root: String, run: Runner, fault: (String) -> Void = { _ in }) -> [String] {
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
    } else {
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
