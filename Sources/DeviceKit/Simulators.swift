import Foundation
import Synchronization
import ToolKit

let privacyServices = [
    "all", "calendar", "contacts-limited", "contacts", "location", "location-always", "photos-add", "photos",
    "media-library", "microphone", "motion", "reminders", "siri",
]

/// What only a simulator has: power, a life cycle, permissions without a prompt, and its log.
extension Host {
    private static let noPower = "a phone is not started, stopped, made, erased or deleted from here"

    func boot(_ device: Device) throws -> String {
        if device.state == "booted" { return "\(device.name) is already booted" }
        try start(device)
        return "\(device.name) is booted"
    }

    /// Boots it unless it is booted or is being booted, and returns when it is ready.
    private func start(_ device: Device) throws {
        do { try simctl(["bootstatus", device.udid, "-b"], timeout: Self.bootTimeout) } catch let refusal as Refusal {
            throw Refusal("\(refusal)\nThe first start after create, erase or an update of Xcode sets the device up and can take some minutes: call boot again")
        }
        use(device)
    }

    func shutdown(_ device: Device) throws -> String {
        if device.state != "booted" { return "\(device.name) is already shut down" }
        let others = others(on: device)
        try simctl(["shutdown", device.udid])
        return "\(device.name) is shut down" + (others.isEmpty ? "" : ". A session in \(others.joined(separator: ", ")) was using it too")
    }

    func power(_ what: String, _ input: Input) throws -> ToolAnswer {
        let device = try one(input)
        try simulatorOnly(device, Self.noPower)
        switch what {
        case "boot": return .text(try boot(device))
        case "shutdown": return .text(try shutdown(device))
        default:
            let down = try shutdown(device)
            try start(device)
            return .text("\(down)\n\(device.name) is booted")
        }
    }

    /// The installed iOS versions, newest first, each with the models it can simulate.
    func runtimes() throws -> [[String: Any]] {
        let listed = try simctl(["list", "runtimes", "--json"])
        guard let object = try? JSONSerialization.jsonObject(with: Data(listed.utf8)) as? [String: Any],
              let found = object["runtimes"] as? [[String: Any]]
        else { throw Refusal("simctl list runtimes gave no JSON answer") }
        func version(_ runtime: [String: Any]) -> [Int] {
            (runtime["version"] as? String ?? "").split(separator: ".").map { Int($0) ?? 0 }
        }
        return found
            .filter { Input.flag($0["isAvailable"]) == true && ($0["platform"] as? String ?? "iOS") == "iOS" }
            .sorted { version($0).lexicographicallyPrecedes(version($1)) }
            .reversed()
    }

