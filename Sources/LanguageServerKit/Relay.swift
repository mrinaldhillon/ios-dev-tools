public import Foundation
public import ToolKit

/// What the client sends, read on a thread of its own: the end of its stream is then seen also while the server reads
/// nothing, and also where the stream is a named pipe, whose end macOS's `poll` does not report.
private final class Inbox: @unchecked Sendable {
    enum Mail { case bytes(Data), nothing, end }
    private let server: Server
    private var bytes = Data(), closed = false // guarded by the server's state

    /// Once the client has gone the server has `patience` seconds to end, so that none is left behind.
    init(_ input: Int32, server: Server, patience: TimeInterval) {
        self.server = server
        Thread.detachNewThread { [self] in
            while case let chunk = read(from: input), !chunk.isEmpty {
                server.state.withLock { bytes += chunk }
                server.state.broadcast()
            }
            server.state.withLock { closed = true }
            server.state.broadcast()
            server.end(within: patience)
        }
    }

    /// What has come, once something has; `nothing` after `silence` seconds; the end when either side has ended.
    func next(silence: TimeInterval?) -> Mail {
        let limit = silence.map { Date().addingTimeInterval($0) } ?? .distantFuture
        return server.state.withLock {
            while true {
                if server.status != nil { return .end }
                if !bytes.isEmpty { defer { bytes = Data() }; return .bytes(bytes) }
                if closed { return .end }
                if !server.state.wait(until: limit) { return .nothing }
            }
        }
    }
}

/// Runs the language server `argv` between a client's two streams until one of them ends, and gives its exit status.
/// `started` is called with the server's process. Every message goes on as it came, but for the first.
public func relay(
    _ argv: [String], settings: Settings, input: Int32 = 0, output: Int32 = 1, patience: TimeInterval = 10,
    run: @escaping Runner = SystemCommand.run, started: (pid_t) -> Void = { _ in }, log: (String) -> Void
) throws -> Int32 {
    _ = fcntl(output, F_SETNOSIGPIPE, 1)
    let server = try Server(argv, settings: settings, state: NSCondition()) { write($0, to: output) }
    started(server.pid)
    let inbox = Inbox(input, server: server, patience: patience)
    var frames = Frames(), watch: Watch?, first = true, talking = false, plain = false

    /// Sends one message on, with what the watching adds around it.
    func pass(_ bytes: Data) -> Bool {
        if first {
            first = false
            let opening = Opening(bytes, settings: settings, run: run)
            opening.notes.forEach(log)
            // Only the build server for app files can have a file read again that did not change.
            let stale = opening.app.map { Stale($0) }
            server.clear(opening.falseErrors, hearing: stale)
            // Before the server reads any of the files, so that no change is missed between the two.
            if settings.watch { watch = Watch(opening.watched, also: opening.app?.projectFiles ?? [], stale: stale) }
            return server.send(opening.frame)
        }
        talking = true // not before: the client waits for the answer to its first message, and so does this
        var message = message(in: bytes), bytes = bytes
        if let real = namedAsReal(message) {
            message = real
            bytes = frame(real)
        }
        guard let watch else { return server.send(bytes) }
        // A request, and not a notice or an answer; nor the last one, which needs no index.
        if message["id"] != nil, let method = message["method"] as? String, method != "shutdown" {
            watch.tell(server)
            // A file's outline is in its text, and needs no index. Where the wait was too short, as for a package's first
            // index, the next question waits again.
            if watch.owed, method != "textDocument/documentSymbol", server.isIdle() { watch.owed = false }
        }
        return server.send(bytes + watch.after(message))
    }

    /// Sends on all that is whole. False when the server reads no more.
    func passWhole() -> Bool {
        while !plain {
            guard frames.beginsAsFrame else { plain = true; break }
            guard let piece = frames.next() else { return true }
            switch piece {
            case .frame(let bytes): if !pass(bytes) { return false }
            case .other(let bytes):
                plain = true
                if !server.send(bytes) { return false }
            }
        }
        // Bytes that are no message: they and all after them go on as they come, and nothing can be added between them.
        return server.send(frames.rest())
    }

    reading: while passWhole() {
        while true {
            let watching = !plain && talking ? watch : nil
            switch inbox.next(silence: watching?.interval) {
            case .bytes(let bytes): frames.add(bytes); continue reading
            case .nothing: watching?.tell(server)
            case .end: break reading
            }
        }
    }
    server.send(frames.rest()) // what the client's end cut short
    return server.finish()
}

