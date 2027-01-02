public import Foundation
import Synchronization
import ToolKit

/// What a program may rely on in the `state.json` of a checkout's folder: where a project's index is, whether a process keeps it
/// up to date, and what that one still has to read. The keeper writes these keys and a reader reads them, in another process,
/// both through this one definition. The record's other keys belong to the build server and the keeper.
/// What a reader has to know beside it stands in docs/design/xcsym.md.
public struct KeptRecord: Equatable, Sendable {
    /// Raised when a key comes to mean something else. A record of another format is not read.
    static let format = 1

    public struct Keeper: Equatable, Sendable {
        public var pid: pid_t
        /// When that process began: a number is used again, and with its start it is one process.
        public var since: Double

        static var thisProcess: Keeper { Keeper(pid: getpid(), since: processStart(getpid()) ?? 0) }
        var lives: Bool { processStart(pid).map { abs($0 - since) < 0.001 } ?? false }
    }

    /// The `.xcodeproj`, or a package's `Package.swift`, by its real path: either lies in the folder that the index is of.
    public var project: String
    /// The index, in the format of Apple's `libIndexStore`.
    public var indexStorePath: String
    /// The process that keeps it, also one that ended without saying so (`isKept`).
    public var keeper: Keeper?
    /// The files the keeper still has to read, by their real paths, with when each last changed.
    public var owed: [String: Double] = [:]

    public var isKept: Bool { keeper?.lives ?? false }

    init(project: String, indexStorePath: String) { (self.project, self.indexStorePath) = (project, indexStorePath) }

    /// Nil for a record that says nothing of an index, or says it in another format.
    init?(_ record: [String: Any]) {
        guard record["format"] as? Int == Self.format, let project = record["project"] as? String, let store = record["indexStorePath"] as? String else { return nil }
        self.init(project: project, indexStorePath: store)
        if let keeper = record["keeper"] as? [String: Any], let pid = keeper["pid"] as? Int, let since = keeper["since"] as? Double {
            self.keeper = Keeper(pid: pid_t(truncatingIfNeeded: pid), since: since)
        }
        owed = record["owed"] as? [String: Double] ?? [:]
    }

    /// Writes its keys into a record, and leaves the others as they are. Nobody that keeps it, and no file that is owed, are keys left out.
    func write(into record: inout [String: Any]) {
        record["format"] = Self.format
        record["project"] = project
        record["indexStorePath"] = indexStorePath
        record["keeper"] = keeper.map { ["pid": Int($0.pid), "since": $0.since] as [String: Any] }
        record["owed"] = owed.isEmpty ? nil : owed
    }

    /// The records of all checkouts below `home` (`Settings.home`), each with when it was last written.
    public static func all(in home: String) -> [(record: KeptRecord, written: Double, file: String)] {
        ((try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []).compactMap { name in
            let file = "\(home)/\(name)/state.json"
            var state = stat()
            guard stat(file, &state) == 0, let record = KeptRecord(Record.read(file)) else { return nil }
            return (record, seconds(state.st_mtimespec), file)
        }
    }
}

/// The records of what this process itself keeps, for its own tools: the same that `state.json` tells other processes, and word of each
/// change to them.
public final class KeptHere: Sendable {
    private struct State {
        var records: [KeptRecord] = []
        var fault: String?
        var turn = 0
        var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]
    }
    private let state = Mutex(State())

    public init() {}

    /// The records, none while another process or nobody keeps the index or there is none yet; why something has no index; and how often
    /// this has changed.
    public var now: (records: [KeptRecord], fault: String?, turn: Int) { state.withLock { ($0.records, $0.fault, $0.turn) } }

    func tell(_ records: [KeptRecord], fault: String? = nil) {
        let waiting = state.withLock { state in
            (state.records, state.fault) = (records, fault)
            state.turn += 1
            defer { state.waiting = [:] }
            return state.waiting
        }
        for waiter in waiting.values { waiter.resume() }
    }

    /// Waits until the record has changed since `turn`, for at most `patience`.
    public func change(since turn: Int, within patience: Duration) async {
        let id = UUID()
        await withCheckedContinuation { waiter in
            let waits = state.withLock { state in
                guard state.turn == turn else { return false }
                state.waiting[id] = waiter
                return true
            }
            guard waits else { return waiter.resume() }
            Task {
                try? await Task.sleep(for: patience)
                state.withLock { $0.waiting.removeValue(forKey: id) }?.resume()
            }
        }
    }
}

/// When a process began, in seconds since 1970, as the kernel has it: a number that is used again is then not taken for the
/// process that had it before.
func processStart(_ pid: pid_t) -> Double? {
    var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
    let start = info.kp_proc.p_starttime
    return Double(start.tv_sec) + Double(start.tv_usec) / 1e6
}

/// Where Apple's server writes the index of a package that it builds for `target`, or for this Mac: a folder named as the platform is, without its version.
func indexStore(of package: String, for target: [String: String]?) -> String {
    package + "/.build/index-build/" + (target?["triple"]?.replacing(/[0-9.]+(?=-|$)/, with: "") ?? "arm64-apple-macosx") + "/debug/index/store"
}

/// Makes one of this program's own folders, for this user alone.
func makeFolder(_ folder: String) throws {
    do { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch {
        throw Refusal("cannot write \(folder): \(error.localizedDescription)")
    }
}
