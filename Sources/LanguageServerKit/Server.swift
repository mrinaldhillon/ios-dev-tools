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

/// The language server as a child process. What it writes goes to `output` as it comes, but for the answers to this
/// program's own requests, which the client did not make.
final class Server: @unchecked Sendable {
    private static let own = "ios-lsp-"
    private let process = Process()
    private let input = Pipe(), said = Pipe()
    /// Guards what the threads share, and is signalled when any of it changes.
    let state: NSCondition
    private var asked = 0
    private var answered: Set<String> = []
    private var passedOn = false
    private var falseErrors: FalseErrors?
    /// Its exit status once it has ended. Read it with `state` locked.
    private(set) var status: Int32?

    var pid: pid_t { process.processIdentifier }

    init(_ argv: [String], output: Int32, state: NSCondition) throws {
        self.state = state
        process.executableURL = URL(fileURLWithPath: argv[0])
        process.arguments = Array(argv.dropFirst())
        process.standardInput = input
        process.standardOutput = said
        process.terminationHandler = { [self] process in
            state.withLock { status = process.terminationReason == .uncaughtSignal ? 128 + process.terminationStatus : process.terminationStatus }
            state.broadcast()
        }
        // A reader that has gone is an answer to a write here, and not the end of this program.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        _ = fcntl(output, F_SETNOSIGPIPE, 1)
        do { try process.run() } catch { throw Refusal("cannot start \(argv.joined(separator: " ")): \(error.localizedDescription)") }
        Thread.detachNewThread { [self] in passOn(to: output) }
    }

    private func passOn(to output: Int32) {
        var frames = Frames()
        while case let chunk = read(from: said.fileHandleForReading.fileDescriptor), !chunk.isEmpty {
            frames.add(chunk)
            while let piece = frames.next() {
                switch piece {
                case .other(let bytes): write(bytes, to: output)
                case .frame(let bytes): if !isOwn(bytes) { write(state.withLock { falseErrors }?.cleared(bytes) ?? bytes, to: output) }
                }
            }
        }
        write(frames.rest(), to: output)
        state.withLock { passedOn = true }
        state.broadcast()
    }

    private func isOwn(_ frame: Data) -> Bool {
        guard frame.range(of: Data(Self.own.utf8)) != nil, case let message = message(in: frame), message["method"] == nil,
              let id = message["id"] as? String, id.hasPrefix(Self.own) else { return false }
        state.withLock { _ = answered.insert(id) }
        state.broadcast()
        return true
    }

    /// From here on the false errors are cleared. Set before the server is sent its first message, it misses none.
    func clear(_ errors: FalseErrors?) { state.withLock { falseErrors = errors } }

    @discardableResult
    func send(_ data: Data) -> Bool { write(data, to: input.fileHandleForWriting.fileDescriptor) }

    /// A request of this program's own; returns when it is answered, after `patience` seconds, or when the server ends.
    func ask(_ method: String, _ params: [String: Any], patience: TimeInterval) {
        asked += 1
        let id = Self.own + String(asked)
        guard send(frame(["jsonrpc": "2.0", "id": id, "method": method, "params": params])) else { return }
        wait(patience) { answered.contains(id) || status != nil }
    }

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

    /// Closes the server's input, which ends it, and gives its exit status once its last words are passed on.
    func finish() -> Int32 {
        try? input.fileHandleForWriting.close()
        wait(.infinity) { status != nil }
        wait(1) { passedOn } // a child of the server's may hold its output open
        return state.withLock { status } ?? 1
    }
}
