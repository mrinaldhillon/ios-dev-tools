import CoreGraphics
import DeviceKit
import Foundation
import ImageIO
import ToolKit

/// Stands in for this Mac's `devicectl` and `simctl`: keeps devices, their settings and their apps,
/// and answers as Apple's commands do. Tests look at what a tool answered and at this state.
final class Machine {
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

        static func simulator(_ name: String, _ udid: String, on: Bool = true) -> Unit { Unit(name: name, udid: udid, on: on) }
        static func phone(_ name: String, _ udid: String) -> Unit { Unit(name: name, udid: udid, isPhone: true) }
    }

    var units: [Unit]
    var logged: [String] = []
    private var nextPid = 500

    init(_ units: [Unit]) { self.units = units }


    subscript(udid: String) -> Unit {
        get { units.first { $0.udid == udid }! }
        set { units[units.firstIndex { $0.udid == udid }!] = newValue }
    }

    func tool(_ name: String, phones: [String] = []) -> Tool {
        deviceTools(run: run, phones: phones).first { $0.name == name }!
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

    func run(_ argv: [String], _ timeout: TimeInterval) throws -> CommandResult {
        argv[1] == "devicectl" ? try devicectl(Array(argv.dropFirst(2))) : simctl(Array(argv.dropFirst(2)))
    }

    private func failure(_ words: String) -> CommandResult { CommandResult(status: 1, stderr: words) }

    private func devicectl(_ words: [String]) throws -> CommandResult {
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
                    "hardwareProperties": ["platform": "iOS", "reality": unit.isPhone ? "physical" : "simulated",
                                           "marketingName": "iPhone 17", "udid": unit.udid],
                    "deviceProperties": ["name": unit.name, "osVersionNumber": "27.3",
                                         "bootState": unit.on ? "booted" : "shutdown"],
                    "connectionProperties": ["pairingState": "paired", "tunnelState": unit.isPhone && unit.on ? "connected" : "disconnected"],
                ]
            }])
        }
        let udid = option("--device")!
        rest.removeSubrange(rest.firstIndex(of: "--device")!...rest.firstIndex(of: "--device")! + 1)
        var unit = self[udid]
        defer { self[udid] = unit }

        switch command {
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
        case "device info apps":
            let wanted = option("--bundle-id")
            let apps = unit.installed.filter { wanted == nil || $0 == wanted }.sorted().map {
                ["name": $0.split(separator: ".").last.map(String.init) ?? $0, "bundleIdentifier": $0, "version": "1.0",
                 "url": "file:///private/var/containers/Bundle/\($0).app/"]
            }
            return try answer(["apps": apps])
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
        case "boot": self[words[1]].on = true
        case "shutdown": self[words[1]].on = false
        case "erase": self[words[1]].installed = []; self[words[1]].erased = true
        case "delete": units.removeAll { $0.udid == words[1] }
        case "uninstall": self[words[1]].installed.remove(words[2])
        case "terminate":
            guard self[words[1]].running.removeValue(forKey: words[2]) != nil else {
                return failure("Simulator device failed to terminate \(words[2]).\nfound nothing to terminate")
            }
        case "spawn":
            return text((["Timestamp               Ty Process[PID:TID]"] + logged).joined(separator: "\n"))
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
