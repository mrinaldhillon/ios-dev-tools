import Foundation
import ToolKit

extension Host {
    func bundle(_ input: Input) throws -> String {
        try input.matching("bundleId", "[A-Za-z0-9][A-Za-z0-9.-]{0,254}",
                           says: "an app's bundle identifier, as the apps tool lists it")
    }

    func apps(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        let system = try input.flag("system", says: "true to list Apple's own apps too") ?? false
        let result = try devicectl(["device", "info", "apps"], ["--device", device.udid] + (system ? ["--include-all-apps"] : []))
        let rows = (result["apps"] as? [[String: Any]] ?? []).map { app in
            "\(app["name"] as? String ?? "?") · \(app["bundleIdentifier"] as? String ?? "?") · "
                + "\(app["version"] as? String ?? app["bundleVersion"] as? String ?? "?")"
        }.sorted()
        return .text(rows.isEmpty ? "no app is installed (system: true lists Apple's)" : rows.joined(separator: "\n"))
    }

    func install(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        var isDirectory: ObjCBool = false
        guard var path = input.string("app"), path.hasPrefix("/") else {
            throw Refusal("app: the absolute path of a .app bundle on this Mac")
        }
        while path.hasSuffix("/") { path.removeLast() }
        guard path.hasSuffix(".app"), FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else { throw Refusal("app: the absolute path of a .app bundle on this Mac") }
        try allowed(device, to: "install an app")
        let result = try devicectl(["device", "install", "app"], ["--device", device.udid, path], timeout: Self.bootTimeout)
        let installed = (result["installedApplications"] as? [[String: Any]])?.first?["bundleID"] as? String
        return .text("installed \((path as NSString).lastPathComponent)" + (installed.map { " · \($0)" } ?? ""))
    }

    func uninstall(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        let bundle = try bundle(input)
        try allowed(device, to: "uninstall an app")
        if device.isPhone {
            _ = try devicectl(["device", "uninstall", "app"], ["--device", device.udid, bundle])
        } else {
            try simctl(["uninstall", device.udid, bundle])
        }
        return .text("\(bundle) is uninstalled")
    }

    func launch(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        let bundle = try bundle(input)
        guard let arguments = input.values["arguments"] as? [String] ?? (input.has("arguments") ? nil : []) else {
            throw Refusal("arguments: a list of strings")
        }
        let environment = input.values["environment"] as? [String: String] ?? (input.has("environment") ? nil : [:])
        let name = try Regex("[A-Za-z_][A-Za-z0-9_]*")
        guard let environment, environment.keys.allSatisfy({ $0.wholeMatch(of: name) != nil }) else {
            throw Refusal("environment: names made of letters, digits and _, each with a string")
        }
        let keep = try input.flag("keepRunning", says: "true to leave a running copy as it is") ?? false
        if input.has("console") {
            let seconds = try input.whole("console", default: 10, from: 5, to: 120)  // devicectl takes no shorter wait
            if keep {
                throw Refusal("console: an app's output can be read only from its start, so a running copy is quit first: leave keepRunning out")
            }
            return try console(device, bundle, arguments, environment, seconds)
        }
        var options = ["--device", device.udid] + (keep ? [] : ["--terminate-existing"])
        if !environment.isEmpty {
            let json = try JSONSerialization.data(withJSONObject: environment, options: [.sortedKeys])
            options += ["--environment-variables", String(decoding: json, as: UTF8.self)]
        }
        // After the --, everything is the app's: an argument that begins with a dash is not devicectl's.
        let result = try devicectl(["device", "process", "launch"], options + [bundle] + (arguments.isEmpty ? [] : ["--"] + arguments))
        let pid = (result["process"] as? [String: Any])?["processIdentifier"]
        return .text("launched \(bundle)" + (pid.map { " · process \(jsonText($0))" } ?? ""))
    }

