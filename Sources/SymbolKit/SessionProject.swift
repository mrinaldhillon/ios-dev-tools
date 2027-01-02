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

    init?(near directory: String) {
        guard let found = Self.candidates(near: directory).first else { return nil }
        self = found
    }

    /// The one that is meant. Of several none is taken.
    static func only(near directory: String) throws -> SessionProject? {
        let found = candidates(near: directory)
        guard found.count < 2 else { throw DerivedDataLocator.LocatorError.severalProjects(found.map(\.path)) }
        return found.first
    }

    private init(path: String, root: String, isPackage: Bool) { (self.path, self.root, self.isPackage) = (path, root, isPackage) }

    /// The projects that somebody who works in `directory` can mean. Those in the folder itself come first, then its own package: a project
    /// below a package is an example of its. Then those up to two levels down (repository/App/App.xcodeproj) or, for a folder inside a
    /// project, in the one directly above: a project further down there is a neighbour's. Nor is one above a repository's top the
    /// project: that folder holds other checkouts. Without a project, packages in a repository are one together.
    static func candidates(near directory: String) -> [SessionProject] {
        let here = IndexQuerier.canonical(directory), above = (here as NSString).deletingLastPathComponent
        func found(_ paths: [String], in root: String) -> [SessionProject]? { paths.isEmpty ? nil : paths.map { SessionProject(path: $0, root: root, isPackage: false) } }
        if let found = found(bundles(in: here), in: here) { return found }
        let itself = [SessionProject(path: here, root: here, isPackage: true)]
        if access(here + "/Package.swift", F_OK) == 0 { return itself }
        if let found = found(entries(here).flatMap(bundles), in: here) { return found }
        if access(here + "/.git", F_OK) != 0, let found = found(bundles(in: above), in: above) { return found }
        return sessionPackages(in: here, settings: Settings()).isEmpty ? [] : itself
    }

    static func hasXcodeProject(_ folder: String) -> Bool { !bundles(in: folder).isEmpty }

    private static func entries(_ folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") && $0 != "Pods" }.sorted().map { folder + "/" + $0 }
    }

    /// A folder's workspaces, else its projects. What lies in a project's own bundle is none of them.
    private static func bundles(in folder: String) -> [String] {
        guard !folder.hasSuffix(".xcodeproj"), !folder.hasSuffix(".xcworkspace") else { return [] }
        let all = entries(folder), workspaces = all.filter { $0.hasSuffix(".xcworkspace") }
        return workspaces.isEmpty ? all.filter { $0.hasSuffix(".xcodeproj") } : workspaces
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
