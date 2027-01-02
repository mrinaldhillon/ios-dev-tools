public import Foundation

/// What a tool says when it will not or cannot do what was asked. Its message is the whole answer.
public struct Refusal: Error, CustomStringConvertible, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

public struct CommandResult: Sendable {
    public let status: Int32
    public let stdout: Data
    public let stderr: String
    public init(status: Int32, stdout: Data = Data(), stderr: String = "") {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }
    public var text: String { String(decoding: stdout, as: UTF8.self) }
}

/// The call that this thread answers.
public enum Call {
    /// Whether the client has taken it back. Never for one that changes something: that runs to its end.
    @TaskLocal public static var isCancelled: @Sendable () -> Bool = { false }
    /// The folder that the client works in now, for a tool that `goesByFolder`. Nil where the client does not say.
    @TaskLocal public static var folder: String?
}

/// Runs one of Apple's commands. `argv[0]` is an absolute path, and no shell is involved.
/// Tests pass a stand-in.
public typealias Runner = @Sendable (_ argv: [String], _ timeout: TimeInterval) throws -> CommandResult

public enum SystemCommand {
    /// Output goes to temporary files, so a command that prints a lot cannot block on a full pipe.
    public static func run(_ argv: [String], timeout: TimeInterval) throws -> CommandResult {
        try run(argv, timeout: timeout, input: Data())
    }

    /// The same, with `input` for the command to read. It is stopped once `isOver` or the call says that nobody wants its result any more.
    public static func run(_ argv: [String], timeout: TimeInterval, input: Data = Data(), until isOver: () -> Bool = { false }) throws -> CommandResult {
        guard let path = argv.first, path.hasPrefix("/") else {
            throw Refusal("a command is run by its absolute path")
        }
        let scratch = try ScratchDirectory()
        defer { scratch.remove() }
        let outURL = scratch.url.appendingPathComponent("out")
        let errURL = scratch.url.appendingPathComponent("err")
        for url in [outURL, errURL] { FileManager.default.createFile(atPath: url.path, contents: nil) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = Array(argv.dropFirst())
        // What the command leaves in the temporary folder, as Swift's package manager does, goes with the call.
        process.environment = ProcessInfo.processInfo.environment.merging(["TMPDIR": scratch.url.path]) { $1 }
        let inURL = scratch.url.appendingPathComponent("in")
        if !input.isEmpty { try input.write(to: inURL) }
        let inFile = input.isEmpty ? FileHandle.nullDevice : try FileHandle(forReadingFrom: inURL)
        defer { if !input.isEmpty { try? inFile.close() } }
        process.standardInput = inFile
        let outFile = try FileHandle(forWritingTo: outURL), errFile = try FileHandle(forWritingTo: errURL)
        defer { try? outFile.close(); try? errFile.close() }
        process.standardOutput = outFile
        process.standardError = errFile
        do {
            try process.run()
        } catch {
            throw Refusal("\(path) did not start: \(error.localizedDescription)")
        }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            let over = isOver() || Call.isCancelled()
            if over || Date() > deadline {
                process.terminate()
                process.waitUntilExit()
                throw Refusal(argv.prefix(3).joined(separator: " ") + (over ? "" : " did not finish in \(Int(timeout)) seconds and") + " was stopped")
            }
            usleep(10_000)
        }
        let out = (try? Data(contentsOf: outURL)) ?? Data()
        let err = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
        return CommandResult(status: process.terminationStatus, stdout: out, stderr: err)
    }
}

/// A private directory for one call's files, removed when the call ends.
public struct ScratchDirectory {
    public let url: URL
    public init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ios-dev-tools-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
    }
    public func remove() { try? FileManager.default.removeItem(at: url) }
}
