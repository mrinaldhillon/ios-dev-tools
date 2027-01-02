import Foundation
public import ToolKit

/// A simulator or a paired phone, as `devicectl` reports it.
public struct Device: Equatable, Sendable {
    public enum Kind: String, Sendable { case simulator, phone }
    public let name: String
    public let udid: String
    public let kind: Kind
    public let model: String
    public let os: String
    /// A simulator is `booted` or `shutdown`. A phone is `connected`, `not connected` or `not paired`.
    public let state: String
    public var isPhone: Bool { kind == .phone }
    /// Whether a tool can reach it now.
    public var isReady: Bool { state == (isPhone ? "connected" : "booted") }
    public var line: String { "\(name) · \(kind.rawValue) · \(model) · iOS \(os) · \(state) · \(udid)" }
}

/// This Mac's Apple commands, and what the caller allowed.
public struct Host: Sendable {
    static let xcrun = "/usr/bin/xcrun"
    static let bootTimeout: TimeInterval = 300  // a first boot after create or erase sets the device up

    let run: Runner
    /// The phones, by name or UDID, that `install` and `uninstall` may touch.
    public let phones: [String]
    /// Whether `pasteboard` may be used: a device's can be this Mac's own.
    let pasteboard: Bool
    let automation: Automation

    public init(run: @escaping Runner, phones: [String] = [], pasteboard: Bool = false, automation: Automation = .system()) {
        self.run = run
        self.phones = phones
        self.pasteboard = pasteboard
        self.automation = automation
    }

    /// One `devicectl` command, and the `result` of its JSON answer. `arguments` follow the flag
    /// for the answer's file, so that what comes after a `--` reaches the app and not devicectl.
    func devicectl(_ command: [String], _ arguments: [String] = [], timeout: TimeInterval = 60) throws -> [String: Any] {
        let scratch = try ScratchDirectory()
        defer { scratch.remove() }
        let file = scratch.url.appendingPathComponent("answer.json")
        let done = try run([Self.xcrun, "devicectl"] + command + ["--json-output", file.path] + arguments, timeout)
        let answer = (try? Data(contentsOf: file))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        if done.status == 0, let result = answer["result"] as? [String: Any] { return result }
        let told = Self.words(ofError: answer["error"])
        let said = done.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let why = !told.isEmpty ? told : !said.isEmpty ? said : done.status == 0 ? "no JSON answer" : "exit \(done.status)"
        throw Refusal("devicectl \(command.joined(separator: " ")) failed: \(why)")
    }

    /// What an error in devicectl's JSON says: its own words, then those of each cause under it.
    /// The top one is often a wrapper, "Failed to install the app", and the cause is what helps.
    static func words(ofError error: Any?) -> String {
        var said: [String] = []
        var next = error as? [String: Any]
        while let error = next, said.count < 8 {
            let info = error["userInfo"] as? [String: Any]
            for key in ["NSLocalizedDescription", "NSLocalizedFailureReason"] {
                if let words = (info?[key] as? [String: Any])?["string"] as? String, !said.contains(words) { said.append(words) }
            }
            next = (info?["NSUnderlyingError"] as? [String: Any])?["error"] as? [String: Any]
        }
        return said.joined(separator: " ")
    }

