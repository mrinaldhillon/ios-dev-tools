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
    ("textSize", .oneOf(textSizes, note: "an accessibility size turns Larger Accessibility Sizes on")),
    ("increaseContrast", .flag),
    ("reduceMotion", .flag),
    ("reduceTransparency", .flag),
    ("showBorders", .flag),
    ("liquidGlassOpacity", .number(0...1, note: "0 fully translucent, 1 fully opaque")),
    ("lookAndFeel", .oneOf(["clear", "tinted"], note: "where the device supports it")),
    ("colorFilter", .oneOf(colorFilters, note: "reads back as on or off: devicectl does not report which")),
    ("colorFilterIntensity", .number(0.25...1, note: "with a colorFilter other than off or grayscale")),
    ("voiceOver", .flag),
]
private let settingNames = settings.map(\.name).joined(separator: ", ")

extension Host {
    /// The settings as they read now, by the names `set` takes. One devicectl does not report is left out.
    func readSettings(_ udid: String) throws -> [String: Any] {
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
        return found
    }

    func get(_ input: Input) throws -> ToolAnswer {
        let found = try readSettings(try ready(input).udid)
        return .text(settings.compactMap { setting in
            found[setting.name].map { "\(setting.name): \($0 as? String ?? jsonText($0))" }
        }.joined(separator: "\n"))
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
        let asked = try checkedSettings(input)
        let udid = try ready(input).udid
        let before = try readSettings(udid)
        var failed: [String] = []
        let appearance = appearanceFlags(asked)
        let voiceOver = Input.flag(asked["voiceOver"]).map { [$0 ? "--enable" : "--disable"] } ?? []
        for (what, flags) in [("appearance", appearance), ("voiceover", voiceOver)] where !flags.isEmpty {
            do {
                _ = try devicectl(["device", "settings", what], ["--device", udid] + flags)
            } catch let refusal as Refusal {
                failed.append(refusal.message)
            }
        }
        let after = try readSettings(udid)
        var wrong = !failed.isEmpty
        var lines = failed
        for name in settings.map(\.name) where asked[name] != nil {
            let was = before[name], now = after[name]
            let ok = sameSetting(asked[name], now)
            wrong = wrong || !ok
            var line = "\(name): was \(jsonText(was)), now \(jsonText(now))"
            if !ok { line += " — asked for \(jsonText(asked[name])), and it does not read so" }
            if ok, name == "appearance", sameSetting(was, now) {
                line += " (unchanged: it already read so; if the screen shows otherwise, set the other value, then this one)"
            }
            lines.append(line)
        }
        let text = lines.joined(separator: "\n")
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
