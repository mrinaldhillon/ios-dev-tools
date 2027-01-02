import CoreGraphics
import DeviceKit
import Foundation
import ImageIO
import ToolKit

/// Stands in for this Mac's `devicectl` and `simctl`: keeps devices, their settings and their apps,
/// and answers as Apple's commands do. Tests look at what a tool answered and at this state.
/// Two callers may use it at once: it runs one command at a time, and a test touches the rest while none runs.
final class Machine: @unchecked Sendable {
    private let running = NSLock()
    struct Unit {
        var name: String
        var udid: String
        var isPhone = false
        var on = true
        var style = "Light"
        var textSize = "Large"
        var switches: [String: Bool] = [:]
        var voiceOver = false
        var filter: String?
        var orientation = "portrait"
        var installed: Set<String> = []
        var running: [String: Int] = [:]
        var received: (arguments: [String], environment: [String: String]) = ([], [:])
        var erased = false
        var locked = false
        /// A phone reached over Wi-Fi: `devicectl` opens its tunnel for a command, and lets it go after some idle seconds.
        var wifi = false
        /// Which tunnel is up, or was up last. A new one has a new address.
        var tunnel = 7
        /// What the app writes when it starts: to standard output, and to standard error and the log.
        var prints = (out: "", log: "")
        /// The lines a system diagnosis of the device holds.
        var diagnosis: [String] = []
        /// Another session has begun to start it: it is listed as shut down, and `simctl boot` refuses it.
        var starting = false
        /// Nil where it was never set.
        var appAccessibility: Bool?
        /// Why an install fails here, as the device says it.
        var installFault: String?
        var pasteboard = ""
        var enrolled = false
        /// What the app that asked for a face was answered.
        var answered: [String] = []
        var media: [String] = []
        /// The notifications that arrived, each with its app.
        var pushes: [(app: String, payload: [String: Any])] = []

        static func simulator(_ name: String, _ udid: String, on: Bool = true) -> Unit { Unit(name: name, udid: udid, on: on) }
        static func phone(_ name: String, _ udid: String) -> Unit { Unit(name: name, udid: udid, isPhone: true) }
    }

    /// A runner that listens on a device, as the plugin started it.
    struct Listening {
        var udid: String
        var address: String
        var port: Int
        var token: String
        var pid: Int32
    }

    var units: [Unit]
    var logged: [String] = []
    private var nextPid = 500

    var runners: [Listening] = []
    var alive: Set<Int32> = []
    var builds: [[String]] = []
    var starts = 0
    /// The test run file the last runner was started with.
    var testRun: [String: Any] = [:]
    /// The runner's test ends at once, with this in xcodebuild's log.
    var startFault: String?
    /// The app in front on each device, and the elements of its screen.
    var front: [String: String] = [:]
    var screen: [[String: Any]] = []
    /// The app in front stays there when Home is pressed.
    var homeDoesNothing = false
    /// The rows further down the list, which the screen holds after so many drags.
    var below: (drags: Int, rows: [[String: Any]]) = (0, [])
    /// The runner's time is up before the end of the list.
    var endless = false
    /// A control leaves the screen when it is set.
    var unreadable = false
    /// A switch on the screen that a tap does not flip.
    var stuckSwitch = false
    /// The apps a debugger has stopped, and one that it stops as the next request reaches the runner.
    var stoppedApps: Set<String> = []
    var stopsNext: String?
    /// An app whose debugger stops it at every look and lets it go on between them: how long it has run grows.
    var blinks: String?
    private var ran: UInt64 = 1
    /// The next tap ends the app in front, and this Mac writes this report of it.
    var crashesNext: [String: Any]?
    /// The names on the screen, as the runner sends them when nothing matches.
    var names: [String] = []
    /// What Apple's accessibility audit finds.
    var faults: [[String: Any]] = []
    /// The runner still waits for an app that does not run, and answers nobody.
    var runnerBusy = false
    /// What the runner was asked to do, in order.
    var did: [String] = []
    /// The teams of this Mac's valid Apple Development certificates.
    var teams = ["TEAM123456"]
    var team: String?
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("idt-test-\(UUID().uuidString)").path

