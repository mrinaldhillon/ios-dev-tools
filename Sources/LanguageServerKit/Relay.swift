import Foundation
import ToolKit

/// How long a request waits for the server to have read again what changed. The first index of a large package takes longer.
private let indexing: TimeInterval = 5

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
    let server = try Server(argv, state: NSCondition()) { write($0, to: output) }
    started(server.pid)
    let inbox = Inbox(input, server: server, patience: patience)
    var frames = Frames(), watch: Watch?, first = true, talking = false, plain = false

    /// Sends one message on, with what the watching adds around it.
    func pass(_ bytes: Data) -> Bool {
        if first {
            first = false
            let opening = Opening(bytes, settings: settings, run: run)
            opening.notes.forEach(log)
            server.clear(opening.falseErrors)
            // Before the server reads any of the files, so that no change is missed between the two.
            if settings.watch { watch = Watch(opening.packages) }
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
            server.send(watch.look())
            if watch.owed {
                watch.owed = false
                server.ask("workspace/synchronize", ["index": true], patience: indexing)
            }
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
            case .nothing: if let watching { server.send(watching.look()) }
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
    let opening = Opening(asked, settings: settings, run: run)
    var lines = ["project: \(root)"]
    let server = try? run(["/usr/bin/xcrun", "--find", "sourcekit-lsp"], 5)
    lines.append("server: " + (server?.status == 0 ? server!.text.trimmingCharacters(in: .newlines) : "xcrun finds no sourcekit-lsp. Fix: sudo xcode-select -s /Applications/Xcode.app"))
    lines.append(opening.packages.isEmpty ? "packages: none, so the server knows each file by itself only" : "packages: " + opening.packages.joined(separator: "\n          "))
    if opening.leftOut > 0 { lines.append("left out: \(opening.leftOut) more packages") }
    lines.append("indexed for: " + (opening.triple ?? "this Mac") + (settings.platform != nil && (opening.triple != nil || settings.platform == .mac) ? " (IOS_LSP_PLATFORM)" : ""))
    if settings.watch {
        let begun = Date()
        let count = Watch(opening.packages).count
        lines.append("watched: \(count) Swift files, looked at in \(Int(Date().timeIntervalSince(begun) * 1000)) ms")
    } else {
        lines.append("watched: nothing (IOS_LSP_WATCH=0)")
    }
    return (lines + (faults + opening.faults).map { "fault: " + $0 }).joined(separator: "\n")
}
