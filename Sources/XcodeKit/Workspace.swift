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
        return named.hasPrefix("/") ? named : URL(fileURLWithPath: named, relativeTo: URL(fileURLWithPath: directory)).standardizedFileURL.path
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

/// The first Swift file under a folder, as a path within it: the same one each time.
/// It looks at 4,000 entries at most, and not into hidden or build folders.
func firstSwiftFile(under directory: String) -> String? {
    let skipped: Set<String> = ["DerivedData", "Pods", "Carthage", "node_modules", "build"]
    var waiting = [""], seen = 0
    while !waiting.isEmpty, seen < 4000 {
        let folder = waiting.removeFirst()
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory + "/" + folder)) ?? []).sorted()
        seen += names.count
        for name in names where !name.hasPrefix(".") && !skipped.contains(name) {
            let inside = folder.isEmpty ? name : folder + "/" + name
            if name.hasSuffix(".swift"), name != "Package.swift" { return inside }
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: directory + "/" + inside, isDirectory: &isFolder), isFolder.boolValue,
               !name.contains(".") { waiting.append(inside) }
        }
    }
    return nil
}