    init(_ units: [Unit]) {
        self.units = units
        for folder in ["source/Runner.xcodeproj", "source/Runner"] {
            try! FileManager.default.createDirectory(atPath: home + "/" + folder, withIntermediateDirectories: true)
        }
        FileManager.default.createFile(atPath: home + "/source/Runner.xcodeproj/project.pbxproj", contents: Data("project".utf8))
        FileManager.default.createFile(atPath: home + "/source/Runner/Runner.swift", contents: Data("runner".utf8))
    }

    deinit { try? FileManager.default.removeItem(atPath: home) }

    var automation: Automation {
        Automation(ask: ask, spawn: spawn, pause: { _ in }, suspended: { [self] _, app in
            if app == blinks { ran += 1 }
            return stoppedApps.contains(app) || app == blinks ? ran : nil
        }, home: home + "/state", source: home + "/source", reports: home + "/reports", team: team)
    }

    /// Stands in for xcodebuild running the runner's test: it listens where it was told to.
    func spawn(_ argv: [String], _ environment: [String: String], _ log: String) throws -> Int32 {
        starts += 1
        nextPid += 1
        if let startFault {
            try Data(startFault.utf8).write(to: URL(fileURLWithPath: log))
            return Int32(nextPid)
        }
        // xcodebuild writes what the test does, what is typed included, into its log and into the result bundle.
        try Data("Testing started\n".utf8).write(to: URL(fileURLWithPath: log))
        let bundle = argv[argv.firstIndex(of: "-resultBundlePath")! + 1]
        try FileManager.default.createDirectory(atPath: bundle + "/Staging", withIntermediateDirectories: true)
        try Data("Session started\n".utf8).write(to: URL(fileURLWithPath: bundle + "/Staging/Session.log"))
        let plan = try Data(contentsOf: URL(fileURLWithPath: argv[argv.firstIndex(of: "-xctestrun")! + 1]))
        testRun = try PropertyListSerialization.propertyList(from: plan, format: nil) as! [String: Any]
        let udid = String(argv[argv.firstIndex(of: "-destination")! + 1].split(separator: "=").last!)
        if self[udid].wifi, environment["TEST_RUNNER_IDT_HOST"] != "fd00::\(self[udid].tunnel)" {
            try Data("IDT stopped: cannot listen on port 1: Can't assign requested address\n".utf8).write(to: URL(fileURLWithPath: log))
            return Int32(nextPid)
        }
        runners.append(Listening(udid: udid, address: environment["TEST_RUNNER_IDT_HOST"]!, port: Int(environment["TEST_RUNNER_IDT_PORT"]!)!,
                                 token: environment["TEST_RUNNER_IDT_TOKEN"]!, pid: Int32(nextPid)))
        alive.insert(Int32(nextPid))
        return Int32(nextPid)
    }

