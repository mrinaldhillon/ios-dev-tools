import Foundation
import ToolKit

/// Writes all of `data`. False when nobody reads it any more.
@discardableResult
func write(_ data: Data, to descriptor: Int32) -> Bool {
    data.withUnsafeBytes { bytes in
        var at = 0
        while at < bytes.count {
            let done = Darwin.write(descriptor, bytes.baseAddress! + at, bytes.count - at)
            if done >= 0 { at += done; continue }
            if errno == EINTR { continue }
            guard errno == EAGAIN else { return false }
            var wait = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
            poll(&wait, 1, -1)
        }
        return true
    }
}

/// The next bytes; empty at the end.
func read(from descriptor: Int32) -> Data {
    var buffer = [UInt8](repeating: 0, count: 1 << 16)
    while true {
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        if count >= 0 { return Data(buffer[..<count]) }
        if errno == EAGAIN {
            var wait = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            poll(&wait, 1, -1)
        } else if errno != EINTR { return Data() }
    }
}

/// The language server as a child process. What it writes goes to `pass` as it comes, but for the answers to this
/// program's own requests, which the client did not make.
final class Server: @unchecked Sendable {
    private static let own = "xcsym-"
    private let process = Process()
    private let input = Pipe(), said = Pipe()
    /// Guards what the threads share, and is signalled when any of it changes.
    let state: NSCondition
    private var asked = 0
    private var answered: [String: Data] = [:]
    private var passedOn = false
    private var falseErrors: FalseErrors?
    private var stale: Stale?
    /// Its exit status once it has ended. Read it with `state` locked.
    private(set) var status: Int32?

    var pid: pid_t { process.processIdentifier }

    /// `settings` name the folder that holds its temporary files.
    init(_ argv: [String], settings: Settings, state: NSCondition, pass: @escaping @Sendable (Data) -> Void) throws {
        self.state = state
        process.executableURL = URL(fileURLWithPath: argv[0])
        process.arguments = Array(argv.dropFirst())
        if let temporary = temporaryFolder(in: settings.home) { process.environment = ProcessInfo.processInfo.environment.merging(["TMPDIR": temporary]) { $1 } }
        process.standardInput = input
        process.standardOutput = said
        process.terminationHandler = { [self] process in
            process.terminationHandler = nil // it holds this object, which holds the process: neither would ever be freed
            state.withLock { status = process.terminationReason == .uncaughtSignal ? 128 + process.terminationStatus : process.terminationStatus }
            state.broadcast()
        }
        // A reader that has gone is an answer to a write here, and not the end of this program.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try process.run() } catch { throw Refusal("cannot start \(argv.joined(separator: " ")): \(error.localizedDescription)") }
        Thread.detachNewThread { [self] in passOn(to: pass) }
    }

    private func passOn(to pass: (Data) -> Void) {
        var frames = Frames()
        while case let chunk = read(from: said.fileHandleForReading.fileDescriptor), !chunk.isEmpty {
            frames.add(chunk)
            while let piece = frames.next() {
                switch piece {
                case .other(let bytes): pass(bytes)
                case .frame(let bytes):
                    if isOwn(bytes) { continue }
                    let (falseErrors, stale) = state.withLock { (self.falseErrors, self.stale) }
                    stale?.hear(bytes)
                    pass(falseErrors?.cleared(bytes) ?? bytes)
                }
            }
        }
        pass(frames.rest())
        try? said.fileHandleForReading.close()
        state.withLock { passedOn = true }
        state.broadcast()
    }

    private func isOwn(_ frame: Data) -> Bool {
        guard frame.range(of: Data(Self.own.utf8)) != nil, case let message = message(in: frame), message["method"] == nil,
              let id = message["id"] as? String, id.hasPrefix(Self.own) else { return false }
        state.withLock { answered[id] = frame }
        state.broadcast()
        return true
    }

    /// From here on the false errors are cleared, and the server's log on the index is heard. Set before the server is
    /// sent its first message, it misses none.
    func clear(_ errors: FalseErrors?, hearing stale: Stale? = nil) { state.withLock { (falseErrors, self.stale) = (errors, stale) } }

    @discardableResult
    func send(_ data: Data) -> Bool { write(data, to: input.fileHandleForWriting.fileDescriptor) }

    /// A request of this program's own, and its answer; nil after `patience` seconds without one, or when the server ends.
    @discardableResult
    func ask(_ method: String, _ params: [String: Any], patience: TimeInterval) -> [String: Any]? {
        asked += 1
        let id = Self.own + String(asked)
        guard send(frame(["jsonrpc": "2.0", "id": id, "method": method, "params": params])) else { return nil }
        wait(patience) { answered[id] != nil || status != nil }
        return state.withLock { answered.removeValue(forKey: id) }.map(message(in:))
    }

    /// Waits until the server has read all that it has to. False when that took too long: the first index of a large
    /// package takes longer.
    func isIdle(within patience: TimeInterval = 5) -> Bool { ask("workspace/synchronize", ["index": true], patience: patience) != nil }

    var hasEnded: Bool { state.withLock { status != nil } }

    private func wait(_ patience: TimeInterval, until done: () -> Bool) {
        let end = patience == .infinity ? Date.distantFuture : Date().addingTimeInterval(patience)
        state.withLock { while !done(), state.wait(until: end) {} }
    }

    /// Gives the server `patience` seconds to end by itself, and stops it when it does not.
    func end(within patience: TimeInterval) {
        for signal in [SIGTERM, SIGKILL] {
            wait(signal == SIGTERM ? patience : 2) { status != nil }
            state.withLock { if status == nil { _ = kill(pid, signal) } }
        }
    }

    func closeInput() { try? input.fileHandleForWriting.close() }

    /// Closes the server's input, which ends it, and gives its exit status once its last words are passed on.
    func finish() -> Int32 {
        closeInput()
        wait(.infinity) { status != nil }
        wait(1) { passedOn } // a child of the server's may hold its output open
        return state.withLock { status } ?? 1
    }
}
