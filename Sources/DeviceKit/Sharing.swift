import Foundation
import Synchronization

/// Who else uses a device. Each server holds a lock on a file of its own for every device it has used, with the folder it
/// works in written there. The system lets go of the lock when the process ends, however it ends, so none is left behind.
extension Host {
    private static let held = Mutex<[String: Int32]>([:])

    func use(_ device: Device) {
        let path = "\(sessions)/\(device.udid).user-\(getpid())"
        Self.held.withLock { held in
            guard held[path] == nil else { return }
            try? FileManager.default.createDirectory(atPath: sessions, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard file >= 0 else { return }
            guard flock(file, LOCK_EX | LOCK_NB) == 0 else { close(file); return }
            let folder = Data(FileManager.default.currentDirectoryPath.utf8)
            _ = folder.withUnsafeBytes { ftruncate(file, 0) == 0 ? write(file, $0.baseAddress, $0.count) : 0 }
            held[path] = file
        }
    }

    /// The folders of the other sessions that use a device now.
    func others(on device: Device) -> [String] {
        let all = (try? FileManager.default.contentsOfDirectory(atPath: sessions)) ?? []
        return all.filter { $0.hasPrefix("\(device.udid).user-") && !$0.hasSuffix("-\(getpid())") }.sorted().compactMap { name in
            let path = sessions + "/" + name
            let file = open(path, O_RDONLY | O_CLOEXEC)
            guard file >= 0 else { return nil }
            defer { close(file) }
            if flock(file, LOCK_SH | LOCK_NB) == 0 {  // its process has ended
                try? FileManager.default.removeItem(atPath: path)
                return nil
            }
            return (try? String(contentsOfFile: path, encoding: .utf8)).map { $0.isEmpty ? "another folder" : String($0.prefix(300)) }
        }
    }

    /// The devices, one a line, and who else uses them.
    func list() throws -> String {
        let devices = try devices()
        guard !devices.isEmpty else { return describe(devices) }
        return devices.map { device in
            let others = others(on: device)
            return device.line + (others.isEmpty ? "" : " · also used by a session in \(others.joined(separator: ", "))")
        }.joined(separator: "\n")
    }
}
