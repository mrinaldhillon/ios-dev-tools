import Foundation
import ToolKit

/// Keeps the program's own folder from growing. Each process calls it before it uses the folder.
///
/// At the first call after a restart of the Mac everything goes, and is made again as it is asked for. At any other, what belonged to a
/// project, an index or a process that is gone. Of processes that start at once one does this while the others wait: what goes is only
/// renamed then, and deleted afterwards.
public func tidy(_ home: String, boot: String? = startOfTheMac()) {
    guard (try? makeFolder(home)) != nil, case let lock = open(home + "/lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600), lock >= 0 else { return }
    while flock(lock, LOCK_EX) != 0, errno == EINTR {}
    let files = FileManager.default
    func names(_ folder: String) -> [String] { (try? files.contentsOfDirectory(atPath: folder)) ?? [] }
    func putAside(_ path: String) { rename(path, home + "/gone-" + UUID().uuidString) }

    if let boot, (try? String(contentsOfFile: home + "/boot", encoding: .utf8)) != boot {
        for name in names(home) where !["lock", "boot"].contains(name) && !name.hasPrefix("gone-") { putAside(home + "/" + name) }
        try? Data(boot.utf8).write(to: URL(fileURLWithPath: home + "/boot"), options: .atomic)
    } else {
        for folder in names(home).map({ home + "/" + $0 }) {
            guard let project = Record.read(folder + "/state.json")["project"] as? String, !files.fileExists(atPath: project) else { continue }
            // A process that waits for the project to come back holds the lock.
            let keeper = open(folder + "/keeper", O_RDWR | O_CLOEXEC)
            if keeper < 0 || flock(keeper, LOCK_EX | LOCK_NB) == 0 { putAside(folder) }
            if keeper >= 0 { close(keeper) }
        }
        for folder in names(home + "/databases").map({ home + "/databases/" + $0 }) {
            if let store = try? String(contentsOfFile: folder + "/store", encoding: .utf8), !files.fileExists(atPath: store) { putAside(folder) }
        }
        for name in names(home + "/temporary") where pid_t(name).map({ processStart($0) == nil }) ?? true { putAside(home + "/temporary/" + name) }
    }
    let gone = names(home).filter { $0.hasPrefix("gone-") }
    close(lock)
    // A process that ends before this does leaves the rest to the next one.
    if !gone.isEmpty { Thread.detachNewThread { for name in gone { try? FileManager.default.removeItem(atPath: home + "/" + name) } } }
}

/// What differs from one start of the Mac to the next. Not the time of the start, which the kernel moves when the clock is set.
public func startOfTheMac() -> String? {
    var size = 0
    guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0 else { return nil }
    var name = [CChar](repeating: 0, count: size)
    guard sysctlbyname("kern.bootsessionuuid", &name, &size, nil, 0) == 0 else { return nil }
    return String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
}

/// The temporary folder for the language server and all it starts: the package manager leaves a few folders there at each build. It goes at
/// the next `tidy` after this process has ended.
func temporaryFolder(in home: String) -> String? {
    let folder = home + "/temporary/" + String(getpid())
    return (try? makeFolder(folder)).map { folder }
}