    func models() throws -> ToolAnswer {
        let lines = try runtimes().map { runtime in
            let types = (runtime["supportedDeviceTypes"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            return "\(runtime["name"] as? String ?? "?"): \(types.joined(separator: ", "))"
        }
        return .text(lines.isEmpty ? "no iOS version is installed for simulators" : lines.joined(separator: "\n"))
    }

    func create(_ input: Input) throws -> ToolAnswer {
        guard let name = input.string("name"), !name.isEmpty, name == name.trimmingCharacters(in: .whitespaces),
              !name.hasPrefix("-"), name.count <= 80
        else { throw Refusal("name: a name of up to 80 characters that does not begin with a dash or a space") }
        if try devices().contains(where: { $0.name == name || $0.udid == name }) {
            throw Refusal("a device is already named \(jsonText(name)): pass another name")
        }
        let found = try runtimes()
        guard let newest = found.first else { throw Refusal("no iOS version is installed for simulators") }
        let asked = input.string("os")
        guard let runtime = input.has("os") ? found.first(where: { $0["name"] as? String == asked }) : newest,
              let system = runtime["name"] as? String, let identifier = runtime["identifier"] as? String
        else { throw Refusal("os: one of \(found.compactMap { $0["name"] as? String }.joined(separator: ", "))") }
        let types = runtime["supportedDeviceTypes"] as? [[String: Any]] ?? []
        guard let model = input.string("model"),
              let type = types.first(where: { $0["name"] as? String == model })?["identifier"] as? String
        else { throw Refusal("model: one \(system) can simulate, by its exact name (the models tool lists them)") }
        let udid = try simctl(["create", name, type, identifier])
        return .text("created \(name) · simulator · \(model) · \(system) · shutdown · \(udid)")
    }

    /// erase or delete: only a simulator that is shut down, since neither can be undone.
    func gone(_ what: String, _ input: Input) throws -> ToolAnswer {
        let device = try one(input)
        try simulatorOnly(device, Self.noPower)
        if device.state == "booted" {
            throw Refusal("\(device.name) is booted: shut it down first, then \(what) it. It cannot be undone.")
        }
        try simctl([what, device.udid])
        return .text("\(device.name) · \(device.udid) is " + (what == "erase" ? "erased: it is as new, and shut down" : "deleted"))
    }

    func privacy(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        try simulatorOnly(device, "Apple has no command that grants or revokes a permission on a phone; answer the prompt on it")
        guard let action = input.string("action"), ["grant", "revoke", "reset"].contains(action) else {
            throw Refusal("action: grant, revoke or reset")
        }
        guard let service = input.string("service"), privacyServices.contains(service) else {
            throw Refusal("service: one of \(privacyServices.joined(separator: ", "))")
        }
        if !input.has("bundleId"), action != "reset" { throw Refusal("bundleId: \(action) needs the app") }
        let target = input.has("bundleId") ? [try bundle(input)] : []
        try simctl(["privacy", device.udid, action, service] + target)
        return .text("\(service): \(action) for \(target.first ?? "every app")")
    }

    func log(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        guard input.has("process") != input.has("bundleId") else { throw Refusal("whose log: bundleId of an app, or process") }
        let process = input.has("bundleId") ? try program(of: try bundle(input), on: device)
            : try input.matching("process", "[A-Za-z0-9_. -]{1,80}", says: "a process's name, of letters, digits, spaces, _ . and -")
        let minutes = try input.whole("minutes", default: 5, from: 1, to: 60)
        let lines = try input.whole("lines", default: 100, from: 1, to: 500)
        var predicate = "process == \"\(process)\""
        var only: [String] = []  // what the call left out, for an answer that found nothing
        if try input.flag("errorsOnly", says: "true for errors and faults alone") ?? false {
            predicate += " AND (logType == \"error\" OR logType == \"fault\")"
            only.append("errors and faults only")
        }
        if try input.flag("ownCode", says: "true for the app's own code alone") ?? false {
            predicate += Self.ownCode
            only.append("the app's own code only")
        }
        if input.has("subsystem") {
            let subsystem = try input.matching("subsystem", "[A-Za-z0-9_.-]{1,200}", says: "as the app's Logger names it: com.example.app")
            predicate += " AND subsystem == \"\(subsystem)\""
            only.append("the subsystem \(subsystem) only")
            // A debug line is otherwise never written down, and is gone before anybody asks for it.
            if !device.isPhone {
                try simctl(["spawn", device.udid, "log", "config", "--mode", "level:debug,persist:debug", "--subsystem", subsystem])
            }
        }
        if input.has("contains") {
            guard let text = input.string("contains"), !text.isEmpty, text.count <= 200, !text.contains("\n") else {
                throw Refusal("contains: one line of text, up to 200 characters")
            }
            // The predicate's own string quoting.
            let quoted = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            predicate += " AND eventMessage CONTAINS[c] \"\(quoted)\""
            only.append("holding \(jsonText(text))")
        }
        let out = device.isPhone ? try phoneLog(device, minutes: minutes, predicate: predicate)
            : try simctl(["spawn", device.udid, "log", "show", "--info", "--debug", "--last", "\(minutes)m", "--style", "compact",
                          "--predicate", predicate], timeout: 120)
        // The first row is the column heads.
        let found = out.split(separator: "\n").dropFirst()
            .filter { !$0.allSatisfy(\.isWhitespace) }.map { String($0.prefix(600)) }
        if found.isEmpty {
            return .text("\(process) logged nothing in the last \(minutes) minutes\(only.isEmpty ? "" : " (asked for: \(only.joined(separator: ", ")))")"
                + (input.has("subsystem") && !device.isPhone ? ". Its debug lines are kept from now on: do the step again, then ask again" : ""))
        }
        let left = found.count - lines
        return .text((left > 0 ? "(\(left) earlier lines left out)\n" : "") + found.suffix(lines).joined(separator: "\n"))
    }

    /// What code inside an app's bundle logged. Apple's frameworks log in the app's process too, errors of their own among it.
    static var ownCode: String { " AND senderImagePath CONTAINS \".app/\" AND NOT senderImagePath CONTAINS \".app/Contents/\"" }

    /// The errors and faults that the code of a simulator's app logged since a moment, a line each.
    func errors(of bundle: String, on device: Device, since start: Date) throws -> [String] {
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let out = try simctl(["spawn", device.udid, "log", "show", "--start", clock.string(from: start), "--style", "compact", "--predicate",
                              "process == \"\(try program(of: bundle, on: device))\" AND (logType == \"error\" OR logType == \"fault\")" + Self.ownCode], timeout: 120)
        return out.split(separator: "\n").dropFirst().filter { !$0.allSatisfy(\.isWhitespace) }.map { String($0.prefix(600)) }
    }

    /// The name of an app's process: its executable's.
    private func program(of bundle: String, on device: Device) throws -> String {
        if device.isPhone {
            let listed = try devicectl(["device", "info", "apps"], ["--device", device.udid, "--include-all-apps", "--bundle-id", bundle])
            if let url = ((listed["apps"] as? [[String: Any]])?.first?["url"] as? String).flatMap(URL.init(string:)) {
                return url.deletingPathExtension().lastPathComponent  // the bundle has its executable's name unless the project says otherwise
            }
        } else {
            let about = try PropertyListSerialization.propertyList(from: Data(try simctl(["appinfo", device.udid, bundle]).utf8), format: nil)
            if let name = (about as? [String: Any])?["CFBundleExecutable"] as? String { return name }
        }
        throw Refusal("\(bundle) is not installed on \(device.name)")
    }

    /// A phone's log comes whole or not at all: a system diagnosis, which holds every app's log, is
    /// fetched to a private folder, only the lines asked for are read from it, and it is removed.
    private func phoneLog(_ device: Device, minutes: Int, predicate: String) throws -> String {
        try allowed(device, to: "read its log")
        // The window is counted back from the call, and not from the end of the two minutes the diagnosis takes.
        let asked = Date()
        let scratch = try ScratchDirectory()
        Interrupted.shared.removes(scratch.url.path)
        defer {
            scratch.remove()
            Interrupted.shared.forgets(scratch.url.path)
        }
        let folder = scratch.url.path
        let files = FileManager.default
        do {
            _ = try devicectl(["device", "sysdiagnose"], ["--device", device.udid, "--destination", folder], timeout: 900)
        } catch let refusal as Refusal where "\(refusal)".contains("already in flight") {
            // A call that was stopped does not stop the phone, which goes on gathering for about two minutes.
            throw Refusal("\(device.name) is still gathering an earlier diagnosis: call again in two minutes")
        }
        if let packed = try files.contentsOfDirectory(atPath: folder).first(where: { $0.hasSuffix(".tar.gz") }) {
            let done = try run(["/usr/bin/tar", "-xzf", folder + "/" + packed, "-C", folder, "--include", "*/system_logs.logarchive/*"], 600)
            guard done.status == 0 else { throw Refusal("the phone's diagnosis could not be unpacked: \(done.stderr.prefix(300))") }
        }
        let archive = try files.contentsOfDirectory(atPath: folder).map { "\(folder)/\($0)/system_logs.logarchive" }
            .first { files.fileExists(atPath: $0) }
        guard let archive else { throw Refusal("the phone's diagnosis holds no log archive") }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let done = try run(["/usr/bin/log", "show", "--info", "--debug", "--archive", archive, "--start", format.string(from: asked.addingTimeInterval(TimeInterval(-60 * minutes))),
                            "--style", "compact", "--predicate", predicate], 600)
        guard done.status == 0 else { throw Refusal("log show failed on the phone's log: \(done.stderr.prefix(300))") }
        return done.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A phone's diagnosis holds every app's log: a call that a signal stops still removes it.
final class Interrupted: @unchecked Sendable {
    static let shared = Interrupted()
    private let folders = Mutex<Set<String>>([])
    private var sources: [any DispatchSourceSignal] = []

    private init() {
        for sign in [SIGINT, SIGTERM, SIGHUP] {
            // A handler, and not "ignore": a process this one starts would inherit that.
            signal(sign) { _ in }
            let source = DispatchSource.makeSignalSource(signal: sign, queue: .global())
            source.setEventHandler { [self] in
                // The command that is fetching or unpacking goes first, so that it writes nothing more.
                var children = [pid_t](repeating: 0, count: 64)
                _ = proc_listchildpids(getpid(), &children, Int32(MemoryLayout<pid_t>.size * children.count))
                for child in children where child > 0 { kill(child, SIGTERM) }
                usleep(300_000)
                for folder in folders.withLock({ $0 }) { try? FileManager.default.removeItem(atPath: folder) }
                exit(128 + sign)
            }
            source.resume()
            sources.append(source)
        }
    }

    func removes(_ folder: String) { folders.withLock { _ = $0.insert(folder) } }
    func forgets(_ folder: String) { folders.withLock { _ = $0.remove(folder) } }
}
