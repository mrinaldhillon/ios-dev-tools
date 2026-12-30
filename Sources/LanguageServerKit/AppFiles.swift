import CryptoKit
import Foundation
import ToolKit

/// The Xcode project whose targets' files get their build settings from Xcode, and the folder of this program's own that
/// holds what the language server keeps of them. There is one folder for each checkout, outside the project and outside
/// Xcode's DerivedData: nothing is written into either, and a build in Xcode is not in the way.
public struct AppFiles: Sendable, Equatable {
    /// The `.xcodeproj`, by its real path. Never a workspace: that can take in files from anywhere, where a project
    /// and its packages say what they hold.
    public var project: String
    public var folder: String
    public var platform: Platform
    /// Nil: the first scheme Xcode lists.
    public var scheme: String?

    public init(project: String, folder: String, platform: Platform, scheme: String?) {
        self.project = project
        self.folder = folder
        self.platform = platform
        self.scheme = scheme
    }

    var root: String { (project as NSString).deletingLastPathComponent }
    /// What the language server is told as a folder. It holds the file that names this program as its build server, and no more.
    var workspace: String { folder + "/workspace" }
    var store: String { folder + "/index-store" }
    var database: String { folder + "/index-database" }
    /// The compiler's cache of Apple's modules for the index. Shared with the one Xcode's tool fills, the compiler finds
    /// one module at two paths and refuses both.
    var modules: String { folder + "/module-cache" }
    var derived: String { folder + "/derived-data" }
    var state: String { folder + "/state.json" }
    var lock: String { folder + "/lock" }

    /// The project of the first of `roots` that holds one, with its folder below `settings.home`.
    init?(roots: [String], settings: Settings) {
        guard settings.appFiles, let found = roots.lazy.compactMap(xcodeProject(in:)).first else { return nil }
        let root = (found as NSString).deletingLastPathComponent
        let digest = SHA256.hash(data: Data(found.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let name = String((root as NSString).lastPathComponent.map { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) ? $0 : "_" })
        self.init(project: found, folder: real(settings.home) + "/" + name + "-" + digest, platform: settings.platform ?? (isForIPhone(root) ? .iphone : .mac), scheme: settings.scheme)
    }

    /// Makes the folder, for this user alone, and the file that tells Apple's server to start `program` as its build server.
    func prepare(program: String) throws {
        do {
            for folder in [folder, workspace] {
                try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            let told: [String: Any] = ["name": "ios-lsp", "version": suiteVersion, "bspVersion": "2.2.0", "languages": ["c", "cpp", "objective-c", "objective-cpp", "swift"],
                                       "argv": [program, "build-server", project, folder, platform.rawValue] + (scheme.map { [$0] } ?? [])]
            try JSONSerialization.data(withJSONObject: told, options: [.sortedKeys, .withoutEscapingSlashes]).write(to: URL(fileURLWithPath: workspace + "/buildServer.json"), options: .atomic)
        } catch {
            throw Refusal("cannot write \(folder): \(error.localizedDescription)")
        }
    }

    /// The files whose change means that Xcode has to be asked again what the targets hold: the project's own, in
    /// the format before Xcode 27 and the one since. A package's manifest is a Swift file, and watched as one.
    var projectFiles: [String] { ["project.pbxproj", "project.xcproj"].map { project + "/" + $0 } }
}

/// A folder's Xcode project by its real path; of several the first by name.
func xcodeProject(in root: String) -> String? {
    ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).sorted().first { $0.hasSuffix(".xcodeproj") }.map { real(root + "/" + $0) }
}

extension Platform {
    /// What Xcode builds for, as its tools name it.
    var destination: String {
        switch self {
        case .iphone: "generic/platform=iOS"
        case .simulator: "generic/platform=iOS Simulator"
        case .mac: "generic/platform=macOS"
        }
    }
}

/// What Xcode says of a project: each target that has source files, and the compiler's arguments for each file.
struct Described: Equatable {
    struct File: Equatable {
        var arguments: [String]
        /// Names the file's entry in the index, as in Xcode's own.
        var output: String
        var directory: String
    }
    struct Target: Equatable {
        /// Xcode's own identifier.
        var id: String
        var name: String
        /// The identifiers of the targets whose modules this one's files import, directly or through a product.
        var dependencies: [String] = []
        var files: [String: File] = [:]
    }
    var targets: [Target] = []
    var scheme = ""
    /// What could not be found out, and what it costs.
    var faults: [String] = []
}

/// A run of `xcrun xcindex-test`, the program in Xcode that tests what Xcode's own index asks the build system. Apple says
/// of it that it is for diagnosis and may change or go. Nothing else gives the arguments for a package's files inside an
/// Xcode project, nor builds the modules a file imports without building the app.
struct XcodeIndexTool {
    var app: AppFiles
    var run: Runner

