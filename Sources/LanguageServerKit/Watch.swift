import Foundation

/// The watching Claude Code leaves out. The server reads a file again when its client tells it that the file changed
/// on disk, and Claude Code tells it nothing. `look` gives the messages that say what changed since the last look, and
/// `after` takes each message the client sends and gives those to send behind it.
final class Watch {
    /// A file the client has open: its address as the client writes it, and the text and version the server was last
    /// sent. The text is nil when it is not known, after a change sent as ranges.
    private struct Document { var address: String, text: String?, version: Int }
    /// What differs once a file is written again.
    private struct Stamp: Equatable { var seconds: Int, nanoseconds: Int, size: Int64, node: UInt64 }
    private enum Kind: Int { case created = 1, changed, deleted }

    static let interval: TimeInterval = 2
    /// How long to wait between two looks while the client is silent: looking takes at most a twentieth of the time.
    private(set) var interval = Watch.interval
    /// The server has files to read, and nothing has waited yet until it had: at the start those that changed since the
    /// last session, and then those it was told of.
    var owed = true
    var count: Int { files.count }

    private let folders: [String]
    /// Files that are watched beside the Swift files: an Xcode project's own. With them its files of build settings are.
    private let others: Set<String>
    private let started = Date()
    private let stale: Stale?
    private var files: [String: Stamp] = [:]
    /// When each file last changed or, one that is gone, was missed.
    private var times: [String: Double] = [:]
    private var looked = 0.0
    private var open: [String: Document] = [:] // by real path
    private var told: Set<String> = [] // files the looks do not see, reported at a save

    init(_ folders: [String], also others: [String] = [], stale: Stale? = nil) {
        self.folders = folders
        self.stale = stale
        self.others = Set(others)
        files = listed()
    }

    private func listed() -> [String: Stamp] {
        let begun = Date()
        looked = begun.timeIntervalSince1970
        var found: [String: Stamp] = [:]
        for folder in folders {
            walk(folder) { path, name, state in
                if name.hasSuffix(".swift") || !others.isEmpty && (others.contains(path) || name.hasSuffix(".xcconfig")) {
                    times[path] = changed(state)
                    found[path] = Stamp(seconds: state.st_mtimespec.tv_sec, nanoseconds: state.st_mtimespec.tv_nsec, size: state.st_size, node: state.st_ino)
                }
                return true
            }
        }
        interval = max(Self.interval, 20 * Date().timeIntervalSince(begun))
        return found
    }

    private func notice(_ changes: [(address: String, kind: Kind)]) -> Data {
        owed = true
        return frame(["jsonrpc": "2.0", "method": "workspace/didChangeWatchedFiles",
                      "params": ["changes": changes.map { ["uri": $0.address, "type": $0.kind.rawValue] as [String: Any] }]])
    }

    /// Tells the server what changed on disk, and lets it read each part before it hears of the next. `owing` is given the
    /// files that it has to read, with when each last changed, before it is told of them. False when there was nothing.
    @discardableResult
    func tell(_ server: Server, owing: ([String: Double]) -> Void = { _ in }) -> Bool {
        let old = files, parts = look()
        let read = files.filter { old[$0.key] != $0.value }.keys
        if !read.isEmpty { owing(times.filter { read.contains($0.key) }) }
        for (number, part) in parts.enumerated() {
            if number > 0 { _ = server.isIdle() }
            server.send(part)
        }
        let again = again(owing: owing) { server.isIdle() }
        if let again { server.send(again) }
        return !parts.isEmpty || again != nil
    }

    /// What changed on disk since the last look, as messages for the server: a notice, and the new text of each open file.
    /// Files made and removed come before those that changed, as a part of their own that the server has to have read before
    /// the next. It reads a changed file at once, with the list of its target's files as it was: it has to know of a new
    /// file before, or what the changed file uses of the new one is missing from its index, and stays so.
    func look() -> [Data] {
        let old = files
        files = listed()
        var kinds: [String: Kind] = [:]
        for (path, stamp) in files where old[path] != stamp { kinds[path] = old[path] == nil ? .created : .changed }
        for path in old.keys where files[path] == nil {
            kinds[path] = .deleted
            times[path] = Date().timeIntervalSince1970
        }
        var reshaped: [(String, Kind)] = [], changed: [(String, Kind)] = [], texts = Data()
        for (path, kind) in kinds.sorted(by: { $0.key < $1.key }) {
            let place = real(path), told = (open[place]?.address ?? address(of: path), kind)
            if kind == .changed { changed.append(told) } else { reshaped.append(told) }
            if kind != .deleted { texts += text(of: place) }
        }
        var parts: [Data] = []
        if !reshaped.isEmpty { parts.append(notice(reshaped) + (changed.isEmpty ? texts : Data())) }
        if !changed.isEmpty { parts.append(notice(changed) + texts) }
        return parts
    }

