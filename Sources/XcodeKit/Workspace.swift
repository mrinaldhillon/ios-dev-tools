import Foundation

/// A path with its symbolic links followed, so that two spellings of one place compare equal.
func real(_ path: String) -> String {
    URL(fileURLWithPath: path).resolvingSymlinksInPath().path
}

/// The folder that holds `.git` at or above `directory`, else `directory` itself. Found by
/// looking, with no `git` command, so a worktree (whose `.git` is a file) is a root too.
public func repositoryRoot(of directory: String) -> String {
    var here = URL(fileURLWithPath: real(directory))
    let start = here.path
    while true {
        if FileManager.default.fileExists(atPath: here.appendingPathComponent(".git").path) { return here.path }
        let above = here.deletingLastPathComponent()
        if above.path == here.path { return start }
        here = above
    }
}

/// Whether a folder decides (it holds a workspace or a project), and its workspace when it holds
/// exactly one of the deciding kind. Two of a kind decide for none: a guess would be wrong.
private func decision(in directory: String) -> (decides: Bool, workspace: String?) {
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []).filter { !$0.hasPrefix(".") }
    for kind in [".xcworkspace", ".xcodeproj"] {
        let found = names.filter { $0.hasSuffix(kind) }.sorted()
        if !found.isEmpty { return (true, found.count == 1 ? directory + "/" + found[0] : nil) }
    }
    return (false, nil)
}

/// Which Xcode workspace is this project's. One rule for every command:
/// `IOS_XCODE_WORKSPACE` when set; else the repository root's one `.xcworkspace`, else its one
/// `.xcodeproj`; else, only when the root has neither, the same in `directory` and each folder
/// above it below the root, nearest first; else the root itself when it holds a `Package.swift`.
public func findWorkspace(from directory: String, environment: [String: String]) -> String? {
    if let named = environment["IOS_XCODE_WORKSPACE"], !named.isEmpty {
        return named.hasPrefix("/") ? URL(fileURLWithPath: named).path
            : URL(fileURLWithPath: named, relativeTo: URL(fileURLWithPath: directory)).standardizedFileURL.path
    }
    let root = repositoryRoot(of: directory)
    let top = decision(in: root)
    if top.decides { return top.workspace }
    var here = real(directory)
    while here != root, here.hasPrefix(root + "/") {
        let found = decision(in: here)
        if found.decides { return found.workspace }
        here = URL(fileURLWithPath: here).deletingLastPathComponent().path
    }
    return FileManager.default.fileExists(atPath: root + "/Package.swift") ? root : nil
}

/// The folder a workspace's files are in: a package's folder is its own, a project's is its parent.
func projectDirectory(of workspace: String) -> String {
    workspace.hasSuffix(".xcworkspace") || workspace.hasSuffix(".xcodeproj")
        ? URL(fileURLWithPath: workspace).deletingLastPathComponent().path : workspace
}

/// Whether an identifier names a window of Xcode.app, and not a workspace of the headless service.
func isWindow(_ identifier: String) -> Bool { identifier.hasPrefix("windowtab-") }

/// The identifier of `workspace` among those a bridge can reach. A window of Xcode.app comes first:
/// while Xcode.app has a workspace open, the service cannot open it, and a copy it held may be broken.
func identifier(of workspace: String, in reachable: [String: String]) -> String? {
    let held = reachable.filter { real($0.value) == real(workspace) }.keys.sorted()
    return held.first(where: isWindow) ?? held.first
}

/// A Swift package that a workspace lists as its own member.
struct Package: Equatable {
    let folder: String
    /// How Xcode names the folder in the path of a file: `App/Sources/A.swift`, or `Group/App/Sources/A.swift`.
    let name: String
}

