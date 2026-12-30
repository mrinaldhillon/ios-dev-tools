import Foundation

/// Which files' errors are false. The server has no build settings for a file outside every package, such as an app
/// target's: it then finds no module the file imports, and says so. The nearest marker above a file decides, from its folder up
/// to the client's folder it lies in: a package first means the errors are real, an Xcode project or workspace first that they are
/// false, and none that they are real. A file in none of the client's folders is judged by what is on disk, up to `/`.
final class FalseErrors {
    private let roots: Set<String>, packages: Set<String>
    private var decided: [String: Bool] = [:] // by folder

    /// Real paths: the client's folders, and the packages below them.
    init(roots: Set<String>, packages: Set<String>) {
        self.roots = roots
        self.packages = packages
    }

    /// `frame` with no errors in it when it reports false ones; else the same bytes.
    func cleared(_ frame: Data) -> Data {
        guard frame.range(of: Data("publishDiagnostics".utf8)) != nil, case var message = message(in: frame),
              message["method"] as? String == "textDocument/publishDiagnostics", var params = message["params"] as? [String: Any],
              (params["diagnostics"] as? [Any])?.isEmpty == false, let path = path(at: params["uri"]),
              isOutsidePackages((real(path) as NSString).deletingLastPathComponent) else { return frame }
        params["diagnostics"] = [Any]()
        message["params"] = params
        return LanguageServerKit.frame(message)
    }

    private func isOutsidePackages(_ folder: String) -> Bool {
        if let known = decided[folder] { return known }
        let answer = decide(folder)
        decided[folder] = answer
        return answer
    }

    private func decide(_ folder: String) -> Bool {
        let named = roots.contains { folder == $0 || folder.hasPrefix($0 == "/" ? $0 : $0 + "/") }
        var here = folder
        while true {
            let manifest = FileManager.default.fileExists(atPath: here + "/Package.swift")
            if named ? packages.contains(here) : manifest { return false }
            if !manifest, let names = try? FileManager.default.contentsOfDirectory(atPath: here),
               names.contains(where: { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") }) { return true }
            if roots.contains(here) || here == "/" || here.isEmpty { return false }
            here = (here as NSString).deletingLastPathComponent
        }
    }
}