    /// Stands in for the runner: answers as it does, for the screen this machine was given.
    func ask(_ address: String, _ port: Int, _ request: [String: Any], _ timeout: TimeInterval, _ check: () throws -> Void) throws -> [String: Any] {
        guard let runner = runners.first(where: { $0.address == address && $0.port == port }) else { throw Refusal("no answer from the runner") }
        if runnerBusy { throw Refusal("no answer from the runner") }
        guard request["token"] as? String == runner.token else { return ["ok": false, "error": "token"] }
        let command = request["command"] as! String
        func named() -> String { [request["label"], request["identifier"]].compactMap { $0 as? String }.joined(separator: "/") }
        switch command {
        case "ping": return ["ok": true]
        case "end":
            runners.removeAll { $0.pid == runner.pid }
            alive.remove(runner.pid)
            return ["ok": true]
        case "press":
            let button = request["button"] as! String
            if button == "camera" { return ["ok": false, "error": "no-button"] }
            did.append("press \(button)")
            if button == "home", homeDoesNothing, let app = front[runner.udid] { return ["ok": false, "error": "still-front", "app": app] }
            return ["ok": true]
        case "front": return ["ok": true, "apps": front[runner.udid].map { [$0] } ?? []]
        default: break
        }
        let app = request["app"] as! String
        if command == "state" { return ["ok": true, "state": front[runner.udid] == app ? 4 : 2] }
        if app != "com.apple.springboard", front[runner.udid] != app { return ["ok": false, "error": "not-front", "state": 1] }
        if let app = stopsNext {
            (stopsNext, _) = (nil, stoppedApps.insert(app))
            runnerBusy = true  // it is still at this request, whoever asks next
        }
        for _ in 1...4 { try check() }
        if command == "elements" { return ["ok": true, "elements": screen] }
        if command == "audit" { return ["ok": true, "issues": faults] }
        var reply: [String: Any] = ["ok": true]
        func sought(_ rows: [[String: Any]]) -> [String: Any]? {
            rows.first { row in
                (request["label"] == nil || row["label"] as? String == request["label"] as? String)
                    && (request["identifier"] == nil || row["identifier"] as? String == request["identifier"] as? String)
                    && (request["type"] == nil || row["type"] as? Int == request["type"] as? Int)
                    && (request["contains"] == nil || ["label", "identifier", "value"].contains {
                        (row[$0] as? String ?? "").lowercased().contains((request["contains"] as! String).lowercased())
                    })
            }
        }
        if command == "wait" {
            let found = sought(screen)
            if request["gone"] as? Bool == true {
                return found.map { ["ok": false, "error": "waited", "element": $0] } ?? ["ok": true, "took": 0.04]
            }
            return found.map { ["ok": true, "took": 1.26, "element": $0, "screen": [0, 0, 402, 874]] } ?? ["ok": false, "error": "waited"]
        }
        if command == "scroll" {
            if let inside = request["inside"] as? String, !screen.contains(where: { $0["label"] as? String == inside }) { return ["ok": false, "error": "no-inside"] }
            if let found = sought(screen), request.keys.contains(where: ["label", "identifier", "contains", "type"].contains) {
                return ["ok": true, "drags": 0, "element": found]
            }
            if endless { return ["ok": false, "error": "not-scrolled-to", "drags": 9, "ends": false, "toward": "below"] }
            screen += below.rows
            guard request.keys.contains(where: ["label", "identifier", "contains", "type"].contains) else { return ["ok": true, "drags": below.drags] }
            return sought(below.rows).map { ["ok": true, "drags": below.drags, "element": $0] }
                ?? ["ok": false, "error": "not-scrolled-to", "drags": below.drags, "ends": true]
        }
        if let starts = request["labelStarts"] as? String {
            guard let match = screen.first(where: { ($0["label"] as? String ?? "").hasPrefix(starts) }) else { return ["ok": false, "error": "no-match"] }
            reply["element"] = match
        } else if request["label"] != nil || request["identifier"] != nil || request["type"] != nil {
            let matches = screen.filter {
                (request["label"] == nil || $0["label"] as? String == request["label"] as? String)
                    && (request["identifier"] == nil || $0["identifier"] as? String == request["identifier"] as? String)
                    && (request["type"] == nil || $0["type"] as? Int == request["type"] as? Int)
            }
            if matches.isEmpty { return ["ok": false, "error": "no-match", "labels": names] }
            if matches.count > 1, request["index"] == nil { return ["ok": false, "error": "several", "count": matches.count, "matches": matches] }
            reply["element"] = matches[(request["index"] as? Int ?? 1) - 1]
        }
        switch command {
        case "tap":
            let how = request["hold"] != nil ? "hold" : request["double"] as? Bool == true ? "double tap" : "tap"
            if var element = reply["element"] as? [String: Any], element["type"] as? Int == 40, how == "tap" {
                let now = (element["value"] as? String == "1") == stuckSwitch ? "1" : "0"
                if unreadable { reply["gone"] = true } else {
                    reply["flipped"] = !stuckSwitch
                    reply["now"] = now
                }
                element["value"] = now
                screen = screen.map { $0["label"] as? String == element["label"] as? String ? element : $0 }
            }
            if let report = crashesNext {
                (crashesNext, front[runner.udid]) = (nil, nil)
                try FileManager.default.createDirectory(atPath: home + "/reports", withIntermediateDirectories: true)
                let text = #"{"app_name":"App","bundleID":"\#(app)"}"# + "\n" + String(decoding: try JSONSerialization.data(withJSONObject: report), as: UTF8.self)
                try Data(text.utf8).write(to: URL(fileURLWithPath: home + "/reports/App-1.ips"))
                reply["state"] = 1
            }
            did.append(request["x"] != nil ? "\(how) at \(jsonText(request["x"])),\(jsonText(request["y"]))" : "\(how) \(named())")
        case "type":
            if reply["element"] == nil, !screen.contains(where: { $0["focused"] as? Bool == true }) {
                return ["ok": false, "error": "failed", "said": "Failed to synthesize event: Neither element nor any descendant has keyboard focus."]
            }
            did.append((request["replace"] as? Bool == true ? "empty, " : "") + "type \(request["text"] as! String)" + (reply["element"] == nil ? "" : " into \(named())"))
        case "swipe":
            if let from = request["from"] as? [Double], let to = request["to"] as? [Double] {
                did.append((request["holdFirst"] == nil ? "" : "pick up, ") + "drag \(from) to \(to)")
            } else {
                did.append("swipe \(request["direction"] as! String)" + (reply["element"] == nil ? "" : " on \(named())"))
            }
        case "pinch":
            did.append("pinch \(jsonText(request["scale"]))" + (reply["element"] == nil ? "" : " on \(named())"))
        case "adjust":
            var element = reply["element"] as! [String: Any]
            let to = request["to"] as! String
            reply["was"] = element["value"]
            if unreadable { return ["ok": false, "error": "not-read", "element": element] }
            switch element["type"] as? Int {
            case 40:
                guard ["on", "off"].contains(to) else { return ["ok": false, "error": "adjust-switch", "element": element] }
                if !stuckSwitch { element["value"] = to == "on" ? "1" : "0" }
                else { return ["ok": false, "error": "not-taken", "element": element] }
            case 33: element["value"] = to
            default: return ["ok": false, "error": "not-adjustable", "element": element]
            }
            reply["element"] = element
        default: return ["ok": false, "error": "unknown"]
        }
        return reply
    }


