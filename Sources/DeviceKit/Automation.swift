import CryptoKit
public import Foundation
public import ToolKit

/// How the plugin reaches the runner: the UI test that taps and reads a device's screen for it
/// (plugins/device/runner). Tests pass stand-ins for the calls.
public struct Automation: Sendable {
    /// One request to the runner listening at an address and port, and its answer. `check` is called twice a second
    /// while there is none, and ends the wait by throwing.
    public var ask: @Sendable (_ address: String, _ port: Int, _ request: [String: Any], _ timeout: TimeInterval, _ check: () throws -> Void) throws -> [String: Any]
    /// Starts a command that outlives this call, with these variables added to its environment and
    /// its output in the file `log`. Answers with its process id.
    public var spawn: @Sendable (_ argv: [String], _ environment: [String: String], _ log: String) throws -> Int32
    public var pause: @Sendable (TimeInterval) -> Void
    /// How long the app of this bundle identifier has run on the processor, when it has a debugger and is suspended: at a
    /// breakpoint, or by iOS in the background. The same twice: it did not run in between.
    public var suspended: @Sendable (_ udid: String, _ bundle: String) -> UInt64?
    /// Where the runner's built copy and each device's session are kept.
    public var home: String
    /// The runner's source: the folder that holds Runner.xcodeproj.
    public var source: String
    /// Where this Mac keeps the crash reports of its programs, a simulator's apps among them.
    public var reports: String
    /// The Apple developer team that signs the runner for a phone, when the caller named one.
    public var team: String?