    private func call(_ scheme: String, _ actions: [String], patience: TimeInterval) throws -> CommandResult {
        let choice = ["-scheme", scheme, "-destination", app.platform.destination, "-all-targets"]
        var argv = ["/usr/bin/xcrun", "xcindex-test", "-project", app.project, "-derivedDataPath", app.derived]
        for action in ["create-build-description"] + actions { argv += ["--", action] + choice }
        let done = try run(argv + ["--", "quit"], patience)
        // All that Xcode said in the last run of each kind, for a person who asks why.
        try? Data((argv.joined(separator: " ") + "\nexit \(done.status)\n" + done.text + "\n" + done.stderr).utf8)
            .write(to: URL(fileURLWithPath: "\(app.folder)/last-\(actions.last ?? "run").log"), options: .atomic)
        return done
    }

    /// The scheme that was asked for, else the first that Xcode lists.
    func scheme() throws -> String {
        if let scheme = app.scheme { return scheme }
        let done = try run(["/usr/bin/xcrun", "xcodebuild", "-list", "-json", "-project", app.project], 120)
        let text = done.text
        guard done.status == 0, let brace = text.firstIndex(of: "{"), let told = try? JSONSerialization.jsonObject(with: Data(text[brace...].utf8)) as? [String: Any],
              let schemes = (told["project"] as? [String: Any])?["schemes"] as? [String], let first = schemes.sorted().first else {
            throw Refusal("xcodebuild -list names no scheme of \(app.project): \(lastWords(of: done))")
        }
        return first
    }

    /// The targets and their files' arguments. About a second once Xcode has described the project, about ten the first time.
    func describe() throws -> Described {
        let scheme = try scheme()
        let done = try call(scheme, ["list-indexables", "print-index-build-settings"], patience: 300)
        guard done.status == 0 else { throw Refusal("xcindex-test did not describe \(app.project) for the scheme \(scheme): \(lastWords(of: done))") }
        var described = try Described(said: done.text, app: app)
        described.scheme = scheme
        return described
    }

    /// Builds the modules that the targets' files import, and no app. Nil when it did; else what Xcode said.
    func prepare(scheme: String, patience: TimeInterval) -> String? {
        do {
            let done = try call(scheme, ["prepare"], patience: patience)
            let errors = done.text.split(separator: "\n").filter { $0.hasPrefix("error: ") || $0.contains(": error: ") }
            if done.status == 0, errors.isEmpty { return nil }
            return errors.isEmpty ? "xcindex-test ended with exit \(done.status): \(lastWords(of: done))" : errors.prefix(20).map { String($0.prefix(400)) }.joined(separator: "\n")
        } catch {
            return "\(error)"
        }
    }
}

private func lastWords(of done: CommandResult) -> String {
    let lines = (done.text + "\n" + done.stderr).split(separator: "\n").filter { !$0.allSatisfy(\.isWhitespace) }
    return (lines.filter { $0.contains("error") }.last ?? lines.last).map { String($0.prefix(400)) } ?? "it said nothing"
}

extension Described {
    /// Reads what `xcindex-test` printed for `list-indexables` and `print-index-build-settings`: its progress, with the
    /// graph of the targets' dependencies in it, each target's name with its identifier, and one JSON value.
    init(said: String, app: AppFiles) throws {
        // The tool writes the value in one piece, and it can land in the middle of a line of what it lists.
        var settings: [String: [String: Any]]?, rest = said, from = said.startIndex
        while settings == nil, let begin = said.range(of: "{\n", range: from..<said.endIndex) {
            from = begin.upperBound
            guard let end = said.range(of: "\n}", range: begin.upperBound..<said.endIndex),
                  let value = try? JSONSerialization.jsonObject(with: Data(said[begin.lowerBound..<end.upperBound].utf8)) as? [String: [String: Any]],
                  value.values.contains(where: { $0["settings"] is [String: Any] }) else { continue }
            settings = value
            rest = String(said[..<begin.lowerBound]) + said[end.upperBound...]
        }
        guard let settings else { throw Refusal("xcindex-test printed no build settings for \(app.project)") }
        let lines = rest.split(separator: "\n", omittingEmptySubsequences: false)

        var names: [String: String] = [:] // by identifier
        for (at, line) in lines.enumerated() where line.hasPrefix("--- ") && at + 1 < lines.count && lines[at + 1].hasPrefix("id: ") {
            names[String(lines[at + 1].dropFirst(4))] = String(line.dropFirst(4))
        }
        let spelling = Spelling(of: [app.root, app.folder])
        for (id, body) in settings.sorted(by: { $0.key < $1.key }) {
            var target = Target(id: id, name: names[id] ?? id)
            for (path, entry) in body["settings"] as? [String: [String: Any]] ?? [:] {
                guard let output = entry["outputFilePath"] as? String, !output.isEmpty,
                      var arguments = entry.first(where: { $0.key.hasSuffix("ASTCommandArguments") })?.value as? [String] else { continue }
                arguments = arguments.map(spelling.real)
                if let cache = arguments.firstIndex(of: "-module-cache-path"), cache + 1 < arguments.count { arguments[cache + 1] = app.modules }
                let directory = arguments.lastIndex(of: "-working-directory").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil } ?? app.root
                target.files[spelling.real(path)] = File(arguments: arguments, output: output, directory: directory)
            }
            if !target.files.isEmpty { targets.append(target) }
        }
        guard !targets.isEmpty else { throw Refusal("Xcode names no source file of \(app.project)") }
        dependencies(from: lines)
    }