/// What the program would do in a project, for a person who wonders why the server does not know a file.
public func status(of directory: String, settings: Settings, faults: [String], run: Runner = SystemCommand.run) -> String {
    let root = real(directory)
    let asked = frame(["method": "initialize", "params": ["workspaceFolders": [["uri": address(of: root), "name": ""]]]])
    let opening = Opening(asked, settings: settings, program: nil, run: run)
    var lines = ["project: \(root)"]
    let server = try? run(["/usr/bin/xcrun", "--find", "sourcekit-lsp"], 5)
    lines.append("server: " + (server?.status == 0 ? server!.text.trimmingCharacters(in: .newlines) : "xcrun finds no sourcekit-lsp. Fix: sudo xcode-select -s /Applications/Xcode.app"))
    lines.append(opening.packages.isEmpty ? "packages: none, so the server knows each file by itself only" : "packages: " + opening.packages.joined(separator: "\n          "))
    if opening.leftOut > 0 { lines.append("left out: \(opening.leftOut) more packages") }
    lines.append("indexed for: " + (opening.triple ?? "this Mac") + (settings.platform != nil && (opening.triple != nil || settings.platform == .mac) ? " (XCSYM_PLATFORM)" : ""))
    if settings.watch {
        let begun = Date()
        let count = Watch(opening.watched).count
        lines.append("watched: \(count) Swift files, looked at in \(Int(Date().timeIntervalSince(begun) * 1000)) ms")
    } else {
        lines.append("watched: nothing (XCSYM_WATCH=0)")
    }
    var appFaults: [String] = []
    if let app = opening.app {
        let record = Record.read(app)
        lines.append("app files: the targets of \(app.project), for \(app.platform.rawValue)")
        lines.append("  kept in: \(app.folder)")
        if let kept = KeptRecord(record), let keeper = kept.keeper, kept.isKept {
            lines.append("  kept up to date by the process \(keeper.pid), `xcsym mcp` of a session" + (kept.owed.isEmpty ? "" : "; \(kept.owed.count) files are still to be read"))
        } else {
            lines.append("  kept up to date by nobody now: `xcsym mcp`, which each session with this plugin runs, does that")
        }
        if let described = record["described"] as? [String: Any] {
            lines.append("  Xcode named \(described["files"] ?? 0) files in \(described["targets"] ?? 0) targets with the configuration \(described["configuration"] ?? "?") at \(described["at"] ?? "?")")
            appFaults += described["faults"] as? [String] ?? []
        } else {
            lines.append("  Xcode has not been asked yet: a session's first Edit of a Swift file or LSP call starts the server")
        }
        if let prepared = record["prepared"] as? [String: Any] {
            let ok = prepared["ok"] as? Bool == true
            lines.append("  modules: " + (ok ? "built" : "NOT built, so answers come from what was built before") + " at \(prepared["at"] ?? "?"), in \(prepared["seconds"] ?? "?") s")
            if !ok, let said = prepared["said"] as? String { appFaults.append("Xcode said of the modules: " + said) }
        }
    }
    if opening.app == nil, settings.watch {
        for package in sessionPackages(in: root, settings: settings, run: run) {
            let record = Record.read(AppFiles.folder(for: package + "/Package.swift", usualPlatform(of: root, settings), settings) + "/state.json"), kept = KeptRecord(record)
            if let fault = record["fault"] as? String { appFaults.append("\(package): \(fault)") }
            guard let kept else {
                lines.append("kept index: none yet of \(package): a session's first question about it starts that")
                continue
            }
            lines.append("kept index: " + kept.indexStorePath)
            lines.append("  " + (kept.keeper.flatMap { kept.isKept ? "kept up to date by the process \($0.pid), `xcsym mcp` of a session" : nil } ?? "kept up to date by nobody now"))
        }
    }
    return (lines + (faults + opening.faults + appFaults).map { "fault: " + $0 }).joined(separator: "\n")
}