    subscript(udid: String) -> Unit {
        get { units.first { $0.udid == udid }! }
        set { units[units.firstIndex { $0.udid == udid }!] = newValue }
    }

    /// The user allowed the pasteboard.
    var pasteboardAllowed = true

    func tool(_ name: String, phones: [String] = []) -> Tool {
        deviceTools(run: run, phones: phones, pasteboard: pasteboardAllowed, automation: automation).first { $0.name == name }
            ?? Tool(name: name, description: "") { _ in throw Refusal("no tool is named \(name)") }
    }

    /// What a tool answered in words; a refusal's words come back with "refused: " before them.
    func call(_ name: String, _ arguments: [String: Any] = [:], phones: [String] = []) -> String {
        do {
            switch try tool(name, phones: phones).call(arguments) {
            case .text(let text): return text
            case .jpeg(let data): return "jpeg of \(data.count) bytes"
            }
        } catch {
            return "refused: \(error)"
        }
    }

    func run(_ argv: [String], _ timeout: TimeInterval) throws -> CommandResult { try running.withLock { try answer(argv) } }

    private func answer(_ argv: [String]) throws -> CommandResult {
        func text(_ words: String) -> CommandResult { CommandResult(status: 0, stdout: Data(words.utf8)) }
        func after(_ flag: String) -> String { argv[argv.firstIndex(of: flag)! + 1] }
        switch argv[0] {
        case "/bin/kill":
            let pid = abs(Int32(argv[2])!)  // a process, or with a minus sign its group
            if argv[1] == "-0" { return CommandResult(status: alive.contains(pid) ? 0 : 1) }
            alive.remove(pid)
            runners.removeAll { $0.pid == pid }
            return text("")
        case "/bin/ps":
            guard alive.contains(Int32(argv.last!)!) else { return CommandResult(status: 1) }
            return text("/usr/bin/xcodebuild test-without-building -xctestrun quiet.xctestrun\n")
        case "/usr/bin/security":
            // The person's identifier is in the name; the team is in the certificate.
            func hash(_ index: Int) -> String { String(repeating: "\(index)", count: 40) }
            let identity = teams.indices.map { "  \($0 + 1)) \(hash($0)) \"Apple Development: Someone (PERSON1234)\"" }
            let certificates = teams.indices.map {
                "SHA-1 hash: \(hash($0))\n-----BEGIN CERTIFICATE-----\n\(teams[$0])\n-----END CERTIFICATE-----"
            }
            return text((argv[1] == "find-identity" ? identity : certificates).joined(separator: "\n") + "\n")
        case "/usr/bin/openssl":
            let team = try String(contentsOfFile: after("-in"), encoding: .utf8).split(separator: "\n")[1]
            return text("subject=C=US,O=Some Org\\, Inc.,OU=\(team),CN=Apple Development: Someone (PERSON1234),UID=ABCDEFGHIJ\n")
        case "/usr/bin/tar":
            try FileManager.default.createDirectory(atPath: after("-C") + "/sysdiagnose_2026.12.27/system_logs.logarchive",
                                                    withIntermediateDirectories: true)
            return text("")
        case "/usr/bin/log":
            let process = after("--predicate").split(separator: "\"")[1]
            let udid = units.first { !$0.diagnosis.isEmpty }?.udid
            let lines = udid.map { self[$0].diagnosis.filter { $0.contains(" \(process)[") } } ?? []
            return text((["Timestamp               Ty Process[PID:TID]"] + lines).joined(separator: "\n"))
        default: break
        }
        if argv[1] == "xcodebuild" {
            builds.append(argv)
            for at in units.indices where units[at].wifi { units[at].tunnel += 1 }  // a build is longer than an idle tunnel lasts
            let phone = !after("-destination").contains("Simulator")
            let team = argv.first { $0.hasPrefix("DEVELOPMENT_TEAM=") }?.dropFirst(17).lowercased()
            let products = after("-derivedDataPath") + "/Build/Products"
            try FileManager.default.createDirectory(atPath: products, withIntermediateDirectories: true)
            let target: [String: Any] = ["TestHostBundleIdentifier": "dev.iosdevtools.screen\(team.map { ".\($0)" } ?? "").xctrunner",
                                         "SystemAttachmentLifetime": "deleteOnSuccess", "UserAttachmentLifetime": "deleteOnSuccess",
                                         "DSTROOTPath": "/tmp/Runner.dst"]
            let plan: [String: Any] = ["TestConfigurations": [["Name": "Test Scheme Action", "TestTargets": [target]]]]
            try PropertyListSerialization.data(fromPropertyList: plan, format: .xml, options: 0)
                .write(to: URL(fileURLWithPath: "\(products)/Runner_Runner_\(phone ? "iphoneos" : "iphonesimulator")27.3-arm64.xctestrun"))
            return text("")
        }
        return argv[1] == "devicectl" ? try devicectl(Array(argv.dropFirst(2))) : simctl(Array(argv.dropFirst(2)))
    }