    public init(
        ask: @escaping @Sendable (String, Int, [String: Any], TimeInterval, () throws -> Void) throws -> [String: Any] = Automation.ask,
        spawn: @escaping @Sendable ([String], [String: String], String) throws -> Int32 = Automation.spawn,
        pause: @escaping @Sendable (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
        suspended: @escaping @Sendable (String, String) -> UInt64? = Automation.suspended,
        home: String, source: String, reports: String = NSHomeDirectory() + "/Library/Logs/DiagnosticReports", team: String? = nil
    ) {
        self.ask = ask
        self.spawn = spawn
        self.pause = pause
        self.suspended = suspended
        self.home = home
        self.source = source
        self.reports = reports
        self.team = team
    }

    /// The files `support` copies into a project: beside the runner's source, as the plugin ships both.
    public var testSupport: String { (source as NSString).deletingLastPathComponent + "/test-support" }

    public static func cacheFolder(_ environment: [String: String]) -> CacheFolder { CacheFolder("device", setting: "IOS_DEVICE_HOME", in: environment) }

    /// As this Mac has it: the runner's source beside the program (`bin/../runner`, as a plugin
    /// ships it), unless IOS_DEVICE_RUNNER names it.
    public static func system(environment: [String: String] = ProcessInfo.processInfo.environment) -> Automation {
        let program = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
        let team = (environment["IOS_DEVICE_TEAM"] ?? environment["CLAUDE_PLUGIN_OPTION_TEAM"])?
            .trimmingCharacters(in: .whitespaces)
        return Automation(home: cacheFolder(environment).path, source: environment["IOS_DEVICE_RUNNER"] ?? (program?.path ?? "") + "/runner",
                          team: team?.isEmpty == false ? team : nil)
    }

    /// One line of JSON to an IPv6 address and port, and the line that comes back.
    public static func ask(_ address: String, _ port: Int, _ request: [String: Any], _ timeout: TimeInterval, _ check: () throws -> Void) throws -> [String: Any] {
        let silent = Refusal("no answer from the runner")
        var target = sockaddr_in6()
        target.sin6_family = sa_family_t(AF_INET6)
        target.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        guard let port = UInt16(exactly: port), inet_pton(AF_INET6, address, &target.sin6_addr) == 1 else { throw silent }
        target.sin6_port = port.bigEndian
        let descriptor = socket(AF_INET6, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw silent }
        defer { close(descriptor) }
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

        // A connection that is not taken within five seconds will not be: the runner is not there.
        let flags = fcntl(descriptor, F_GETFL)
        _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)
        let begun = withUnsafePointer(to: &target) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
        }
        if begun != 0 {
            guard errno == EINPROGRESS else { throw silent }
            var ready = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
            guard poll(&ready, 1, 5000) > 0 else { throw silent }
            var failure: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &failure, &size)
            guard failure == 0 else { throw silent }
        }
        _ = fcntl(descriptor, F_SETFL, flags)
        var patience = timeval(tv_sec: Int(max(1, timeout)), tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))

        var line = try JSONSerialization.data(withJSONObject: request)
        line.append(10)
        let sent = line.withUnsafeBytes { raw -> Bool in
            var done = 0
            while done < raw.count {
                let count = write(descriptor, raw.baseAddress! + done, raw.count - done)
                guard count > 0 else { return false }
                done += count
            }
            return true
        }
        guard sent else { throw silent }
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        let deadline = Date().addingTimeInterval(max(1, timeout))
        while bytes.count < 16 << 20, !bytes.contains(10) {
            var ready = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&ready, 1, 500) > 0 else {
                try check()
                guard Date() < deadline else { break }
                continue
            }
            let count = read(descriptor, &buffer, buffer.count)
            guard count > 0 else { break }
            bytes.append(contentsOf: buffer.prefix(count))
        }
        guard let reply = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] else { throw silent }
        return reply
    }

    /// A simulator's app is a process of this Mac, and a debugger that stops it suspends that process. What is on a phone cannot be seen from here: nil.
    public static func suspended(_ udid: String, _ bundle: String) -> UInt64? {
        var pids = [pid_t](repeating: 0, count: 1 << 14)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        for pid in pids.prefix(Int(max(0, count))) where pid > 0 {
            let length = Int(max(0, proc_pidpath(pid, &buffer, UInt32(buffer.count))))
            let program = String(decoding: buffer.prefix(length), as: UTF8.self)
            guard program.contains("/\(udid)/data/Containers/Bundle/Application/") else { continue }
            let info = URL(filePath: program).deletingLastPathComponent().appending(path: "Info.plist")
            guard NSDictionary(contentsOf: info)?["CFBundleIdentifier"] as? String == bundle else { continue }
            var process = proc_bsdinfo()
            _ = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &process, Int32(MemoryLayout<proc_bsdinfo>.size))
            guard process.pbi_flags & UInt32(PROC_FLAG_TRACED) != 0 else { continue }
            var task = mach_port_t()
            guard task_name_for_pid(mach_task_self_, pid, &task) == KERN_SUCCESS else { continue }
            defer { mach_port_deallocate(mach_task_self_, task) }
            var facts = mach_task_basic_info()
            var size = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
            let read = withUnsafeMutablePointer(to: &facts) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { task_info(task, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &size) }
            }
            var times = proc_taskinfo()
            guard read == KERN_SUCCESS, facts.suspend_count > 0,
                  proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &times, Int32(MemoryLayout<proc_taskinfo>.size)) > 0 else { continue }
            return times.pti_total_user &+ times.pti_total_system
        }
        return nil
    }

    /// The command runs in a session of its own, with no file of this process open in it but its
    /// log: an MCP client must not wait on a pipe that the command still holds.
    public static func spawn(_ argv: [String], _ environment: [String: String], _ log: String) throws -> Int32 {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, log, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        let all = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        var cArguments: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        var cEnvironment: [UnsafeMutablePointer<CChar>?] = all.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for pointer in cArguments + cEnvironment { free(pointer) } }
        var pid: pid_t = 0
        guard let program = argv.first, posix_spawn(&pid, program, &actions, &attributes, &cArguments, &cEnvironment) == 0 else {
            throw Refusal("\(argv.first ?? "the command") did not start")
        }
        // Where this process lives on, as an MCP server does, the command must not be left a zombie when it ends.
        let started = pid
        Thread.detachNewThread {
            var status: Int32 = 0
            waitpid(started, &status, 0)
        }
        return started
    }
}

/// A runner that was started on one device, as its session file keeps it.
struct Session {
    var address: String
    var port: Int
    var token: String
    var pid: Int32
    /// The runner app's bundle identifier on the device.
    var runner: String
    /// Which source the runner was built from.
    var stamp: String
}

extension Host {
    static let springboard = "com.apple.springboard"
    static let idleSeconds = 600

    var sessions: String { automation.home + "/sessions" }
    func file(_ device: Device, _ kind: String) -> String { "\(sessions)/\(device.udid).\(kind)" }

