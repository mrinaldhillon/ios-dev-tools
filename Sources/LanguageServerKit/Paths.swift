import Foundation

/// The path with every symbolic link followed, as the server spells it. Of a file that is not there, its folder's.
public func real(_ path: String) -> String {
    if let found = realpath(path, nil) {
        defer { free(found) }
        return String(cString: found)
    }
    let parts = path as NSString
    let folder = parts.deletingLastPathComponent
    guard !folder.isEmpty, folder != path else { return path }
    return (real(folder) as NSString).appendingPathComponent(parts.lastPathComponent)
}

private let plain = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/".utf8)

/// The address of a file. Written here, since `URL(fileURLWithPath:)` looks at the disk and may add a slash.
func address(of path: String) -> String {
    "file://" + path.utf8.map { plain.contains($0) ? String(UnicodeScalar($0)) : String(format: "%%%02X", $0) }.joined()
}

/// The path a file's address names; nil for any other address.
func path(at address: Any?) -> String? {
    guard let address = address as? String, address.lowercased().hasPrefix("file://"),
          let slash = address.dropFirst(7).firstIndex(of: "/") else { return nil }
    return String(address[slash...]).removingPercentEncoding
}

func isFolder(_ path: String) -> Bool {
    var folder: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
}

/// Folders with no source of the project's own in them. Folders whose name begins with a dot are left out too.
private let leftOut: Set<String> = ["DerivedData", "node_modules", "Pods", "Carthage"]

func isLeftOut(_ folder: some StringProtocol) -> Bool { folder.hasPrefix(".") || leftOut.contains(String(folder)) }

/// Calls `each` with the path and the state on disk of every file below `folder`, leaving out the folders that hold
/// no source and following no link to a folder. Ends early when `each` answers false.
func walk(_ folder: String, deepest: Int = .max, _ each: (_ path: String, _ name: String, _ state: stat) -> Bool) {
    guard let start = strdup(folder) else { return }
    defer { free(start) }
    var roots: [UnsafeMutablePointer<CChar>?] = [start, nil]
    guard let tree = fts_open(&roots, FTS_PHYSICAL | FTS_COMFOLLOW | FTS_NOCHDIR, nil) else { return }
    defer { fts_close(tree) }
    while let entry = fts_read(tree) {
        let level = Int(entry.pointee.fts_level)
        switch Int32(entry.pointee.fts_info) {
        case FTS_D:
            let path = String(cString: entry.pointee.fts_path)
            if level > 0, level > deepest || isLeftOut((path as NSString).lastPathComponent) { fts_set(tree, entry, FTS_SKIP) }
        case FTS_F, FTS_SL:
            let path = String(cString: entry.pointee.fts_path)
            var state = stat()
            guard stat(path, &state) == 0, state.st_mode & S_IFMT == S_IFREG else { continue }
            if !each(path, (path as NSString).lastPathComponent, state) { return }
        default: continue
        }
    }
}
