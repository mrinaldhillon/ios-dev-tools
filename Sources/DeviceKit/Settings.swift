import Foundation
import ToolKit

let textSizes = [
    "extra-small", "small", "medium", "large", "extra-large", "extra-extra-large", "extra-extra-extra-large",
    "accessibility-medium", "accessibility-large", "accessibility-extra-large",
    "accessibility-extra-extra-large", "accessibility-extra-extra-extra-large",
]
let colorFilters = ["off", "grayscale", "protanopia", "deuteranopia", "tritanopia"]

/// What a setting takes.
enum Rule {
    case oneOf([String], note: String?)
    case flag
    case number(ClosedRange<Double>, note: String)

    var schema: [String: Any] {
        switch self {
        case .oneOf(let values, let note):
            var schema: [String: Any] = ["enum": values]
            if let note { schema["description"] = note }
            return schema
        case .flag:
            return ["type": "boolean"]
        case .number(let range, let note):
            return ["type": "number", "minimum": range.lowerBound, "maximum": range.upperBound, "description": note]
        }
    }
}

/// What `set` takes, in the order `get` prints it.
let settings: [(name: String, rule: Rule)] = [
    ("appearance", .oneOf(["light", "dark"], note: nil)),
    ("textSize", .oneOf(textSizes, note: "an accessibility size turns Larger Accessibility Sizes on; the last is what Xcode calls AX5")),
    ("increaseContrast", .flag),
    ("reduceMotion", .flag),
    ("reduceTransparency", .flag),
    ("showBorders", .flag),
    ("liquidGlassOpacity", .number(0...1, note: "0 fully translucent, 1 fully opaque")),
    ("lookAndFeel", .oneOf(["clear", "tinted"], note: "where the device supports it")),
    ("colorFilter", .oneOf(colorFilters, note: "reads back as on or off: devicectl does not report which")),
    ("colorFilterIntensity", .number(0.25...1, note: "with a colorFilter other than off or grayscale")),
    ("voiceOver", .flag),
    ("appAccessibility", .flag),
]
private let settingNames = settings.map(\.name).joined(separator: ", ")

extension Host {
    /// Whether a simulator's apps make their accessibility elements while nothing that uses them is on.
    static var appAccessibility: [String] { ["com.apple.Accessibility", "ApplicationAccessibilityEnabled"] }

