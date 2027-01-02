import Foundation

/// A plugin's one folder for what it builds and remembers: `~/Library/Caches/ios-dev-tools/<plugin>`, or the one a setting names. Its server,
/// its commands and its hooks all find it here, in a terminal and in Xcode alike. Everything in it can be made or got again.
///
/// Not `CLAUDE_PLUGIN_DATA`: Claude Code gives that to hooks and servers alone, and another one in each of its homes.
public struct CacheFolder: Sendable {
    public let path: String
    /// Where the versions before 0.25 kept theirs. Nil where a setting names the folder.
    private let old: String?

    public init(_ plugin: String, setting: String, in environment: [String: String]) {
        let library = (environment["HOME"] ?? NSHomeDirectory()) + "/Library"
        let named = environment[setting].flatMap { $0.hasPrefix("/") ? $0 : nil }
        path = named ?? library + "/Caches/ios-dev-tools/" + plugin
        old = named == nil ? library + "/Application Support/ios-dev-tools" : nil
    }

    /// Removes the folders of earlier versions, by their names there. What `moves`, for it is not built again by itself, comes here first.
    public func replaceOld(_ names: [String], moving moves: (String) -> Bool = { _ in false }) {
        let files = FileManager.default
        for folder in names.compactMap({ name in old.map { $0 + "/" + name } }) where files.fileExists(atPath: folder) {
            for entry in ((try? files.contentsOfDirectory(atPath: folder)) ?? []).filter(moves) where !files.fileExists(atPath: path + "/" + entry) {
                try? files.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                // Where it cannot be moved it is not lost: the folder stays.
                guard rename(folder + "/" + entry, path + "/" + entry) == 0 || errno == ENOENT else { return }
            }
            try? files.removeItem(atPath: folder)
        }
        if let old { rmdir(old) } // once it is empty
    }
}
