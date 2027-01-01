import CryptoKit
import Foundation
import ToolKit

func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

public let supportHelp = """
    ios-device support [--unit PATH] [--ui PATH] [--check] [--force]

    Writes the plugin's test-support files into a project, which keeps them as its own committed copies:

      --unit PATH   ScreenState.swift, for a unit-test target that runs in the app: reads a screen's
                    accessibility elements in the app's own process and compares them with a recorded list
      --ui PATH     UITestSupport.swift, for a UI-test target: what VoiceOver says on a screen, element by
                    element, and the accessibility audit, which passes over what was judged a false alarm
      --check       writes nothing, and fails when a copy is missing, edited or not this version's
      --force       also replaces a copy that was edited by hand, or is newer than this plugin's

    PATH is a folder, or the .swift file to write. How each file is used stands at its head. The first line
    of a copy says which version wrote it: do not edit the copy, or the next version cannot replace it.
    """

/// The command `support`. Returns what it did in words, and throws for a copy that is not as it should be.
public func testSupport(_ words: [String], source: String, version: String) throws -> String {
    var targets: [(file: String, path: String)] = [], check = false, force = false
    var rest = words[...]
    while let word = rest.popFirst() {
        switch word {
        case "--check": check = true
        case "--force": force = true
        case "--unit", "--ui":
            guard let path = rest.popFirst() else { throw Refusal("\(word) takes a folder or a .swift file") }
            targets.append((word == "--unit" ? "ScreenState.swift" : "UITestSupport.swift", path))
        default: throw Refusal("\"\(word)\" is not one of --unit PATH, --ui PATH, --check and --force")
        }
    }
    guard !targets.isEmpty else { throw Refusal("name where the copies belong, with --unit PATH, --ui PATH or both") }
    guard !(check && force) else { throw Refusal("--check writes nothing, so it does not go with --force") }

    struct Copy { var path: String, body: Data, isCurrent = false, done = "written", wrong: String? = nil, isReplaceable = true }
    let files = FileManager.default
    let copies = try targets.map { target in
        guard let body = files.contents(atPath: source + "/" + target.file) else { throw Refusal("the plugin has no \(source)/\(target.file)") }
        var isFolder: ObjCBool = false
        var path = target.path
        if files.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue { path += (path.hasSuffix("/") ? "" : "/") + target.file }
        else if !path.hasSuffix(".swift") { throw Refusal("\(path) is neither a folder nor a .swift file") }
        var copy = Copy(path: path, body: body)
        guard let there = files.contents(atPath: path) else {
            copy.wrong = "is not there"
            return copy
        }
        copy.done = "updated"
        // The stamp: `// <tool> <version> sha256:<the rest of the file>`.
        let parts = there.split(separator: 0x0A, maxSplits: 1, omittingEmptySubsequences: false)
        let rest = parts.count == 2 ? Data(parts[1]) : Data()
        let stamp = String(decoding: parts[0], as: UTF8.self).firstMatch(of: /^\/\/ (\S+) (\S+) sha256:([0-9a-f]{64})/)
        if stamp.map({ $0.3 == sha256(rest) }) != true {
            (copy.wrong, copy.isReplaceable) = (stamp == nil ? "has no line that says which version wrote it" : "was edited by hand", false)
        } else if rest == body {
            copy.isCurrent = true
        } else if let stamp, stamp.1 == "ios-dev-tools", String(stamp.2).compare(version, options: .numeric) == .orderedDescending {
            (copy.wrong, copy.isReplaceable) = ("is newer than this plugin's: version \(stamp.2) wrote it, and this is \(version). Update the plugin", false)
        } else {
            copy.wrong = "is older than this plugin's: \(stamp.map { "\($0.1) \($0.2)" } ?? "") wrote it, and this is \(version)"
        }
        return copy
    }
    let refused = copies.filter { !$0.isCurrent && (check || !($0.isReplaceable || force)) }
    guard refused.isEmpty else {
        throw Refusal(refused.map { copy in
            "\(copy.path) \(copy.wrong ?? "")" + (copy.isReplaceable ? ". `ios-device support` without --check writes it" : ". Nothing was written; --force replaces it")
        }.joined(separator: "\n"))
    }
    return try copies.map { copy in
        if copy.isCurrent { return "\(copy.path): current" }
        let stamp = "// ios-dev-tools \(version) sha256:\(sha256(copy.body))  (a copy: do not edit; `ios-device support` renews it)\n"
        do { try (Data(stamp.utf8) + copy.body).write(to: URL(fileURLWithPath: copy.path), options: .atomic) }
        catch { throw Refusal("\(copy.path) was not written: \(error.localizedDescription)") }
        return "\(copy.path): \(copy.done). It belongs to the test target alone, not to the app's"
    }.joined(separator: "\n")
}