    func saved(_ device: Device) -> Session? {
        guard let data = FileManager.default.contents(atPath: file(device, "json")),
              let kept = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let address = kept["address"] as? String, let port = kept["port"] as? Int, let token = kept["token"] as? String
        else { return nil }
        return Session(address: address, port: port, token: token, pid: Int32(kept["pid"] as? Int ?? 0),
                       runner: kept["runner"] as? String ?? "", stamp: kept["stamp"] as? String ?? "")
    }

    private func save(_ session: Session, for device: Device) throws {
        let kept: [String: Any] = ["address": session.address, "port": session.port, "token": session.token,
                                   "pid": Int(session.pid), "runner": session.runner, "stamp": session.stamp]
        // The token lets whoever holds it drive the device: the file is the user's alone.
        guard FileManager.default.createFile(atPath: file(device, "json"), contents: try JSONSerialization.data(withJSONObject: kept),
                                             attributes: [.posixPermissions: 0o600])
        else { throw Refusal("cannot write in \(sessions)") }
    }

    func send(_ session: Session, _ request: [String: Any], timeout: TimeInterval, check: () throws -> Void = {}) throws -> [String: Any] {
        try automation.ask(session.address, session.port, request.merging(["token": session.token]) { $1 }, timeout, check)
    }

    private func answers(_ session: Session) -> Bool {
        (try? send(session, ["command": "ping"], timeout: 5))?["ok"] as? Bool == true
    }

    private func alive(_ pid: Int32) -> Bool {
        pid > 0 && (try? run(["/bin/kill", "-0", String(pid)], 10))?.status == 0
    }

    /// Whether a process is still the xcodebuild that runs the tests. A process id is given out
    /// again, and so is a port: the token goes to no other process, and no other is ever stopped.
    func isRunner(_ pid: Int32) -> Bool {
        guard alive(pid), let command = (try? run(["/bin/ps", "-o", "command=", "-p", String(pid)], 10))?.text else { return false }
        return command.contains("xcodebuild") && command.contains("test-without-building")
    }

    /// One caller at a time for a device, for the whole of a request. The runner serves one
    /// connection at a time: a second caller that found it busy would take it for dead and stop it.
    func alone<T>(on device: Device, _ kind: String = "lock", _ body: () throws -> T) throws -> T { try alone("\(device.udid).\(kind)", body) }