    /// Where the files of an app on a device are, in this stand-in's own folder.
    func container(_ bundle: String) -> String { home + "/data/" + bundle }

    private func failure(_ words: String) -> CommandResult { CommandResult(status: 1, stderr: words) }

    private func devicectl(_ words: [String]) throws -> CommandResult {
        if words.contains("paste") {  // the one command whose answer is its output
            return CommandResult(status: 0, stdout: Data(self[words[words.firstIndex(of: "--device")! + 1]].pasteboard.utf8))
        }
        // The fields that Apple is to remove are in no answer here.
        let words = words.filter { $0 != "--omit-deprecated-fields-in-json" }
        let split = words.firstIndex(of: "--json-output")!
        let command = words[..<split].joined(separator: " ")
        let file = URL(fileURLWithPath: words[split + 1])
        var rest = Array(words[(split + 2)...])
        func option(_ name: String) -> String? {
            guard let at = rest.firstIndex(of: name), at + 1 < rest.count else { return nil }
            return rest[at + 1]
        }
        func answer(_ result: [String: Any]) throws -> CommandResult {
            try JSONSerialization.data(withJSONObject: ["result": result]).write(to: file)
            return CommandResult(status: 0)
        }
        func refuse(_ words: String) throws -> CommandResult {
            let error = ["userInfo": ["NSLocalizedDescription": ["string": words]]]
            try JSONSerialization.data(withJSONObject: ["error": error]).write(to: file)
            return CommandResult(status: 1)
        }

        if command == "list devices" {
            return try answer(["devices": units.map { unit -> [String: Any] in
                [
                    "properties": [
                        "hardware": ["osPlatform": "iOS", "fidelity": unit.isPhone ? "physical" : "simulated",
                                     "marketingName": "iPhone 17", "udid": unit.udid],
                        "software": ["osVersionNumber": ["components": [27, 3], "stringValue": "27.3"]],
                        "state": ["name": unit.name, "bootState": unit.on ? "booted" : "shutdown"],
                        "connection": ["pairingState": "paired", "state": unit.on && !unit.wifi ? "connected" : "disconnected"]
                            .merging(unit.isPhone && unit.on ? ["transportType": unit.wifi ? "localNetwork" : "wired"] : [:]) { $1 },
                    ],
                ]
            }])
        }
        let udid = option("--device")!
        rest.removeSubrange(rest.firstIndex(of: "--device")!...rest.firstIndex(of: "--device")! + 1)
        var unit = self[udid]
        defer { self[udid] = unit }

        switch command {
        case "device info details":
            return try answer(["properties": ["connection": ["state": "connected", "tunnelIPAddressString": "fd00::\(unit.tunnel)"]]])
        case "device info appearance":
            var result: [String: Any] = ["userInterfaceStyle": unit.style, "textSize": unit.textSize,
                                         "liquidGlassOpacity": 0.5, "lookAndFeel": "Liquid Glass"]
            for name in ["increaseContrast", "reduceMotion", "reduceTransparency", "showBorders"] {
                result[name] = ["enabled": unit.switches[name] ?? false]
            }
            result["colorFilter"] = unit.filter == nil ? ["enabled": false] : ["enabled": true, "intensity": 1.0]
            return try answer(result)
        case "device info voiceover":
            return try answer(["enabled": unit.voiceOver])
        case "device settings appearance":
            if let mode = option("--mode") { unit.style = mode.capitalized }
            if let size = option("--text-size") {
                if size.hasPrefix("accessibility"), option("--larger-accessibility-sizes") != "on" {
                    return try refuse("Larger Accessibility Sizes is off")
                }
                unit.textSize = size.replacingOccurrences(of: "-", with: " ").capitalized
            }
            for (name, flag) in [("increaseContrast", "--increase-contrast"), ("reduceMotion", "--reduce-motion"),
                                 ("reduceTransparency", "--reduce-transparency"), ("showBorders", "--show-borders")] {
                if let value = option(flag) { unit.switches[name] = value == "on" }
            }
            if let filter = option("--color-filter") { unit.filter = filter == "on" ? option("--color-filter-type") : nil }
            return try answer([:])  // --look-and-feel is taken and changes nothing, as on iOS 27.3
        case "device settings voiceover":
            unit.voiceOver = rest.contains("--enable")
            return try answer([:])
        case "device info files":
            let start = container(option("--domain-identifier")!) + (option("--subdirectory").map { "/" + $0 } ?? "")
            let names = FileManager.default.enumerator(atPath: start)?.compactMap { $0 as? String } ?? []
            return try answer(["files": names.map { name -> [String: Any] in
                let about = try! FileManager.default.attributesOfItem(atPath: start + "/" + name)
                return ["relativePath": name, "metadata": ["size": about[.size]!],
                        "resources": ["isDirectory": about[.type] as! FileAttributeType == .typeDirectory, "isSymbolicLink": false]]
            }])
        case "device copy from":
            try FileManager.default.copyItem(atPath: container(option("--domain-identifier")!) + "/" + option("--source")!, toPath: option("--destination")!)
            return try answer([:])
        case "device copy to":
            let to = container(option("--domain-identifier")!) + "/" + option("--destination")!
            try FileManager.default.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try FileManager.default.copyItem(atPath: option("--source")!, toPath: to)
            return try answer([:])
        case "device pasteboard copy":
            unit.pasteboard = try String(contentsOfFile: option("--file")!, encoding: .utf8)
            return try answer([:])
        case "device settings biometrics":
            if rest.contains("--enable") { unit.enrolled = true }
            if rest.contains("--disable") { unit.enrolled = false }
            return try answer(["biometrics": [["type": "Face ID", "enabled": unit.enrolled]]])
        case "device simulate biometrics":
            unit.answered.append(rest.contains("--success") ? "match" : "fail")
            return try answer([:])
        case "device info apps":
            let wanted = option("--bundle-id")
            let apps = unit.installed.filter { wanted == nil || $0 == wanted }.sorted().map {
                ["name": $0.split(separator: ".").last.map(String.init) ?? $0, "bundleIdentifier": $0, "version": "1.0",
                 "url": "file:///private/var/containers/Bundle/\($0).app/"]
            }
            return try answer(["apps": apps])
        case "device info lockState":
            return try answer(["passcodeRequired": unit.locked])
        case "device sysdiagnose":
            FileManager.default.createFile(atPath: option("--destination")! + "/sysdiagnose_2026.12.27.tar.gz", contents: Data("all of it".utf8))
            return try answer([:])
        case "device install app" where unit.installFault != nil:
            // The cause sits under a wrapper that says nothing.
            let cause = ["userInfo": ["NSLocalizedDescription": ["string": unit.installFault!]]]
            let error: [String: Any] = ["userInfo": ["NSLocalizedDescription": ["string": "Failed to install the app on the device."],
                                                     "NSUnderlyingError": ["error": cause]]]
            try JSONSerialization.data(withJSONObject: ["error": error]).write(to: file)
            return CommandResult(status: 1)
        case "device process launch" where rest.contains("--console"):
            let bundle = rest[..<(rest.firstIndex(of: "--") ?? rest.endIndex)].last!
            guard unit.installed.contains(bundle) else { return try refuse("The application failed to launch.") }
            nextPid += 1
            unit.running[bundle] = nextPid
            let environment = option("--environment-variables")
                .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: String] } ?? [:]
            unit.received = (rest.firstIndex(of: "--").map { Array(rest[($0 + 1)...]) } ?? [], environment)
            try JSONSerialization.data(withJSONObject: ["info": ["outcome": "timeout"]]).write(to: file)
            // What the app writes comes through a terminal: each of its lines ends with a return and a line feed.
            func through(_ lines: String) -> String { lines.replacingOccurrences(of: "\n", with: "\r\n") }
            let log = environment["OS_ACTIVITY_DT_MODE"] == "YES" ? through(unit.prints.log) : ""
            return CommandResult(
                status: 2,
                stdout: Data("Launched application with \(bundle) bundle identifier.\nWaiting for the application to terminate…\n\(through(unit.prints.out))".utf8),
                stderr: "\(log)ERROR: Command timeout of \(option("--timeout")!).0 seconds exceeded. Assuming command got stuck and aborting.\n")
        case "device install app":
            let bundle = "com.example." + URL(fileURLWithPath: rest.last!).deletingPathExtension().lastPathComponent
            unit.installed.insert(bundle)
            return try answer(["installedApplications": [["bundleID": bundle]]])
        case "device uninstall app":
            guard unit.installed.remove(rest.last!) != nil else { return try refuse("Failed to uninstall the app from the device.") }
            unit.running[rest.last!] = nil
            return try answer([:])
        case "device process launch":
            let own = rest.firstIndex(of: "--").map { Array(rest[($0 + 1)...]) } ?? []
            let before = rest.firstIndex(of: "--").map { Array(rest[..<$0]) } ?? rest
            let bundle = before.last!
            guard unit.installed.contains(bundle) else { return try refuse("The application failed to launch.") }
            let environment = option("--environment-variables")
                .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: String] } ?? [:]
            if unit.running[bundle] == nil || before.contains("--terminate-existing") {
                nextPid += 1
                unit.running[bundle] = nextPid
                unit.received = (own, environment)
            }
            return try answer(["process": ["processIdentifier": unit.running[bundle]!]])
        case "device info processes":
            return try answer(["runningProcesses": unit.running.map { bundle, pid in
                ["processIdentifier": pid, "executable": "file:///var/containers/Bundle/\(bundle).app/Program"]
            } + [["processIdentifier": 1, "executable": "file:///sbin/launchd"]]])
        case "device process terminate":
            let pid = Int(option("--pid")!)!
            unit.running = unit.running.filter { $0.value != pid }
            return try answer([:])
        case "device process openURL":
            return try answer(["url": rest.last!])
        case "device capture screenshot":
            try Self.png(width: 1206, height: 2622, to: URL(fileURLWithPath: option("--destination")!))
            return try answer([:])
        case "device reboot":
            return try answer([:])
        case "device orientation get":
            return try answer(["deviceOrientation": "unknown", "deviceOrientationNonFlat": unit.orientation])
        case "device orientation set":
            unit.orientation = rest.last!
            return try answer(["deviceOrientation": unit.orientation, "deviceOrientationNonFlat": unit.orientation])
        default:
            return unit.isPhone && command.contains("statusBar")
                ? try refuse("The capability “Simulate Status Bar” is not supported by this device.")
                : try answer([:])
        }
    }

    private func simctl(_ words: [String]) -> CommandResult {
        func text(_ words: String) -> CommandResult { CommandResult(status: 0, stdout: Data(words.utf8)) }
        switch words[0] {
        case "list":
            return text("""
                {"runtimes": [
                  {"name": "iOS 26.4", "version": "26.4", "identifier": "runtime.26-4", "isAvailable": true, "platform": "iOS",
                   "supportedDeviceTypes": [{"name": "iPhone 16", "identifier": "type.16"}]},
                  {"name": "iOS 27.3", "version": "27.3", "identifier": "runtime.27-3", "isAvailable": true, "platform": "iOS",
                   "supportedDeviceTypes": [{"name": "iPhone 17", "identifier": "type.17"}]},
                  {"name": "watchOS 27.0", "version": "27.0", "identifier": "w", "isAvailable": true, "platform": "watchOS"}
                ]}
                """)
        case "create":
            units.append(Unit(name: words[1], udid: "NEW-\(units.count)", on: false))
            return text("NEW-\(units.count - 1)\n")
        case "boot":
            if self[words[1]].starting { return failure("Unable to boot device in current state: Booting") }
            self[words[1]].on = true
        case "bootstatus": if words.contains("-b") { self[words[1]].on = true }
        case "shutdown": self[words[1]].on = false
        case "erase": self[words[1]].installed = []; self[words[1]].erased = true
        case "delete": units.removeAll { $0.udid == words[1] }
        case "uninstall": self[words[1]].installed.remove(words[2])
        case "terminate":
            guard self[words[1]].running.removeValue(forKey: words[2]) != nil else {
                return failure("Simulator device failed to terminate \(words[2]).\nfound nothing to terminate")
            }
        case "push":
            guard self[words[1]].installed.contains(words[2]) else { return failure("Source is not authorized.") }
            let payload = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: words[3]))) as! [String: Any]
            self[words[1]].pushes.append((words[2], payload))
        case "io": try! Self.png(width: 1206, height: 2622, to: URL(fileURLWithPath: words.last!))
        case "addmedia": self[words[1]].media += words[2...]
        case "appinfo": return text("{\n    CFBundleExecutable = \"Example App\";\n    CFBundleIdentifier = \"\(words[2])\";\n}\n")
        case "get_app_container" where words.last == "groups":
            return text("group.com.apple.tips\t\(home)/tips\ngroup.com.apple.FileProvider.LocalStorage\t\(home)/local\n")
        case "get_app_container":
            guard self[words[1]].installed.contains(words[2]) else { return failure("No such file or directory") }
            return text(container(words[2]) + "\n")
        case "spawn" where words[2] == "defaults":
            if words[3] == "write" { self[words[1]].appAccessibility = words.last == "true"; return text("") }
            return self[words[1]].appAccessibility.map { text($0 ? "1\n" : "0\n") } ?? failure("The domain/default pair of (\(words[4]), \(words[5])) does not exist")
        case "spawn":
            // As `log show` does, which leaves debug lines out unless it is asked for them.
            let asked = words[words.firstIndex(of: "--predicate")! + 1]
            let kept = logged.filter { line in
                (words.contains("--debug") || !line.contains(" Db ")) && (!asked.contains("logType") || line.contains(" E ") || line.contains(" F "))
                    && (line.contains("[") ? asked.contains("\"" + line.split(separator: " ", maxSplits: 2)[2].split(separator: "[")[0] + "\"") : true)
            }
            return text((["Timestamp               Ty Process[PID:TID]"] + kept).joined(separator: "\n"))
        default: break  // bootstatus, privacy
        }
        return text("")
    }

    static func png(width: Int, height: Int, to url: URL) throws {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        guard CGImageDestinationFinalize(destination) else { throw Refusal("no picture") }
    }
}