/// The Swift packages a workspace lists as its own members, in its order. A project's packages are
/// not among them: Xcode names their files in another way.
func packages(of workspace: String) -> [Package] {
    guard workspace.hasSuffix(".xcworkspace"),
          let data = FileManager.default.contents(atPath: workspace + "/contents.xcworkspacedata") else { return [] }
    let members = WorkspaceMembers(in: URL(fileURLWithPath: workspace).deletingLastPathComponent().path)
    let parser = XMLParser(data: data)
    parser.delegate = members
    parser.parse()
    return members.found.filter { FileManager.default.fileExists(atPath: $0.folder + "/Package.swift") }
}

/// Reads the members of a workspace from its `contents.xcworkspacedata`.
private final class WorkspaceMembers: NSObject, XMLParserDelegate {
    var found: [Package] = []
    private let container: String
    /// The groups around the element being read: each one's folder, and its name in a file's path.
    private var groups: [(folder: String, name: String)]

    init(in container: String) {
        self.container = container
        groups = [(container, "")]
    }

    func parser(_: XMLParser, didStartElement element: String, namespaceURI _: String?, qualifiedName _: String?, attributes: [String: String]) {
        guard element == "FileRef" || element == "Group" else { return }
        // group: is from the group around it, container: from the workspace's folder, absolute: from the disk's root.
        let parts = (attributes["location"] ?? "").split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let (kind, path) = (parts[0], parts.count == 2 ? parts[1] : "")
        let base = kind == "absolute" ? "/" : kind == "container" ? container : groups.last!.folder
        let folder = path.isEmpty ? base : URL(fileURLWithPath: base).appendingPathComponent(path).standardizedFileURL.path
        let own = attributes["name"] ?? URL(fileURLWithPath: folder).lastPathComponent
        let name = groups.last!.name.isEmpty ? own : groups.last!.name + "/" + own
        if element == "Group" { groups.append((folder, name)) } else { found.append(Package(folder: folder, name: name)) }
    }

    func parser(_: XMLParser, didEndElement element: String, namespaceURI _: String?, qualifiedName _: String?) {
        if element == "Group" { groups.removeLast() }
    }
}

/// The package a path opens by itself: its folder, its manifest, or the workspace Xcode keeps inside it.
func packageOpened(by path: String) -> String {
    let path = URL(fileURLWithPath: path).path
    for ending in ["/.swiftpm/xcode/package.xcworkspace", "/.swiftpm/xcode", "/Package.swift"] where path.hasSuffix(ending) {
        return String(path.dropLast(ending.count))
    }
    return path
}

/// The first few Swift files under a folder, shallowest first, as paths within it: the same each time.
/// It looks at 4,000 entries at most, and not into hidden or build folders.
func swiftFiles(under directory: String, atMost limit: Int = 12) -> [String] {
    var found: [String] = []
    let skipped: Set<String> = ["DerivedData", "Pods", "Carthage", "node_modules", "build"]
    var waiting = [""], seen = 0
    while !waiting.isEmpty, seen < 4000, found.count < limit {
        let folder = waiting.removeFirst()
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory + "/" + folder)) ?? []).sorted()
        seen += names.count
        for name in names where !name.hasPrefix(".") && !skipped.contains(name) {
            let inside = folder.isEmpty ? name : folder + "/" + name
            if name.hasSuffix(".swift"), name != "Package.swift" { found.append(inside) }
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: directory + "/" + inside, isDirectory: &isFolder), isFolder.boolValue,
               !name.contains(".") { waiting.append(inside) }
        }
    }
    return Array(found.prefix(limit))
}

/// Whether a workspace's folder is a worktree of another checkout: its `.git` is a file that
/// points into that checkout's `worktrees`. A submodule's `.git` is a file too, and is not one.
func isWorktree(_ root: String) -> Bool {
    var isFolder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: root + "/.git", isDirectory: &isFolder), !isFolder.boolValue else { return false }
    return (try? String(contentsOfFile: root + "/.git", encoding: .utf8))?.contains("/worktrees/") ?? false
}

func isFolder(_ path: String) -> Bool {
    var isFolder: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
}
