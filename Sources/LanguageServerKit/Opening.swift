import Foundation
import ToolKit

/// How the server is to prepare a package's modules for the files that import them: in full. By default it skips part of the
/// type checking, and then reports as missing what a macro made in another module: `@Model`'s conformances, for one. The
/// first index of a package with 126 files took as long either way. A session's server and the one that is asked for
/// issues share a package's index, so both are told the same: else each would prepare every module again for itself.
let preparation = (key: "backgroundPreparationMode", mode: "noLazy")

/// The client's first message as the server is to get it, and what was found on the way.
struct Opening {
    var frame: Data
    /// The packages named beside the client's own folders.
    var added: [String] = []
    /// The packages there were too many to name.
    var leftOut = 0
    /// What the packages are indexed for, when it is not this Mac.
    var triple: String?
    /// The folders that hold a package, as the server was told them.
    var packages: [String] = []
    /// Which files' errors to clear; nil for none.
    var falseErrors: FalseErrors?
    /// What could not be found out.
    var faults: [String] = []
    /// The Xcode project whose targets' files the server is to know, when that is switched on and a folder holds one.
    var app: AppFiles?
    /// The packages whose files are answered from the project's index, and which are therefore not named besides.
    var held: [String] = []
    /// The folders whose Swift files are watched: the packages and, with `app`, its project's folder.
    var watched: [String] { app.map { app in [app.root] + Set(packages + held).filter { !$0.hasPrefix(app.root + "/") && $0 != app.root }.sorted() } ?? packages }

    /// `frame` with every package named and to be prepared in full and, in a project for the iPhone, an iPhone as what packages are built for.
    /// Folders are named by their real paths, as in every message after it (`namedAsReal`).
    /// It is the same bytes when it is no `initialize`, or when there is nothing to change.
    /// `program`: what Apple's server is to start as its build server; nil writes nothing, to tell only what would be done.
    init(_ frame: Data, settings: Settings, program: String? = buildServerProgram, run: Runner) {
        self.frame = frame
        var message = message(in: frame)
        guard message["method"] as? String == "initialize", var params = message["params"] as? [String: Any] else { return }

        var folders = params["workspaceFolders"] as? [Any] ?? []
        if !(params["workspaceFolders"] is [Any]), let root = path(at: params["rootUri"]) ?? params["rootPath"] as? String, isFolder(root) {
            folders = [["uri": address(of: root), "name": (root as NSString).lastPathComponent]]
        }
        var renamed = false
        func inFull(_ value: Any?, _ path: String?, _ write: (String) -> String) -> Any? {
            guard let path, case let place = real(path), place != path else { return value }
            renamed = true
            return write(place)
        }
        params["rootUri"] = inFull(params["rootUri"], path(at: params["rootUri"]), address)
        params["rootPath"] = inFull(params["rootPath"], params["rootPath"] as? String) { $0 }
        folders = folders.map { folder in
            guard var folder = folder as? [String: Any] else { return folder }
            folder["uri"] = inFull(folder["uri"], path(at: folder["uri"]), address)
            return folder
        }
        let roots = folders.compactMap { path(at: ($0 as? [String: Any])?["uri"]) }.filter(isFolder)
        if let found = AppFiles(roots: roots, settings: settings) {
            do {
                if let program { try found.prepare(program: program) }
                // Before the others: the server asks its folders in their order which of them knows a file.
                folders.insert(["uri": address(of: found.workspace), "name": "ios-lsp"], at: 0)
                app = found
                do {
                    held = try found.localPackages(asking: program != nil, run: run)
                    // Below a folder that it was named, the server starts the package manager for a file it does not know, a
                    // new one or a `Package.swift`: that builds the whole package again, into the package's own folder.
                    if !isPackage(found.root) || held.contains(found.root) { folders.removeAll { path(at: ($0 as? [String: Any])?["uri"]) == found.root } }
                } catch {
                    faults.append("\(error). So the files of its targets are not known to the server, and its packages are by themselves")
                }
            } catch {
                faults.append("\(error), so the files of \(found.project)'s targets are not known to the server")
            }
        } else if settings.appFiles {
            faults.append("IOS_LSP_APP_FILES=1, and no folder of the session holds an .xcodeproj. A workspace alone is not read")
        }
        var wanting: [String] = []
        let found = settings.folders || settings.clear ? roots.flatMap { LanguageServerKit.packages(below: $0, run: run) { wanting.append($0) } } : []
        if settings.folders {
            var named = Set(roots + held)
            for package in found where named.insert(package).inserted {
                guard folders.count < mostFolders else { leftOut += 1; continue }
                folders.append(["uri": address(of: package), "name": (package as NSString).lastPathComponent])
                added.append(package)
            }
            faults += wanting
        }
        var asks = false
        if settings.clear, !roots.isEmpty {
            falseErrors = FalseErrors(roots: Set(roots), packages: Set(found + (app.map { [$0.root] } ?? [])))
            // A client that says it asks for errors is sent none, and what it is answered is not looked at here.
            if var able = params["capabilities"] as? [String: Any], var document = able["textDocument"] as? [String: Any], document["diagnostic"] != nil {
                document["diagnostic"] = nil
                able["textDocument"] = document
                params["capabilities"] = able
                asks = true
            }
        }
        packages = (roots + added).filter(isPackage)

        let given = params["initializationOptions"]
        var options = given as? [String: Any] ?? [:]
        let own = options["swiftPM"]
        var swiftPM = own as? [String: Any] ?? [:]
        let readable = (given == nil || given is NSNull || given is [String: Any]) && (own == nil || own is [String: Any])
        if readable, swiftPM["triple"] == nil, swiftPM["sdk"] == nil,
           let platform = settings.platform ?? (roots.contains(where: isForIPhone) ? .iphone : nil), let sdk = platform.sdk {
            if let target = target(for: platform, run: run) {
                swiftPM.merge(target) { $1 }
                options["swiftPM"] = swiftPM
                params["initializationOptions"] = options
                triple = target["triple"]
            } else {
                faults.append("xcrun names no \(sdk) SDK, so packages are indexed for this Mac. Fix: sudo xcode-select -s /Applications/Xcode.app")
            }
        }
        let prepares = readable && !packages.isEmpty && options[preparation.key] == nil
        if prepares {
            options[preparation.key] = preparation.mode
            params["initializationOptions"] = options
        }
        guard !added.isEmpty || triple != nil || renamed || asks || prepares || app != nil else { return }
        if !added.isEmpty || app != nil || params["workspaceFolders"] is [Any] { params["workspaceFolders"] = folders }
        message["params"] = params
        self.frame = LanguageServerKit.frame(message)
    }

