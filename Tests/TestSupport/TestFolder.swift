public import Foundation

/// The one folder that the tests of this process write in, outside of any git checkout. It goes when the process ends, also after a test that
/// failed; that of a process that was killed goes with the next one's start.
public enum TestFolder {
    public static let all: URL = {
        let files = FileManager.default, mark = "ios-dev-tools-tests-"
        let temporary = files.temporaryDirectory
        for name in (try? files.contentsOfDirectory(atPath: temporary.path)) ?? [] where name.hasPrefix(mark) {
            if let pid = pid_t(name.dropFirst(mark.count)), kill(pid, 0) != 0, errno == ESRCH { try? files.removeItem(at: temporary.appendingPathComponent(name)) }
        }
        let folder = temporary.appendingPathComponent(mark + String(getpid()))
        try! files.createDirectory(at: folder, withIntermediateDirectories: true)
        atexit { try? FileManager.default.removeItem(at: TestFolder.all) }
        return folder
    }()

    /// A name in it that nothing has yet.
    public static func new(_ name: String) -> URL { all.appendingPathComponent("\(name)-\(UUID().uuidString)") }
}
