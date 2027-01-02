import CryptoKit
public import Foundation
public import ToolKit

/// The Xcode project whose targets' files get their build settings from Xcode, and the folder of this program's own that
/// holds what the language server keeps of them. There is one folder for each checkout and platform, outside the project and outside
/// Xcode's DerivedData: nothing is written into either, and a build in Xcode is not in the way.
public struct AppFiles: Sendable, Equatable {
    /// The `.xcodeproj`, by its real path. Never a workspace: that can take in files from anywhere, where a project
    /// and its packages say what they hold.
    public var project: String
    public var folder: String
    public var platform: Platform

    public init(project: String, folder: String, platform: Platform) {
        self.project = project
        self.folder = folder
        self.platform = platform
    }

    public var root: String { (project as NSString).deletingLastPathComponent }
    /// What the language server is told as a folder. It holds the file that names this program as its build server, and no more.
    var workspace: String { folder + "/workspace" }
    public var store: String { folder + "/index-store" }
    var database: String { folder + "/index-database" }
    /// Where the modules are built that the files import.
    public var derived: String { folder + "/derived-data" }
    /// The compiler's cache of Apple's modules, one for all checkouts as Xcode has one for all projects: most of what an
    /// index takes on disk, and most of the time of a first one. The compiler removes from it what is no longer used.
    public var modules: String { (folder as NSString).deletingLastPathComponent + "/module-cache" }
    /// What Xcode writes of the project and its packages, and where it puts the packages that come from elsewhere.
    public var dump: String { folder + "/project.json" }
    var packages: String { folder + "/packages" }
    var state: String { folder + "/state.json" }
    var lock: String { folder + "/lock" }

    /// The project of the first of `roots` that holds one, with its folder below `settings.home`.
    init?(roots: [String], settings: Settings) {
        guard let found = roots.lazy.compactMap(xcodeProject(in:)).first else { return nil }
        let platform = settings.platform ?? (isForIPhone((found as NSString).deletingLastPathComponent) ? .iphone : .mac)
        self.init(project: found, folder: Self.folder(for: found, platform, settings), platform: platform)
    }