    /// The settings as they read now, by the names `set` takes. One devicectl does not report is left out.
    func readSettings(_ device: Device) throws -> [String: Any] {
        let udid = device.udid
        let now = try devicectl(["device", "info", "appearance"], ["--device", udid])
        func enabled(_ value: Any?) -> Any? { (value as? [String: Any])?["enabled"] ?? value }
        var found: [String: Any] = [:]
        if let style = now["userInterfaceStyle"] as? String { found["appearance"] = style.lowercased() }
        if let size = now["textSize"] as? String {
            found["textSize"] = size.lowercased().replacingOccurrences(of: " ", with: "-")
        }
        for name in ["increaseContrast", "reduceMotion", "reduceTransparency", "showBorders"] {
            if let value = enabled(now[name]) { found[name] = value }
        }
        if let opacity = now["liquidGlassOpacity"] { found["liquidGlassOpacity"] = opacity }
        if let look = now["lookAndFeel"] as? String { found["lookAndFeel"] = look.lowercased() }
        if let color = now["colorFilter"] as? [String: Any] {
            let on = Input.flag(color["enabled"]) ?? false
            let type = (color["type"] as? String ?? "on").lowercased().split(separator: " ").first.map(String.init) ?? "on"
            found["colorFilter"] = on ? type : "off"
            if on, let intensity = color["intensity"] { found["colorFilterIntensity"] = intensity }
        }
        if let voiceOver = try? devicectl(["device", "info", "voiceover"], ["--device", udid])["enabled"] {
            found["voiceOver"] = voiceOver
        }
        if device.isPhone { return found }
        // Apple's own test runs turn this on. Where it was never on, `defaults` has no such key and fails.
        let read = try? simctl(["spawn", udid, "defaults", "read"] + Self.appAccessibility)
        found["appAccessibility"] = ["1", "true"].contains(read?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        return found
    }

    func get(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        let found = try readSettings(device)
        let first = first(on: device)
        func plain(_ value: Any) -> String { value as? String ?? jsonText(value) }
        return .text(settings.compactMap { setting in
            found[setting.name].map { now in
                "\(setting.name): \(plain(now))" + (first[setting.name].map { " (before these tools: \(plain($0)))" } ?? "")
            }
        }.joined(separator: "\n"))
    }

    /// What each setting that `set` has changed read before the first change, kept in a file: a session can end, or be
    /// stopped, before it has put them back, and the phone is somebody's.
    private func first(on device: Device) -> [String: Any] {
        FileManager.default.contents(atPath: file(device, "settings")).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    private func keep(_ first: [String: Any], on device: Device) throws {
        let path = file(device, "settings")
        if first.isEmpty { try? FileManager.default.removeItem(atPath: path); return }
        try? FileManager.default.createDirectory(atPath: sessions, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard FileManager.default.createFile(atPath: path, contents: try JSONSerialization.data(withJSONObject: first), attributes: [.posixPermissions: 0o600])
        else { throw Refusal("nothing was changed: what the settings read now cannot be kept in \(sessions)") }
    }

    /// The settings a `set` call asks for, each one valid. The refusal names every one that is not.
    func checkedSettings(_ input: Input) throws -> [String: Any] {
        let asked = input.values.filter { $0.key != "device" }
        var wrong: [String] = []
        for name in asked.keys.sorted() {
            guard let rule = settings.first(where: { $0.name == name })?.rule else {
                wrong.append("\(name): no such setting (\(settingNames))")
                continue
            }
            switch rule {
            case .oneOf(let values, _):
                if !values.contains(asked[name] as? String ?? "") { wrong.append("\(name): one of \(values.joined(separator: ", "))") }
            case .flag:
                if Input.flag(asked[name]) == nil { wrong.append("\(name): true or false") }
            case .number(let range, _):
                if !(Input.number(asked[name]).map(range.contains) ?? false) {
                    wrong.append("\(name): a number from \(jsonText(range.lowerBound)) to \(jsonText(range.upperBound))")
                }
            }
        }
        if !wrong.isEmpty { throw Refusal(wrong.joined(separator: "\n")) }
        if asked.isEmpty { throw Refusal("nothing to set: pass one or more of \(settingNames)") }
        if asked["colorFilterIntensity"] != nil, ["off", "grayscale"].contains(asked["colorFilter"] as? String ?? "off") {
            throw Refusal("colorFilterIntensity: pass it with a colorFilter other than off or grayscale")
        }
        return asked
    }

    /// devicectl's flags for the appearance settings asked for.
    func appearanceFlags(_ asked: [String: Any]) -> [String] {
        func onOff(_ flag: Bool) -> String { flag ? "on" : "off" }
        var out: [String] = []
        if let mode = asked["appearance"] as? String { out += ["--mode", mode] }
        if let size = asked["textSize"] as? String {
            // An accessibility size is refused without it, and it is not left on after one.
            out += ["--text-size", size, "--larger-accessibility-sizes", onOff(size.hasPrefix("accessibility"))]
        }
        for (name, flag) in [("increaseContrast", "--increase-contrast"), ("reduceMotion", "--reduce-motion"),
                             ("reduceTransparency", "--reduce-transparency"), ("showBorders", "--show-borders")] {
            if let value = Input.flag(asked[name]) { out += [flag, onOff(value)] }
        }
        if let opacity = asked["liquidGlassOpacity"] { out += ["--liquid-glass-opacity", jsonText(opacity)] }
        if let look = asked["lookAndFeel"] as? String { out += ["--look-and-feel", look] }
        if let filter = asked["colorFilter"] as? String {
            out += ["--color-filter", onOff(filter != "off")]
            if filter != "off" { out += ["--color-filter-type", filter] }
        }
        if let intensity = asked["colorFilterIntensity"] { out += ["--color-filter-intensity", jsonText(intensity)] }
        return out
    }

    func set(_ input: Input) throws -> ToolAnswer {
        let back = try input.flag("putBack", says: "true, by itself: every setting as it was before these tools") ?? false
        guard !back || input.values.keys.allSatisfy({ ["device", "putBack"].contains($0) }) else { throw Refusal("putBack goes by itself, without a setting") }
        let asked = back ? [:] : try checkedSettings(input)
        let device = try ready(input)
        if asked["appAccessibility"] != nil {
            try simulatorOnly(device, "appAccessibility: a phone's apps give their elements when a test or VoiceOver asks")
        }
        // What a setting read first is kept in one file a device: two callers at once would each write it without the other's.
        return try alone(on: device, "settings-lock") { try change(device, back: back, asked) }
    }

    private func change(_ device: Device, back: Bool, _ wanted: [String: Any]) throws -> ToolAnswer {
        let udid = device.udid
        var asked = wanted
        var first = first(on: device)
        var failed: [String] = []
        if back {
            guard !first.isEmpty else { throw Refusal("nothing to put back: no setting of \(device.name) was changed by these tools") }
            for (name, value) in first {
                if (try? checkedSettings(Input([name: value]))) != nil { asked[name] = value; continue }
                failed.append("\(name): was \(jsonText(value)) before these tools, which Apple's command does not take: put it back on the device")
                first[name] = nil
            }
        }
        let before = try readSettings(device)
        // The intensity is not reported while no filter is on, and is then nothing to put back.
        let unread = back ? [] : asked.keys.sorted().filter { before[$0] == nil && !($0 == "colorFilterIntensity" && before["colorFilter"] as? String == "off") }
        guard unread.isEmpty else {
            throw Refusal("nothing was changed: what \(unread.joined(separator: " and ")) is now cannot be read on \(device.name), so it could not be put back. Try again, or leave it out")
        }
        for name in asked.keys where first[name] == nil { first[name] = before[name] }
        if !back { try keep(first, on: device) }
        let appearance = appearanceFlags(asked)
        let voiceOver = Input.flag(asked["voiceOver"]).map { [$0 ? "--enable" : "--disable"] } ?? []
        for (what, flags) in [("appearance", appearance), ("voiceover", voiceOver)] where !flags.isEmpty {
            do {
                _ = try devicectl(["device", "settings", what], ["--device", udid] + flags)
            } catch let refusal as Refusal {
                failed.append(refusal.message)
            }
        }
        if let on = Input.flag(asked["appAccessibility"]) {
            do { try simctl(["spawn", udid, "defaults", "write"] + Self.appAccessibility + ["-bool", "\(on)"]) } catch { failed.append("\(error)") }
        }
        let after = try readSettings(device)
        var wrong = !failed.isEmpty
        var lines = failed
        for name in settings.map(\.name) where asked[name] != nil {
            let was = before[name], now = after[name]
            let ok = sameSetting(asked[name], now)
            if back, ok, sameSetting(was, now) { first[name] = nil; continue }
            wrong = wrong || !ok
            var line = "\(name): was \(jsonText(was)), now \(jsonText(now))"
            if !ok { line += " — asked for \(jsonText(asked[name])), and it does not read so" }
            if ok, name == "appearance", sameSetting(was, now) {
                line += " (unchanged: it already read so; if the screen shows otherwise, set the other value, then this one)"
            }
            // Of a filter that is on, devicectl does not say which it is.
            let isUnknown = name == "colorFilter" && first[name] as? String == "on"
            if isUnknown { line += " (which filter was on before cannot be read: putBack cannot bring it back, the device's own settings can)" }
            lines.append(line)
            if !isUnknown, sameSetting(first[name], now) { first[name] = nil }  // as it was before the first change
        }
        try keep(first, on: device)
        let text = lines.isEmpty ? "every setting is as it was" : lines.joined(separator: "\n")
        if wrong { throw Refusal(text) }
        return .text(text)
    }
}

/// Whether what a setting reads now is what was asked for.
func sameSetting(_ asked: Any?, _ now: Any?) -> Bool {
    if now as? String == "on" {  // a color filter whose type devicectl does not report
        return asked as? String != "off" && Input.flag(asked) != false
    }
    if let a = Input.number(asked), let b = Input.number(now) { return abs(a - b) < 0.01 }
    if let a = Input.flag(asked), let b = Input.flag(now) { return a == b }
    if let a = asked as? String, let b = now as? String { return a == b }
    return false
}
