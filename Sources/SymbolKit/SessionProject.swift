import Foundation
public import LanguageServerKit
import ToolKit

/// The project of a folder in which somebody works, as the note at a session's start and `xcsym status` find it.
struct SessionProject {
    /// The workspace, else the project, else the folder of a package or of several.
    let path: String
    /// The folder whose Swift files are the project's.
    let root: String
    let isPackage: Bool

    var folder: String { isPackage ? path : (path as NSString).deletingLastPathComponent }
    var name: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }

    /// Looks up to two levels down (repository/App/App.xcodeproj) and, for a folder inside a project, directly in the one above: a
    /// project further down there is a neighbour's. Nor is one above a repository's top the project: that folder holds other checkouts.
    /// A project below a package's folder is an example of its. Without a project, packages in a repository are one together.
    init?(near directory: String) {
        let here = IndexQuerier.canonical(directory), above = (here as NSString).deletingLastPathComponent
        let isPackage = access(here + "/Package.swift", F_OK) == 0
        if let found = Self.bundle(in: here, deep: !isPackage) {
            self.init(path: found, root: here, isPackage: false)
        } else if access(here + "/.git", F_OK) != 0, let found = Self.bundle(in: above, deep: false) {
            self.init(path: found, root: above, isPackage: false)
        } else if isPackage || !sessionPackages(in: here, settings: Settings()).isEmpty {
            self.init(path: here, root: here, isPackage: true)
        } else {
            return nil
        }
    }

    private init(path: String, root: String, isPackage: Bool) { (self.path, self.root, self.isPackage) = (path, root, isPackage) }

    /// A workspace at either level comes before a project.
    private static func bundle(in folder: String, deep: Bool) -> String? {
        func entries(_ folder: String) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") && $0 != "Pods" }.sorted().map { folder + "/" + $0 }
        }
        func isBundle(_ path: String) -> Bool { ["xcworkspace", "xcodeproj"].contains((path as NSString).pathExtension) }
        var found = entries(folder)
        if deep { found += found.filter { !isBundle($0) }.flatMap(entries) }
        return found.first { $0.hasSuffix(".xcworkspace") } ?? found.first { $0.hasSuffix(".xcodeproj") }
    }

    /// The indexes that answer for the project: Xcode's, the one a session's server keeps, and for packages their own.
    func stores(settings: Settings) -> [String] {
        [try? DerivedDataLocator.indexStorePath(projectPath: path, indexStorePath: nil),
         KeptIndex.find(projectPath: path, root: folder, in: settings.home)?.storePaths.first].compactMap { $0 }
            + (isPackage ? Coverage.packageStores(of: ProjectFiles(under: root).packages) : [])
    }
}

/// What the MCP tool `status` says of the project in `directory`, for a person.
public func indexStatus(of directory: String, settings: Settings) -> String {
    guard let project = SessionProject(near: directory) else { return "index: none, for there is no Xcode project and no package here" }
    let processor = RequestProcessor(keptFolder: settings.home)
    let answer = waiting {
        let answer = await Dispatcher.handle(name: "status", arguments: ["projectPath": project.path], processor: processor)
        await processor.shutdownAll()
        return answer
    }
    return "index of \(project.path)\n" + answer.text
}