    /// The files that are to be read again though they did not change (`Stale`), as a message for the server; nil for none.
    /// They get a new entry in the index. So the server has to have read all that it has to read before, which `idle` waits
    /// for: of a file that it is to read for the old entry and for the new one, it writes one of the two.
    func again(owing: ([String: Double]) -> Void = { _ in }, idle: () -> Bool) -> Data? {
        guard let stale, case let early = stale.due(times, looked: looked, asking: false), !early.isEmpty else { return nil }
        owing(times.filter { early.contains($0.key) })
        guard idle(), case let due = stale.due(times, looked: looked), !due.isEmpty else { return nil }
        return notice(due.sorted().map { (open[real($0)]?.address ?? address(of: $0), .changed) })
    }

    /// Some file is to be read again, and `tell` has not yet said so.
    var isDue: Bool { stale.map { !$0.due(times, looked: looked, asking: false).isEmpty } ?? false }

    /// The message that gives the server an open file's text on disk; nothing when it has that text already.
    private func text(of place: String) -> Data {
        guard var document = open[place], let data = FileManager.default.contents(atPath: place),
              let text = String(validating: data, as: UTF8.self) else { return Data() }
        if let known = document.text, Self.same(known, text) { return Data() }
        document.text = text
        document.version += 1
        open[place] = document
        return change(document, to: text)
    }

    private func change(_ document: Document, to text: String) -> Data {
        frame(["jsonrpc": "2.0", "method": "textDocument/didChange", "params": [
            "textDocument": ["uri": document.address, "version": document.version] as [String: Any], "contentChanges": [["text": text]]] as [String: Any]])
    }

    /// Compared by their bytes, since Swift calls two spellings of an accented letter equal; and without the mark some
    /// files begin with, which is lost when a message is read.
    private static func same(_ one: String, _ other: String) -> Bool {
        func bare(_ text: String) -> Substring.UTF8View { text.utf8.starts(with: [0xEF, 0xBB, 0xBF]) ? text.utf8.dropFirst(3) : text.utf8[...] }
        return bare(one).elementsEqual(bare(other))
    }

    func after(_ message: [String: Any]) -> Data {
        guard let method = message["method"] as? String, method.hasPrefix("textDocument/did"), let params = message["params"] as? [String: Any],
              let document = params["textDocument"] as? [String: Any], let address = document["uri"] as? String, let path = path(at: address) else { return Data() }
        let place = real(path)
        let version = document["version"] as? Int ?? 0
        switch method {
        case "textDocument/didOpen":
            let before = open[place]
            var opened = Document(address: address, text: document["text"] as? String, version: version)
            defer { open[place] = opened }
            // The server passes over a second open, and keeps the text it has.
            if let before, let text = opened.text, before.text.map({ !Self.same($0, text) }) ?? true {
                opened.version = max(before.version, version) + 1
                return change(opened, to: text)
            }
        case "textDocument/didChange":
            let last = (params["contentChanges"] as? [[String: Any]])?.last
            open[place] = Document(address: address, text: last?["range"] == nil ? last?["text"] as? String : nil, version: version)
        case "textDocument/didClose":
            open[place] = nil
        case "textDocument/didSave":
            guard sees(place) else { return saved(address, at: path) }
            return look().reduce(Data(), +)
        default: break
        }
        return Data()
    }

    /// Whether `look` sees a file of this real path: in a package, and in no folder left out of it.
    private func sees(_ place: String) -> Bool {
        folders.map(real).contains { folder in
            place.hasPrefix(folder + "/") && !place.dropFirst(folder.count + 1).split(separator: "/").dropLast().contains(where: isLeftOut)
        }
    }

    /// The notice for a saved file that the looks do not see. One made since this program started is called created at
    /// its first save: the server takes a new file into its target only so, and reads the package again for it, which
    /// the save of an older file must not cost.
    private func saved(_ address: String, at path: String) -> Data {
        var state = stat(), new = false
        if told.insert(address).inserted, stat(path, &state) == 0 {
            new = Double(state.st_birthtimespec.tv_sec) + Double(state.st_birthtimespec.tv_nsec) / 1e9 >= started.timeIntervalSince1970
        }
        return notice([(address, new ? .created : .changed)])
    }
}
