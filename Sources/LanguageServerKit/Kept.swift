public import Foundation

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

    /// The `.xcodeproj`, by its real path.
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
    public static func all(in home: String) -> [(record: KeptRecord, written: Double)] {
        ((try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []).compactMap { name in
            let file = "\(home)/\(name)/state.json"
            var state = stat()
            guard stat(file, &state) == 0, let record = KeptRecord(Record.read(file)) else { return nil }
            return (record, seconds(state.st_mtimespec))
        }
    }
}

extension Record {
    /// Changes what a reader may rely on of this checkout's index.
    static func updateKept(_ app: AppFiles, _ change: (inout KeptRecord) -> Void) {
        update(app) { record in
            var kept = KeptRecord(record) ?? KeptRecord(project: app.project, indexStorePath: app.store)
            (kept.project, kept.indexStorePath) = (app.project, app.store)
            change(&kept)
            kept.write(into: &record)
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