    /// One `simctl` command, and what it printed.
    @discardableResult
    func simctl(_ arguments: [String], timeout: TimeInterval = 60) throws -> String {
        let done = try run([Self.xcrun, "simctl"] + arguments, timeout)
        guard done.status == 0 else {
            let said = (done.stderr.isEmpty ? done.text : done.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Refusal("simctl \(arguments.first ?? "") failed: \(said.isEmpty ? "exit \(done.status)" : said)")
        }
        return done.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Every iPhone and iPad this Mac knows: simulators first, then phones, each by name.
    public func devices() throws -> [Device] {
        // Without the fields that Apple says it will remove, so that none of them is relied on here.
        let listed = try devicectl(["list", "devices"], ["--omit-deprecated-fields-in-json"])["devices"] as? [[String: Any]] ?? []
        let found = listed.compactMap { entry -> Device? in
            let parts = entry["properties"] as? [String: [String: Any]] ?? [:]
            let (hardware, own, connection) = (parts["hardware"] ?? [:], parts["state"] ?? [:], parts["connection"] ?? [:])
            guard hardware["osPlatform"] as? String == "iOS", let name = own["name"] as? String, let udid = hardware["udid"] as? String
            else { return nil }
            let simulated = hardware["fidelity"] as? String == "simulated"
            let state: String
            if simulated {
                state = own["bootState"] as? String == "booted" ? "booted" : "shutdown"
            } else if connection["pairingState"] as? String != "paired" {
                state = "not paired"
            } else {
                // In reach by cable or over Wi-Fi: `devicectl` opens the tunnel for the command that needs it, and
                // lets it go after some idle seconds, so a phone whose tunnel is down now can be reached.
                let inReach = connection["state"] as? String == "connected" || connection["transportType"] is String
                state = inReach ? "connected" : "not connected"
            }
            return Device(
                name: name, udid: udid, kind: simulated ? .simulator : .phone,
                model: hardware["marketingName"] as? String ?? hardware["productType"] as? String ?? "?",
                os: (parts["software"]?["osVersionNumber"] as? [String: Any])?["stringValue"] as? String ?? "?", state: state)
        }
        return found.sorted {
            ($0.isPhone ? 1 : 0, $0.name, $0.udid) < ($1.isPhone ? 1 : 0, $1.name, $1.udid)
        }
    }

    /// The devices a call's `device` names: one by its UDID, or every one of that exact name.
    func named(_ input: Input) throws -> (asked: String, found: [Device]) {
        guard let asked = input.string("device"), !asked.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw Refusal("device: a device's exact name or its UDID (the list tool names them)")
        }
        let found = try devices().filter { $0.udid == asked || $0.name == asked }
        guard !found.isEmpty else { throw Refusal("no device is named \(jsonText(asked)) (the list tool names them)") }
        return (asked, found)
    }

    /// The one device a call names, whatever its state.
    func one(_ input: Input) throws -> Device {
        let (asked, found) = try named(input)
        guard found.count == 1 else {
            throw Refusal("\(found.count) devices are named \(jsonText(asked)): pass one's UDID\n"
                + found.map(\.line).joined(separator: "\n"))
        }
        return found[0]
    }

    /// The one device a call names that a tool can reach now: a booted simulator, or a connected phone.
    func ready(_ input: Input) throws -> Device {
        let (asked, found) = try named(input)
        let ready = found.filter(\.isReady)
        if ready.count == 1 {
            use(ready[0])
            return ready[0]
        }
        let lines = (ready.isEmpty ? found : ready).map(\.line).joined(separator: "\n")
        if ready.count > 1 {
            throw Refusal("\(ready.count) devices in reach are named \(jsonText(asked)): pass one's UDID\n\(lines)")
        }
        let how = found.contains { !$0.isPhone }
            ? "is shut down: boot it first, with the boot tool"
            : "is not connected: unlock it, and bring it onto this Mac's network or attach it"
        throw Refusal("\(jsonText(asked)) \(how)\n\(lines)")
    }

    /// The address this Mac reaches a phone at now. Each new tunnel has another one, and this opens one where
    /// none is up. A simulator is this Mac.
    func address(of device: Device) throws -> String {
        guard device.isPhone else { return "::1" }
        let details = try devicectl(["device", "info", "details"], ["--device", device.udid, "--omit-deprecated-fields-in-json"])
        guard let address = (details["properties"] as? [String: [String: Any]])?["connection"]?["tunnelIPAddressString"] as? String else {
            throw Refusal("\(device.name) has no address on this Mac yet: unlock it, and attach it or bring it onto this Mac's network")
        }
        return address
    }

    /// Refuses a phone for a tool that only a simulator can do, in words that stop a second try.
    func simulatorOnly(_ device: Device, _ why: String) throws {
        if device.isPhone { throw Refusal("not on a phone: \(why)") }
    }

    /// Refuses a phone the caller has not named for tools that add or remove what is on it.
    func allowed(_ device: Device, to what: String) throws {
        guard device.isPhone, !phones.contains(device.name), !phones.contains(device.udid) else { return }
        throw Refusal("not on this phone: to \(what) on a phone, its name or UDID must be in the plugin's "
            + "`phones` setting (or IOS_DEVICE_PHONES), which the owner of the phone sets. A simulator needs none.")
    }
}

/// One line a device, for a person or a model to read.
public func describe(_ devices: [Device]) -> String {
    if devices.isEmpty {
        return "No simulator and no paired phone. The create tool makes a simulator; Xcode pairs a phone."
    }
    return devices.map(\.line).joined(separator: "\n")
}
