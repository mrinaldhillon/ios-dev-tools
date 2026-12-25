import Foundation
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
        try simctl(["boot", device.udid])
        try simctl(["bootstatus", device.udid], timeout: Self.bootTimeout)  // returns when the device is ready
        return "\(device.name) is booted"
    }

    func shutdown(_ device: Device) throws -> String {
        if device.state != "booted" { return "\(device.name) is already shut down" }
        try simctl(["shutdown", device.udid])
        return "\(device.name) is shut down"
    }

    func power(_ what: String, _ input: Input) throws -> ToolAnswer {
        let device = try one(input)
        try simulatorOnly(device, Self.noPower)
        switch what {
        case "boot": return .text(try boot(device))
        case "shutdown": return .text(try shutdown(device))
        default:
            let down = try shutdown(device)
            try simctl(["boot", device.udid])
            try simctl(["bootstatus", device.udid], timeout: Self.bootTimeout)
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
        try simulatorOnly(device, "this tool reads a simulator's log; a phone's is read in Xcode's console or the Console app")
        let process = try input.matching("process", "[A-Za-z0-9_. -]{1,80}",
                                         says: "a process's name, of letters, digits, spaces, _ . and -")
        let minutes = try input.whole("minutes", default: 5, from: 1, to: 60)
        let lines = try input.whole("lines", default: 100, from: 1, to: 500)
        var predicate = "process == \"\(process)\""
        var holding = ""
        if input.has("contains") {
            guard let text = input.string("contains"), !text.isEmpty, text.count <= 200, !text.contains("\n") else {
                throw Refusal("contains: one line of text, up to 200 characters")
            }
            // The predicate's own string quoting.
            let quoted = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            predicate += " AND eventMessage CONTAINS[c] \"\(quoted)\""
            holding = " holding \(jsonText(text))"
        }
        let out = try simctl(["spawn", device.udid, "log", "show", "--last", "\(minutes)m", "--style", "compact",
                              "--predicate", predicate], timeout: 120)
        // The first row is the column heads.
        let found = out.split(separator: "\n").dropFirst()
            .filter { !$0.allSatisfy(\.isWhitespace) }.map { String($0.prefix(600)) }
        if found.isEmpty { return .text("\(process) logged nothing in the last \(minutes) minutes\(holding)") }
        let left = found.count - lines
        return .text((left > 0 ? "(\(left) earlier lines left out)\n" : "") + found.suffix(lines).joined(separator: "\n"))
    }
}
