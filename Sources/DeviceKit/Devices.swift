import Foundation
import ToolKit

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
}

/// Apple's `devicectl`, which reaches both simulators and phones.
public struct DeviceCtl {
    static let xcrun = "/usr/bin/xcrun"
    let run: Runner

    public init(run: @escaping Runner) { self.run = run }

    /// Runs one `devicectl` command and returns the `result` of its JSON answer.
    func result(_ arguments: [String], timeout: TimeInterval = 60) throws -> [String: Any] {
        let scratch = try ScratchDirectory()
        defer { scratch.remove() }
        let answer = scratch.url.appendingPathComponent("answer.json")
        let done = try run([Self.xcrun, "devicectl"] + arguments + ["--json-output", answer.path], timeout)
        guard done.status == 0 else {
            let said = done.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw Refusal("devicectl \(arguments.prefix(2).joined(separator: " ")) failed: "
                + (said.isEmpty ? "exit \(done.status)" : said))
        }
        guard let data = try? Data(contentsOf: answer),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = object["result"] as? [String: Any]
        else {
            throw Refusal("devicectl \(arguments.prefix(2).joined(separator: " ")) gave no JSON answer")
        }
        return result
    }

    /// Every iPhone and iPad this Mac knows: simulators first, then phones, each by name.
    public func devices() throws -> [Device] {
        let listed = try result(["list", "devices"])["devices"] as? [[String: Any]] ?? []
        let found = listed.compactMap { entry -> Device? in
            let hardware = entry["hardwareProperties"] as? [String: Any] ?? [:]
            let properties = entry["deviceProperties"] as? [String: Any] ?? [:]
            let connection = entry["connectionProperties"] as? [String: Any] ?? [:]
            guard hardware["platform"] as? String == "iOS",
                  let name = properties["name"] as? String,
                  let udid = hardware["udid"] as? String
            else { return nil }
            let simulated = hardware["reality"] as? String == "simulated"
            let state: String
            if simulated {
                state = properties["bootState"] as? String == "booted" ? "booted" : "shutdown"
            } else if connection["pairingState"] as? String != "paired" {
                state = "not paired"
            } else {
                state = connection["tunnelState"] as? String == "connected" ? "connected" : "not connected"
            }
            return Device(
                name: name, udid: udid, kind: simulated ? .simulator : .phone,
                model: hardware["marketingName"] as? String ?? hardware["productType"] as? String ?? "?",
                os: properties["osVersionNumber"] as? String ?? "?", state: state)
        }
        return found.sorted {
            ($0.kind == .simulator ? 0 : 1, $0.name, $0.udid) < ($1.kind == .simulator ? 0 : 1, $1.name, $1.udid)
        }
    }
}

/// One line a device, for a person or a model to read.
public func describe(_ devices: [Device]) -> String {
    if devices.isEmpty {
        return "No simulator and no paired phone. Create a simulator in Xcode, or pair a phone."
    }
    return devices.map {
        "\($0.name) · \($0.kind.rawValue) · \($0.model) · iOS \($0.os) · \($0.state) · \($0.udid)"
    }.joined(separator: "\n")
}