    /// Starts the app with its output attached, and answers with what it wrote in `seconds`. With
    /// OS_ACTIVITY_DT_MODE the app's log lines come on its standard error too. When the time is up
    /// devicectl lets go, and the app runs on.
    private func console(_ device: Device, _ bundle: String, _ arguments: [String], _ environment: [String: String],
                         _ seconds: Int) throws -> ToolAnswer {
        let scratch = try ScratchDirectory()
        defer { scratch.remove() }
        let file = scratch.url.appendingPathComponent("answer.json")
        let variables = try JSONSerialization.data(withJSONObject: environment.merging(["OS_ACTIVITY_DT_MODE": "YES"]) { own, _ in own },
                                                   options: [.sortedKeys])
        let done = try run([Self.xcrun, "devicectl", "device", "process", "launch", "--json-output", file.path, "--console",
                            "--terminate-existing", "--environment-variables", String(decoding: variables, as: UTF8.self),
                            "--timeout", String(seconds), "--device", device.udid, bundle] + (arguments.isEmpty ? [] : ["--"] + arguments),
                           TimeInterval(seconds + 60))
        // The app's own lines end with a return and a line feed, devicectl's with a line feed.
        var out = done.text.split(whereSeparator: \.isNewline).map(String.init)
        guard out.contains(where: { $0.hasPrefix("Launched application") }) else {
            let answer = (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let told = Self.words(ofError: answer?["error"])
            let said = done.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw Refusal("devicectl device process launch failed: \(!told.isEmpty ? told : !said.isEmpty ? said : "exit \(done.status)")")
        }
        out.removeAll { $0.hasPrefix("Launched application") || $0.hasPrefix("Waiting for the application to terminate") }
        var log = done.stderr.split(whereSeparator: \.isNewline).map(String.init)
        let running = log.contains { $0.hasPrefix("ERROR: Command timeout") }
        log.removeAll { $0.hasPrefix("ERROR: Command timeout") }
        func section(_ title: String, _ lines: [String]) -> [String] {
            let kept = lines.filter { !$0.allSatisfy(\.isWhitespace) }.map { String($0.prefix(600)) }
            let left = kept.count - 200
            return [title] + (kept.isEmpty ? ["(nothing)"] : (left > 0 ? ["(\(left) earlier lines left out)"] : []) + kept.suffix(200))
        }
        let head = running ? "launched \(bundle); it was still running after \(seconds) seconds"
            : "launched \(bundle); it ended within \(seconds) seconds (devicectl's exit status \(done.status))"
        return .text(([head] + section("standard output:", out) + section("standard error and log:", log)).joined(separator: "\n"))
    }

    func terminate(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        let bundle = try bundle(input)
        guard device.isPhone else {
            // devicectl lists a simulator's processes without their programs, so it cannot find the app's.
            do {
                try simctl(["terminate", device.udid, bundle])
            } catch let refusal as Refusal where refusal.message.contains("found nothing to terminate") {
                throw Refusal("\(bundle) is not running on \(device.name)")
            }
            return .text("\(bundle) is quit")
        }
        let listed = try devicectl(["device", "info", "apps"], ["--device", device.udid, "--include-all-apps", "--bundle-id", bundle])
        guard let app = (listed["apps"] as? [[String: Any]])?.first?["url"] as? String else {
            throw Refusal("\(bundle) is not installed on \(device.name)")
        }
        func path(_ url: String) -> String {
            var path = url.removingPercentEncoding ?? url
            for prefix in ["file://", "/private"] where path.hasPrefix(prefix) { path.removeFirst(prefix.count) }
            return path
        }
        let home = path(app).hasSuffix("/") ? path(app) : path(app) + "/"
        let running = try devicectl(["device", "info", "processes"], ["--device", device.udid])["runningProcesses"] as? [[String: Any]] ?? []
        // The app's own program sits directly in its bundle; an extension's sits deeper.
        let pids = running.filter {
            let program = path($0["executable"] as? String ?? "")
            return program.hasPrefix(home) && !program.dropFirst(home.count).contains("/")
        }.compactMap { $0["processIdentifier"] }
        guard !pids.isEmpty else { throw Refusal("\(bundle) is not running on \(device.name)") }
        for pid in pids {
            _ = try devicectl(["device", "process", "terminate"], ["--device", device.udid, "--pid", jsonText(pid)])
        }
        return .text("\(bundle) is quit")
    }

    func openURL(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        let url = try input.matching("url", "[A-Za-z][A-Za-z0-9+.-]*:\\S+",
                                     says: "a URL with its scheme and no spaces: https://… or myapp://…")
        _ = try devicectl(["device", "process", "openURL"], ["--device", device.udid, url])
        return .text("opened \(url)")
    }
}