    /// What it did, for the client's log.
    var notes: [String] {
        var notes: [String] = []
        if !added.isEmpty { notes.append("packages named to the server: " + added.joined(separator: ", ")) }
        if let app {
            notes.append("the files of the targets of \(app.project) are answered with Xcode's build settings for \(app.platform.rawValue); their index and built modules are in \(app.folder)")
        }
        if leftOut > 0 { notes.append("\(leftOut) more packages are not named: the server is told of at most \(mostFolders) folders") }
        if let triple {
            notes.append("packages are indexed for \(triple), so code for another platform, such as inside #if os(macOS), is not in the index "
                + "(IOS_LSP_PLATFORM: \(Platform.allCases.map(\.rawValue).joined(separator: ", ")))")
        }
        if falseErrors != nil {
            notes.append("errors are cleared for a file whose nearest project above it is an .xcodeproj or .xcworkspace, not a package (IOS_LSP_DIAGNOSTICS=all keeps them)")
        }
        return notes + faults
    }
}

/// The program that Apple's server is to start for the files of app targets: it lies beside this one.
public let buildServerProgram = (real(Bundle.main.executablePath ?? CommandLine.arguments[0]) as NSString).deletingLastPathComponent + "/ios-build-server"

/// `message` with its file named by the real path, or nil when it is named so already. The server knows a package's files by
/// their real paths alone: asked about one through a link, it answers that nothing uses a symbol that is used.
func namedAsReal(_ message: [String: Any]) -> [String: Any]? {
    guard var params = message["params"] as? [String: Any], var document = params["textDocument"] as? [String: Any],
          let path = path(at: document["uri"]), case let place = real(path), place != path else { return nil }
    var message = message
    document["uri"] = address(of: place)
    params["textDocument"] = document
    message["params"] = params
    return message
}