    /// Sets each target's dependencies from the graph in the progress, which names a target by its name and its project.
    /// A target is found in it by its name, so one whose name two targets share gets none.
    private mutating func dependencies(from lines: [Substring]) {
        var graph: [String: [String]] = [:], last: String?
        for line in lines {
            if let found = line.wholeMatch(of: /\s+Target '(.+)' in project '(.+?)'(?: \(no dependencies\))?/) {
                last = "\(found.1)\n\(found.2)"
                graph[last!] = graph[last!] ?? []
            } else if let found = line.wholeMatch(of: /\s+➜ \w+ dependency on target '(.+)' in project '(.+)'/), let last {
                graph[last]?.append("\(found.1)\n\(found.2)")
            } else if !line.hasPrefix(" ") {
                last = nil
            }
        }
        guard !graph.isEmpty else {
            faults.append("Xcode's tool printed no graph of the targets' dependencies, so a file can be answered from an older state of a module it imports, after that module changed")
            return
        }
        func nodes(named name: String) -> [String] { graph.keys.filter { $0.hasPrefix(name + "\n") } }
        var node: [String: String] = [:], target: [String: String] = [:] // a target's place in the graph, and back
        for one in targets where targets.filter({ $0.name == one.name }).count == 1 && nodes(named: one.name).count == 1 {
            node[one.id] = nodes(named: one.name)[0]
            target[node[one.id]!] = one.id
        }
        var unplaced: [String] = []
        for at in targets.indices {
            guard let from = node[targets[at].id] else { unplaced.append(targets[at].name); continue }
            var found: Set<String> = [], seen: Set<String> = [from], next = graph[from] ?? []
            while let here = next.popLast() {
                guard seen.insert(here).inserted else { continue }
                if let id = target[here] { found.insert(id) } else { next += graph[here] ?? [] } // through a product or a bundle of resources
            }
            targets[at].dependencies = found.sorted()
        }
        if !unplaced.isEmpty {
            faults.append("the dependencies of \(unplaced.joined(separator: ", ")) are not known, since the name is not that of one target in Xcode's graph: "
                + "a file of theirs can be answered from an older state of a module it imports")
        }
    }
}

/// Xcode's tools write a path without the `/private` that macOS puts before `/tmp` and `/var`, and the compiler then finds
/// one module at two paths. `real` gives a text with these folders spelled as they are on disk.
struct Spelling {
    private var pairs: [(short: String, added: String)] = []

    init(of folders: [String]) {
        for folder in folders {
            let short = (folder as NSString).standardizingPath
            if short != folder, folder.hasSuffix(short) { pairs.append((short, String(folder.dropLast(short.count)))) }
        }
    }

    func real(_ text: String) -> String {
        var text = text
        for (short, added) in pairs {
            var from = text.startIndex
            while let found = text.range(of: short, range: from..<text.endIndex) {
                let before = text[..<found.lowerBound], after = text[found.upperBound...]
                // The start of a path: nothing of a path stands before it in this argument, as in `-I/tmp/x` and `-fmap=/tmp/x`.
                let starts = !(before.split(separator: "=", omittingEmptySubsequences: false).last ?? "").contains("/")
                if starts, after.isEmpty || after.hasPrefix("/") {
                    text.replaceSubrange(found, with: added + short)
                    from = text.index(found.lowerBound, offsetBy: added.count + short.count)
                } else {
                    from = found.upperBound
                }
            }
        }
        return text
    }
}

/// What differs once any of these files is written again, as one word.
func stamp(of files: [String]) -> String {
    var hash = SHA256()
    for path in files.sorted() {
        var state = stat()
        let found = stat(path, &state) == 0
        hash.update(data: Data("\(path)\n\(found ? "\(state.st_mtimespec.tv_sec).\(state.st_mtimespec.tv_nsec) \(state.st_size) \(state.st_ino)" : "gone")\n".utf8))
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}