    /// This program's own folder for a project, or for the package of a manifest.
    static func folder(for project: String, _ platform: Platform, _ settings: Settings) -> String {
        let digest = SHA256.hash(data: Data(project.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let name = ((project as NSString).deletingLastPathComponent as NSString).lastPathComponent.map { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) ? $0 : "_" }
        return [real(settings.home) + "/" + String(name), digest, platform.rawValue].joined(separator: "-")
    }

    /// The project whose index holds a file: the nearest above it, for a file in no package; for a package's, where the
    /// project uses that package. None holds a `Package.swift`: the package manager compiles that. Nothing is read of a
    /// project that is not `inside`.
    init?(holding file: String, in package: String?, settings: Settings, program: String, inside: (String) -> Bool, run: Runner) {
        guard package.map({ file != $0 + "/Package.swift" }) ?? true else { return nil }
        var here = (file as NSString).deletingLastPathComponent
        while xcodeProject(in: here) == nil {
            guard here != "/", !here.isEmpty else { return nil }
            here = (here as NSString).deletingLastPathComponent
        }
        guard let app = AppFiles(roots: [here], settings: settings), inside(app.root) else { return nil }
        if let package {
            guard (try? app.prepare(program: program)) != nil, let used = try? app.localPackages(asking: true, run: run), used.contains(package) else { return nil }
        }
        self = app
    }

    /// Makes the folder, for this user alone, and the file that tells Apple's server to start `program` as its build server.
    func prepare(program: String) throws {
        do {
            for folder in [folder, workspace] {
                try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            let told: [String: Any] = ["name": "xcsym", "version": buildServerVersion, "bspVersion": "2.2.0", "languages": ["c", "cpp", "objective-c", "objective-cpp", "swift"],
                                       "argv": [program, project, folder, platform.rawValue]]
            try JSONSerialization.data(withJSONObject: told, options: [.sortedKeys, .withoutEscapingSlashes]).write(to: URL(fileURLWithPath: workspace + "/buildServer.json"), options: .atomic)
        } catch {
            throw Refusal("cannot write \(folder): \(error.localizedDescription)")
        }
    }

    /// The files whose change means that Xcode has to be asked again what the targets hold: the project's own, in
    /// the format before Xcode 27 and the one since, and the versions of its packages. A package's manifest is a Swift
    /// file, and watched as one.
    var projectFiles: [String] { ["project.pbxproj", "project.xcproj"].map { project + "/" + $0 } + [resolved] }
    private var resolved: String { project + "/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" }

    /// The folders whose Swift files are watched: the project's own, and those of `packages` that lie elsewhere.
    func watched(with packages: [String]) -> [String] { [root] + Set(packages).filter { !$0.hasPrefix(root + "/") && $0 != root }.sorted() }

    // MARK: Reading the project

    /// Has Xcode write down what the project and its local packages hold, into this folder. Versions of other packages are
    /// those the project has recorded: none is looked up anew, and nothing is written into the project.
    ///
    /// Of a package that a project uses, Xcode leaves out the tests. It gives them for a package that is listed beside the
    /// project, so the two are, in a workspace of this program's own. It names the project and the local packages that Xcode
    /// says the project uses, and no more.
    public func read(run: Runner) throws -> (written: Data, project: XcodeProject) {
        // One at a time, among the sessions of this checkout.
        let lock = open(folder + "/reading", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw Refusal("cannot open \(folder)/reading: \(String(cString: strerror(errno)))") }
        defer { close(lock) }
        while flock(lock, LOCK_EX) != 0, errno == EINTR {}
        let state = stamp(of: projectFiles)
        var listed = known(at: state)
        while true {
            try list(listed)
            let done = try run(["/usr/bin/xcrun", "xcodebuild", "-workspace", list, "-dumpPIF", dump, "-clonedSourcePackagesDirPath", packages,
                                "-onlyUsePackageVersionsFromResolvedFile", "-skipPackageUpdates",
                                "-IDECustomDerivedDataLocation=" + folder + "/xcodebuild"], 300) // it makes a folder there for its log, else in Xcode's own
            guard done.status == 0, let found = FileManager.default.contents(atPath: dump) else {
                throw Refusal("xcodebuild did not describe \(project): \(lastWords(of: done))"
                    + (FileManager.default.fileExists(atPath: resolved) ? "" : ". Where the project uses packages from elsewhere, resolve them first: xcodebuild -project \(project) -resolvePackageDependencies"))
            }
            let written = spelledAsOnDisk(found, root: root)
            let read = try XcodeProject(written)
            // It ends well, and writes a list without the project, when it cannot open that.
            guard read.isThere else {
                let why = (done.text + "\n" + done.stderr).firstMatch(of: #/Failed to load container at path: .*?"([^"]+)"/#)
                throw Refusal("Xcode cannot open \(project): \(why.map { String($0.1) } ?? lastWords(of: done))")
            }
            let used = Set(read.packages.map(real).filter { !$0.hasPrefix(packages + "/") })
            guard used.isSubset(of: listed) else { listed = used.union(listed).sorted(); continue } // ends: a package names finitely many others
            if written != found { try written.write(to: URL(fileURLWithPath: dump), options: .atomic) }
            Record.update(self) { record in
                record["project"] = project
                record["read"] = ["stamp": state, "packages": listed] as [String: Any]
            }
            return (written, read)
        }
    }

    /// The local packages whose files this project's index holds, their tests too. `asking`: Xcode is asked when the
    /// project has changed since it last was.
    func localPackages(asking: Bool, run: Runner) throws -> [String] {
        let state = stamp(of: projectFiles)
        if asking, (Record.read(self)["read"] as? [String: Any])?["stamp"] as? String != state { _ = try read(run: run) }
        return known(at: state)
    }

    private func known(at state: String) -> [String] {
        guard let read = Record.read(self)["read"] as? [String: Any], read["stamp"] as? String == state else { return [] }
        return (read["packages"] as? [String] ?? []).filter(isPackage)
    }

    private var list: String { folder + "/all.xcworkspace" }

    private func list(_ packages: [String]) throws {
        func escaped(_ path: String) -> String {
            [("&", "&amp;"), ("\"", "&quot;"), ("<", "&lt;"), (">", "&gt;")].reduce(path) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
        }
        let shared = list + "/xcshareddata/swiftpm", files = FileManager.default
        do {
            try files.createDirectory(atPath: shared, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let text = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Workspace version = \"1.0\">\n"
                + ([project] + packages).map { "   <FileRef location = \"absolute:\(escaped($0))\"></FileRef>\n" }.joined() + "</Workspace>\n"
            try Data(text.utf8).write(to: URL(fileURLWithPath: list + "/contents.xcworkspacedata"), options: .atomic)
            if let versions = files.contents(atPath: resolved) {
                try versions.write(to: URL(fileURLWithPath: shared + "/Package.resolved"), options: .atomic)
            } else {
                try? files.removeItem(atPath: shared + "/Package.resolved")
            }
        } catch {
            throw Refusal("cannot write \(list): \(error.localizedDescription)")
        }
    }
}

/// What differs once any of these files is written again, as one word.
func stamp(of files: [String]) -> String {
    files.map { path in
        var state = stat()
        return stat(path, &state) == 0 ? "\(state.st_mtimespec.tv_sec).\(state.st_mtimespec.tv_nsec)-\(state.st_size)-\(state.st_ino)" : "none"
    }.joined(separator: " ")
}

/// A folder's Xcode project by its real path; of several the first by name.
func xcodeProject(in root: String) -> String? {
    ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).sorted().first { $0.hasSuffix(".xcodeproj") }.map { real(root + "/" + $0) }
}

/// What answers for a project: Xcode's build service, or in a test a stand-in for it.
public protocol BuildSystem: Sendable {
    /// Reads the project again, and says what its targets hold.
    func describe() async throws -> Described
    /// The compiler's arguments for a target's file; nil for a file it does not hold.
    func arguments(of path: String, in target: String) async throws -> [String]?
    /// Builds the modules that these targets' files import, and no app. Nil when it did; else what Xcode said.
    func prepare(_ targets: [String]) async throws -> String?
    func close() async
}

/// What Xcode says of a project: each target that has source files.
public struct Described: Equatable, Sendable {
    public struct Target: Equatable, Sendable {
        /// Xcode's own identifier.
        public var id: String
        public var name: String
        /// The identifiers of the targets whose modules this one's files import, directly or through a product.
        public internal(set) var dependencies: [String] = []
        /// Each source file, with what names its entry in the index.
        public var files: [String: String] = [:]

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }
    public var targets: [Target] = []
    public var configuration = ""

    public init() {}

    /// Sets each target's dependencies from the graph of all: those it reaches, also through what has no files of its own,
    /// as a package's product. `variants` gives the target that stands for another here.
    public mutating func connect(_ graph: [String: [String]], variants: [String: String]) {
        let known = Set(targets.map(\.id))
        for at in targets.indices {
            var found: Set<String> = [], seen: Set<String> = [], next = graph[targets[at].id] ?? []
            while let here = next.popLast() {
                guard seen.insert(here).inserted else { continue }
                next += graph[here] ?? []
                let id = variants[here] ?? here
                if known.contains(id), id != targets[at].id { found.insert(id) }
            }
            targets[at].dependencies = found.sorted()
        }
    }
}

/// What is read here of the file that `xcodebuild -dumpPIF` writes of a project and its packages, for Xcode's build service.
public struct XcodeProject: Equatable, Sendable {
    /// The identifiers of all targets, but for the second form of a package's target that Xcode keeps for a dynamic
    /// library: it holds the same files, and each would be indexed twice.
    public var targets: [String] = []
    /// The target that stands for such a second form.
    public var variants: [String: String] = [:]
    /// The folders of the packages, those from elsewhere too.
    public var packages: [String] = []
    /// The list holds a project, and not packages alone.
    var isThere = false
    /// `Debug` where the project has it, else its default: what is inside `#if DEBUG` is then in the index.
    public var configuration = "Debug"

    public init(_ written: Data) throws {
        guard let objects = try? JSONSerialization.jsonObject(with: written) as? [[String: Any]] else { throw Refusal("xcodebuild -dumpPIF wrote no list of objects") }
        func contents(_ type: String) -> [[String: Any]] { objects.filter { $0["type"] as? String == type }.compactMap { $0["contents"] as? [String: Any] } }
        let all = contents("target")
        for target in all { if let id = target["guid"] as? String, let variant = target["dynamicTargetVariantGuid"] as? String { variants[variant] = id } }
        targets = all.compactMap { $0["guid"] as? String }.filter { variants[$0] == nil }
        func isPackage(_ project: [String: Any]) -> Bool { project["projectIsPackage"] as? String == "true" }
        packages = contents("project").filter(isPackage).compactMap { $0["projectDirectory"] as? String }
        isThere = contents("project").contains { !isPackage($0) }
        if let project = contents("project").first(where: { !isPackage($0) }),
           let names = (project["buildConfigurations"] as? [[String: Any]])?.compactMap({ $0["name"] as? String }), !names.contains("Debug") {
            configuration = project["defaultConfigurationName"] as? String ?? names.first ?? "Debug"
        }
    }
}

/// `written` with the project's folder spelled as it is on disk. Of a project below `/tmp` or `/var` Xcode writes some paths
/// without the `/private` that macOS puts before these, and the compiler then finds one module at two paths.
public func spelledAsOnDisk(_ written: Data, root: String) -> Data {
    let short = (root as NSString).standardizingPath
    guard short != root else { return written }
    return Data(["\"", "/"].reduce(String(decoding: written, as: UTF8.self)) { text, end in
        text.replacingOccurrences(of: "\"" + short + end, with: "\"" + root + end)
    }.utf8)
}

/// The end of what a command said, for a refusal.
public func lastWords(of done: CommandResult) -> String {
    let lines = (done.text + "\n" + done.stderr).split(separator: "\n").filter { !$0.allSatisfy(\.isWhitespace) }
    // An error whose reason stands on the lines below it ends in a colon.
    let error = lines.lastIndex { $0.contains("error") } ?? lines.indices.last
    let said = error.map { lines[$0].hasSuffix(":") ? lines[$0...].prefix(3) : lines[$0...$0] }?.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
    return said.map { String($0.prefix(600)) } ?? "it said nothing"
}