    private func alone<T>(_ name: String, _ body: () throws -> T) throws -> T {
        do {
            try FileManager.default.createDirectory(atPath: sessions, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { throw Refusal("cannot write in \(automation.home)") }
        let lock = open("\(sessions)/\(name)", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw Refusal("cannot write in \(sessions)") }
        defer { close(lock) }
        flock(lock, LOCK_EX)
        return try body()
    }

    /// The runner's source files, by name, and a digest of them: a runner started from other source
    /// is an older version's, and is replaced.
    private func runnerSource() throws -> (files: [(name: String, data: Data)], stamp: String) {
        let files = FileManager.default
        let source = automation.source
        let names = ["Runner.xcodeproj/project.pbxproj"]
            + ((try? files.contentsOfDirectory(atPath: source + "/Runner")) ?? []).filter { $0.hasSuffix(".swift") }.sorted().map { "Runner/" + $0 }
        let found = names.compactMap { name in files.contents(atPath: source + "/" + name).map { (name, $0) } }
        guard found.count == names.count, names.count > 1 else {
            throw Refusal("the screen runner's source is not at \(source): IOS_DEVICE_RUNNER names the folder that holds Runner.xcodeproj")
        }
        var digest = SHA256()
        for (name, data) in found {
            digest.update(data: Data(name.utf8))
            digest.update(data: data)
        }
        return (found, digest.finalize().map { String(format: "%02x", $0) }.joined())
    }

    /// The runner on a device, started if none of this version answers there. Called inside `alone`.
    func session(on device: Device) throws -> Session {
        try allowed(device, to: "drive the screen")
        let stamp = try runnerSource().stamp
        if let session = saved(device), session.stamp == stamp, isRunner(session.pid), answers(session) { return session }
        return try start(on: device, stamp: stamp)
    }

    private func start(on device: Device, stamp: String) throws -> Session {
        halt(on: device)

        if device.isPhone {
            // A start on a locked phone waits in silence for many minutes.
            if isLocked(device) {
                throw Refusal("\(device.name) is locked: unlock it, and keep it unlocked while its screen is driven")
            }
        }
        // One build at a time, whatever device it is for: all are built in one folder.
        let (testRun, runner) = try alone("runner.build") { try build(for: device) }
        let log = file(device, "log")
        let result = file(device, "xcresult")
        var said = ""
        for _ in 1...3 {
            // Asked for after the build, which can take longer than an idle tunnel lasts.
            let address = try address(of: device)
            var session = Session(address: address, port: Int.random(in: 49152...65535),
                                  token: (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined(),
                                  pid: 0, runner: runner, stamp: stamp)
            try? FileManager.default.removeItem(atPath: result)  // xcodebuild refuses a result bundle that is there
            // xcodebuild's record of the test names each action, what was typed included. A shell starts
            // xcodebuild and, when it ends, however that comes about, removes the record and the session's file.
            let ending = "bundle=$0; session=$1; shift; \"$@\"; /bin/rm -rf \"$bundle\" \"$session\""
            session.pid = try automation.spawn(
                ["/bin/sh", "-c", ending, result, file(device, "json"), Self.xcrun, "xcodebuild", "test-without-building", "-xctestrun", testRun, "-destination", destination(device),
                 "-resultBundlePath", result, "-collect-test-diagnostics", "never"],
                ["TEST_RUNNER_IDT_TOKEN": session.token, "TEST_RUNNER_IDT_PORT": String(session.port),
                 "TEST_RUNNER_IDT_HOST": address, "TEST_RUNNER_IDT_IDLE": String(Self.idleSeconds)],
                log)
            try save(session, for: device)
            // A phone takes the runner's app first, and asks for its passcode after an iOS update.
            let limit: TimeInterval = device.isPhone ? 300 : 120
            let deadline = Date().addingTimeInterval(limit)
            var waited: TimeInterval = 0
            while waited < limit, Date() < deadline, alive(session.pid) {
                if answers(session) {
                    // XCUIAutomation prints each action into the log and into the files of the result bundle,
                    // what is typed included. The log is for a start that fails: from here xcodebuild writes
                    // to files that have no name.
                    try? FileManager.default.removeItem(atPath: log)
                    for name in FileManager.default.subpaths(atPath: result) ?? [] {
                        var isFolder: ObjCBool = false
                        if FileManager.default.fileExists(atPath: result + "/" + name, isDirectory: &isFolder), !isFolder.boolValue {
                            try? FileManager.default.removeItem(atPath: result + "/" + name)
                        }
                    }
                    return session
                }
                automation.pause(0.5)
                waited += 0.5
                // Keeps a phone's tunnel, and so its address, until xcodebuild holds it.
                if device.isPhone, waited.truncatingRemainder(dividingBy: 5) == 0 { _ = try? self.address(of: device) }
            }
            let stillOn = alive(session.pid)
            halt(on: device)
            said = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
            if stillOn {
                throw Refusal("the screen runner on \(device.name) did not answer in \(Int(limit)) seconds and was stopped. log: \(log)")
            }
            if !said.contains("IDT stopped: cannot listen") { break }  // the port was taken: another one
        }
        if said.contains("enabling automation mode") {
            throw Refusal("\(device.name) did not allow UI automation in time: iOS asks for the passcode on the device after "
                + "an update. Enter it there, then call again. log: \(log)")
        }
        let why = said.split(separator: "\n").filter { $0.contains("error:") || $0.contains("IDT stopped:") || $0.contains("Testing failed") }
            .suffix(3).map { String($0.prefix(300)).trimmingCharacters(in: .whitespaces) }
        throw Refusal("the screen runner did not start on \(device.name)"
            + (why.isEmpty ? "" : ": " + why.joined(separator: " · ")) + ". log: \(log)")
    }

    /// Whether a phone waits for its passcode. A state that cannot be read counts as unlocked.
    func isLocked(_ phone: Device) -> Bool {
        (try? devicectl(["device", "info", "lockState"], ["--device", phone.udid]))?["passcodeRequired"] as? Bool == true
    }

    private func destination(_ device: Device) -> String {
        "platform=\(device.isPhone ? "iOS" : "iOS Simulator"),id=\(device.udid)"
    }

    /// Builds the runner for a device with xcodebuild, which rebuilds only what changed, and answers
    /// with the file that says how to run it and the runner app's bundle identifier.
    private func build(for device: Device) throws -> (testRun: String, runner: String) {
        let work = automation.home + "/runner"
        try copyRunner(to: work)
        var command = [Self.xcrun, "xcodebuild", "-quiet", "-project", work + "/Runner.xcodeproj", "-scheme", "Runner",
                       "-destination", destination(device), "-derivedDataPath", work + "/build"]
        if device.isPhone {
            let team = try signingTeam()
            // An identifier of the team's own: no other team can have registered it with Apple.
            command += ["-allowProvisioningUpdates", "DEVELOPMENT_TEAM=\(team)",
                        "PRODUCT_BUNDLE_IDENTIFIER=dev.iosdevtools.screen.\(team.lowercased())"]
        }
        let done = try run(command + ["build-for-testing"], 900)
        guard done.status == 0 else {
            let all = (done.text + "\n" + done.stderr).split(separator: "\n")
            let errors = all.filter { $0.contains("error:") }.suffix(4).map { String($0.prefix(400)) }
            throw Refusal("the screen runner did not build for \(device.name) (xcodebuild, exit \(done.status))"
                + (errors.isEmpty ? "" : ":\n" + errors.joined(separator: "\n")))
        }
        // Xcode writes how to run the tests beside the products, one file a platform and SDK.
        let products = work + "/build/Build/Products"
        let platform = device.isPhone ? "iphoneos" : "iphonesimulator"
        func changed(_ name: String) -> Date {
            (try? FileManager.default.attributesOfItem(atPath: products + "/" + name))?[.modificationDate] as? Date ?? .distantPast
        }
        let made = ((try? FileManager.default.contentsOfDirectory(atPath: products)) ?? [])
            .filter { $0.hasPrefix("Runner_") && $0.contains(platform) && $0.hasSuffix(".xctestrun") }
            .max { changed($0) < changed($1) }
        guard let made, let data = FileManager.default.contents(atPath: products + "/" + made),
              var plan = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              var configurations = plan["TestConfigurations"] as? [[String: Any]], !configurations.isEmpty
        else { throw Refusal("xcodebuild built the screen runner and left no test run file this tool can read in \(products)") }
        var runner = ""
        for index in configurations.indices {
            var targets = configurations[index]["TestTargets"] as? [[String: Any]] ?? []
            for target in targets.indices {
                // As Xcode writes it, the whole session is recorded as a film of the screen.
                targets[target]["SystemAttachmentLifetime"] = "keepNever"
                targets[target]["UserAttachmentLifetime"] = "keepNever"
                // Xcode 27.3 names an install root here, and with it xcodebuild tries on a phone an install that only
                // Apple's own devices take: "Root install style is not supported on this device".
                targets[target]["DSTROOTPath"] = nil
                runner = targets[target]["TestHostBundleIdentifier"] as? String ?? runner
            }
            configurations[index]["TestTargets"] = targets
        }
        plan["TestConfigurations"] = configurations
        let quiet = "\(products)/quiet-\(platform).xctestrun"
        do {
            try PropertyListSerialization.data(fromPropertyList: plan, format: .xml, options: 0).write(to: URL(fileURLWithPath: quiet))
        } catch { throw Refusal("cannot write \(quiet)") }
        return (quiet, runner)
    }

    /// The runner's source, copied to where it is built: a plugin's own folder is not written in.
    /// Only a file that differs is written, so that an unchanged runner is not built again.
    private func copyRunner(to work: String) throws {
        let files = FileManager.default
        let source = try runnerSource().files
        do {
            for folder in ["Runner.xcodeproj", "Runner"] {
                try files.createDirectory(atPath: work + "/" + folder, withIntermediateDirectories: true)
            }
            for (name, data) in source where files.contents(atPath: work + "/" + name) != data {
                try data.write(to: URL(fileURLWithPath: work + "/" + name))
            }
            // Xcode compiles every file in the folder: one an older version left must go.
            for old in try files.contentsOfDirectory(atPath: work + "/Runner") where !source.contains(where: { $0.name == "Runner/" + old }) {
                try files.removeItem(atPath: work + "/Runner/" + old)
            }
        } catch { throw Refusal("cannot write the screen runner's source in \(work): \(error.localizedDescription)") }
    }

    /// The team that signs for a phone: the one the caller named, else the one team of this Mac's
    /// valid Apple Development certificates. A certificate's organizational unit is its team; the
    /// identifier in its name is the person's.
    public func signingTeam() throws -> String {
        let how = "Set the plugin's `team` setting (or IOS_DEVICE_TEAM) to the team's 10-character identifier."
        if let team = automation.team {
            guard team.wholeMatch(of: #/[A-Z0-9]{10}/#) != nil else { throw Refusal("team: an Apple developer team's 10-character identifier") }
            return team
        }
        var teams: Set<String> = []
        let identities = (try? run(["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"], 60))?.text ?? ""
        let valid = Set(identities.matches(of: #/([0-9A-F]{40}) "Apple Development: /#).map { String($0.1) })
        if !valid.isEmpty {
            let listed = (try? run(["/usr/bin/security", "find-certificate", "-a", "-Z", "-p", "-c", "Apple Development"], 60))?.text ?? ""
            let scratch = try ScratchDirectory()
            defer { scratch.remove() }
            let pattern = #/SHA-1 hash: ([0-9A-F]{40})\n(-----BEGIN CERTIFICATE-----\n(?s:.*?)\n-----END CERTIFICATE-----)/#
            for (index, found) in listed.matches(of: pattern).enumerated() where valid.contains(String(found.1)) {
                let file = scratch.url.appendingPathComponent("\(index).pem")
                try? Data((String(found.2) + "\n").utf8).write(to: file)
                let subject = (try? run(["/usr/bin/openssl", "x509", "-in", file.path, "-noout", "-subject", "-nameopt", "RFC2253"], 30))?.text ?? ""
                if let unit = subject.firstMatch(of: #/(?:^|[=, ])OU=([A-Z0-9]{10})(?:,|$|\n)/#) { teams.insert(String(unit.1)) }
            }
        }
        if teams.count == 1 { return teams.first! }
        throw Refusal("on a phone the screen runner is signed by an Apple developer team, and this Mac "
            + (teams.isEmpty ? "has no valid Apple Development certificate. Sign in to a team in Xcode's Settings, Accounts, or: "
                : "has valid Apple Development certificates of \(teams.count) teams (\(teams.sorted().joined(separator: ", "))). ")
            + how)
    }

    /// Ends what is left of a device's runner: asked first, then stopped. Its app stays on the device.
    func halt(on device: Device) {
        guard let session = saved(device) else { return }
        if isRunner(session.pid) {
            _ = try? send(session, ["command": "end"], timeout: 5)
            var waited: TimeInterval = 0
            while waited < 10, alive(session.pid) {
                automation.pause(0.5)
                waited += 0.5
            }
            // The shell and its xcodebuild are one process group, with the shell's number.
            if isRunner(session.pid) {
                _ = try? run(["/bin/kill", "-TERM", "-\(session.pid)"], 10)
                waited = 0
                while waited < 5, alive(session.pid) {
                    automation.pause(0.5)
                    waited += 0.5
                }
                if isRunner(session.pid) { _ = try? run(["/bin/kill", "-KILL", "-\(session.pid)"], 10) }
            }
        }
        for kind in ["json", "xcresult"] { try? FileManager.default.removeItem(atPath: file(device, kind)) }
    }

    func stopRunner(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        let remove = try input.flag("remove", says: "true to take the runner's app off the device too") ?? false
        let session = saved(device)
        try alone(on: device) { halt(on: device) }
        var said = session == nil ? "no screen runner was on for \(device.name)" : "the screen runner on \(device.name) is stopped"
        if remove {
            try allowed(device, to: "uninstall the runner's app")
            let installed = try devicectl(["device", "info", "apps"], ["--device", device.udid])["apps"] as? [[String: Any]] ?? []
            let runners = installed.compactMap { $0["bundleIdentifier"] as? String }
                .filter { $0.hasPrefix("dev.iosdevtools.screen") && $0.hasSuffix(".xctrunner") }
            for runner in runners {
                if device.isPhone {
                    _ = try devicectl(["device", "uninstall", "app"], ["--device", device.udid, runner])
                } else {
                    try simctl(["uninstall", device.udid, runner])
                }
            }
            said += runners.isEmpty ? "; its app was not installed there" : "; its app is uninstalled"
        }
        return .text(said)
    }
}
