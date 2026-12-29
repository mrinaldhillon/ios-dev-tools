import Foundation
import ToolKit

/// XCUIElement.ElementType's cases, each at its raw value (XCUIElementTypes.h, Xcode 27.3).
let elementTypes = [
    "Any", "Other", "Application", "Group", "Window", "Sheet", "Drawer", "Alert", "Dialog", "Button", "RadioButton",
    "RadioGroup", "CheckBox", "DisclosureTriangle", "PopUpButton", "ComboBox", "MenuButton", "ToolbarButton",
    "Popover", "Keyboard", "Key", "NavigationBar", "TabBar", "TabGroup", "Toolbar", "StatusBar", "Table",
    "TableRow", "TableColumn", "Outline", "OutlineRow", "Browser", "CollectionView", "Slider", "PageIndicator",
    "ProgressIndicator", "ActivityIndicator", "SegmentedControl", "Picker", "PickerWheel", "Switch", "Toggle",
    "Link", "Image", "Icon", "SearchField", "ScrollView", "ScrollBar", "StaticText", "TextField", "SecureTextField",
    "DatePicker", "TextView", "Menu", "MenuItem", "MenuBar", "MenuBarItem", "Map", "WebView", "IncrementArrow",
    "DecrementArrow", "Timeline", "RatingIndicator", "ValueIndicator", "SplitGroup", "Splitter",
    "RelevanceIndicator", "ColorWell", "HelpTag", "Matte", "DockItem", "Ruler", "RulerMarker", "Grid",
    "LevelIndicator", "Cell", "LayoutArea", "LayoutItem", "Handle", "Stepper", "Tab", "TouchBar", "StatusItem",
]

/// What a call says about the element it means.
private struct Target {
    var label: String?
    var identifier: String?
    var type: Int?
    var index: Int?
    var wait: Double?

    var isNamed: Bool { label != nil || identifier != nil }
    var typeName: String? { type.map { elementTypes[$0] } }

    /// The fields the runner reads.
    var request: [String: Any] {
        var request: [String: Any] = [:]
        // `elements` prints the first 200 characters of a long name and an ellipsis: named as printed, it is matched by its start.
        for (name, text) in [("label", label), ("identifier", identifier)] {
            guard let text else { continue }
            if text.count == 201, text.hasSuffix("…") { request[name + "Starts"] = String(text.dropLast()) } else { request[name] = text }
        }
        if let type { request["type"] = type }
        if let index { request["index"] = index }
        if let wait { request["wait"] = wait }
        return request
    }

    /// `labelled "General"`, `with the identifier "x"`, or both.
    var words: String {
        [label.map { "labelled \(jsonText($0))" }, identifier.map { "with the identifier \(jsonText($0))" }]
            .compactMap { $0 }.joined(separator: " ")
    }
}

private let appStates = ["in an unknown state", "not running", "suspended in the background", "running in the background", "in front"]

/// A frame comes from the app on the device: a number no screen has is printed as it came.
private func whole(_ number: Double) -> String {
    number.isFinite && abs(number) < 1e15 ? String(Int(number.rounded())) : String(number)
}

private func short(_ text: String) -> String { text.count > 200 ? String(text.prefix(200)) + "…" : text }

/// One element as a line: its type, what names it, where it is, and its states.
private func line(_ element: [String: Any], screen: [Double]? = nil) -> String {
    let type = element["type"] as? Int ?? 1
    var words = [elementTypes.indices.contains(type) ? elementTypes[type] : "Other"]
    if let label = element["label"] as? String { words.append(jsonText(short(label))) }
    for name in ["identifier", "value", "placeholder"] {
        if let text = element[name] as? String { words.append("\(name == "identifier" ? "id" : name)=\(jsonText(short(text)))") }
    }
    let frame = (element["frame"] as? [Any])?.compactMap(Input.number) ?? []
    if frame.count == 4 {
        words.append("\(whole(frame[0])),\(whole(frame[1])) \(whole(frame[2]))×\(whole(frame[3]))")
    }
    for state in ["disabled", "selected", "focused"] where Input.flag(element[state]) == true { words.append(state) }
    if let screen, frame.count == 4, screen.count == 4 {
        if frame[2] == 0 || frame[3] == 0 { words.append("not on the screen") }
        else if frame[1] >= screen[1] + screen[3] { words.append("below the screen") }
        else if frame[1] + frame[3] <= screen[1] { words.append("above the screen") }
        else if frame[0] >= screen[0] + screen[2] { words.append("right of the screen") }
        else if frame[0] + frame[2] <= screen[0] { words.append("left of the screen") }
    }
    return words.joined(separator: " ")
}

extension Host {
    /// The app a call is about: the one it names, or the Home Screen, which also holds iOS's own alerts.
    private func app(_ input: Input) throws -> String {
        input.has("bundleId") ? try bundle(input) : Self.springboard
    }

    private func decimal(_ input: Input, _ name: String, from low: Double, to high: Double) throws -> Double? {
        guard input.has(name) else { return nil }
        guard let number = Input.number(input.values[name]), (low...high).contains(number) else {
            throw Refusal("\(name): a number from \(jsonText(low)) to \(jsonText(high))")
        }
        return number
    }

    private func elementType(_ input: Input) throws -> Int? {
        guard input.has("type") else { return nil }
        guard let asked = input.string("type"),
              let type = elementTypes.firstIndex(where: { $0.caseInsensitiveCompare(asked) == .orderedSame }), type > 0
        else { throw Refusal("type: an element type as elements prints it, such as Button, TextField, Switch, Cell or StaticText") }
        return type
    }

    private func target(_ input: Input) throws -> Target {
        var target = Target()
        for name in ["label", "identifier"] where input.has(name) {
            guard let text = input.string(name), !text.isEmpty, text.count <= 1000 else {
                throw Refusal("\(name): the element's \(name), exactly as elements prints it")
            }
            if name == "label" { target.label = text } else { target.identifier = text }
        }
        target.type = try elementType(input)
        if input.has("index") { target.index = try input.whole("index", default: 1, from: 1, to: 1000) }
        target.wait = try decimal(input, "wait", from: 0, to: 30)
        if !target.isNamed, target.type != nil || target.index != nil || target.wait != nil {
            throw Refusal("type, index and wait go with a label or an identifier")
        }
        return target
    }

    /// One request to the device's runner, started if need be. What the runner could not do comes
    /// back as a refusal that says what to do next.
    private func ask(_ device: Device, _ app: String, _ request: [String: Any], about target: Target = Target(),
                     timeout: TimeInterval = 90) throws -> [String: Any] {
        let reply: [String: Any] = try alone(on: device) {
            let session = try session(on: device)
            do {
                return try send(session, request.merging(["app": app]) { $1 }, timeout: timeout)
            } catch {
                throw Refusal("the screen runner on \(device.name) stopped answering: call again, and it is started anew")
            }
        }
        if Input.flag(reply["ok"]) == true { return reply }
        let noun = (target.typeName.map { $0 + " " } ?? "") + "element"
        let place = "on the screen of \(app)"
        switch reply["error"] as? String {
        case "not-front":
            let state = reply["state"] as? Int ?? 0
            throw Refusal("\(app) is not in front on \(device.name) (it is \(appStates.indices.contains(state) ? appStates[state] : appStates[0])): "
                + "start it or bring it forward with the launch tool")
        case "no-match":
            if let index = target.index, let count = reply["count"] as? Int {
                throw Refusal("index \(index): only \(count) \(noun)s \(target.words) are \(place)")
            }
            throw Refusal("no \(noun) \(target.words) is \(place) (the elements tool lists what is)")
        case "several":
            let matches = (reply["matches"] as? [[String: Any]] ?? []).map { line($0) }
            let are = [target.label.map { "are labelled \(jsonText($0))" }, target.identifier.map { "have the identifier \(jsonText($0))" }]
                .compactMap { $0 }.joined(separator: " and ")
            throw Refusal("\(jsonText(reply["count"])) \(noun)s \(place) \(are): pass \(target.type == nil ? "type, or " : "")index "
                + "from 1 in this order\n" + matches.joined(separator: "\n"))
        case "covered":
            throw Refusal("\((reply["element"] as? [String: Any]).map { line($0) } ?? noun) is \(place) but cannot take a touch: "
                + "it is covered, or outside the screen. Swipe to bring it into view")
        case "still-front":
            throw Refusal("Home was pressed on \(device.name), but \(reply["app"] as? String ?? "the app") is still in front: "
                + "take a screenshot to see why, or press it again")
        case "no-button":
            throw Refusal("\(device.name) has no \(request["button"] as? String ?? "such") button")
        case "token", "unknown":
            throw Refusal("the screen runner on \(device.name) is not this version's: stop it with stop_runner, then call again")
        default:
            let said = reply["said"] as? String ?? "the runner gave no reason"
            if said.contains("keyboard focus") {
                throw Refusal("no field has the keyboard: name the field with label or identifier, or tap it first")
            }
            throw Refusal(said)
        }
    }

    func elements(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        let app = try app(input)
        let type = try elementType(input)
        let limit = try input.whole("limit", default: 150, from: 1, to: 1000)
        var holding: String?
        if input.has("contains") {
            guard let text = input.string("contains"), !text.isEmpty, text.count <= 200 else {
                throw Refusal("contains: text, up to 200 characters")
            }
            holding = text.lowercased()
        }
        let all = try ask(device, app, ["command": "elements"])["elements"] as? [[String: Any]] ?? []
        let screen = (all.first?["frame"] as? [Any])?.compactMap(Input.number)

        var lines: [String] = []
        var keyboard: Int?  // the depth of a keyboard whose keys are being passed over
        var named: [(depth: Int, label: String?)] = []  // the listed elements this one is inside
        for element in all.dropFirst() {
            let depth = element["depth"] as? Int ?? 0
            if let above = keyboard {
                if depth > above { continue }
                keyboard = nil
            }
            while let last = named.last, last.depth >= depth { named.removeLast() }
            let kind = element["type"] as? Int ?? 1
            let label = element["label"] as? String
            let texts = ["label", "identifier", "value", "placeholder"].compactMap { element[$0] as? String }
            var shown = line(element, screen: screen)
            if kind == 19 {
                keyboard = depth
                shown += " (its keys are left out)"
            } else if texts.isEmpty || (type == nil && kind == 43 && label == nil) {
                continue  // nothing names it; or a picture with no label, which is decoration
            } else if type == nil, texts.count == 1, let label, named.last?.label == label {
                continue  // the text inside a button says what the button already says
            }
            named.append((depth, label))
            if let type, kind != type { continue }
            if let holding, !texts.contains(where: { $0.lowercased().contains(holding) }) { continue }
            lines.append(shown)
        }
        let title = (all.first?["label"] as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : " \(jsonText(short($0)))" } ?? ""
        let count = lines.count > limit
            ? "the first \(limit) of \(lines.count) elements with a name, of \(all.count); narrow with type or contains"
            : "\(lines.count) element\(lines.count == 1 ? "" : "s") with a name, of \(all.count)"
        let size = screen.map { $0.count == 4 ? "; the screen is \(whole($0[2]))×\(whole($0[3]))" : "" } ?? ""
        let head = "\(app)\(title) on \(device.name): \(count). Frames are x,y width×height in points\(size)."
        return .text(([head] + lines.prefix(limit)).joined(separator: "\n"))
    }

    func tap(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        let app = try app(input)
        let target = try target(input)
        let x = try decimal(input, "x", from: 0, to: 10000), y = try decimal(input, "y", from: 0, to: 10000)
        let hold = try decimal(input, "hold", from: 0.1, to: 30)
        let twice = try input.flag("double", says: "true to tap twice") ?? false
        guard target.isNamed != (x != nil || y != nil), (x == nil) == (y == nil) else {
            throw Refusal("what to tap: label or identifier, or x and y (points, as elements prints frames), and not both")
        }
        if hold != nil, twice { throw Refusal("hold or double, not both") }
        var request: [String: Any] = target.request.merging(["command": "tap"]) { $1 }
        if let x, let y { request.merge(["x": x, "y": y]) { $1 } }
        if let hold { request["hold"] = hold }
        if twice { request["double"] = true }
        let reply = try ask(device, app, request, about: target, timeout: 90 + (target.wait ?? 0) + (hold ?? 0))
        let how = hold.map { "held for \(jsonText($0)) second\($0 == 1 ? "" : "s")" } ?? (twice ? "double-tapped" : "tapped")
        if let x, let y { return .text("\(how) at \(jsonText(x)),\(jsonText(y))") }
        return .text("\(how) \((reply["element"] as? [String: Any]).map { line($0) } ?? "it")")
    }

    func typeText(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        let app = try app(input)
        let target = try target(input)
        guard let text = input.string("text"), !text.isEmpty, text.count <= 5000 else {
            throw Refusal("text: what to type, up to 5000 characters")
        }
        let reply = try ask(device, app, target.request.merging(["command": "type", "text": text]) { $1 }, about: target,
                            timeout: 120 + (target.wait ?? 0))
        // What was typed is not repeated: it can be a password.
        let into = (reply["element"] as? [String: Any]).map { " into \(line($0))" } ?? ""
        return .text("typed \(text.count) character\(text.count == 1 ? "" : "s")\(into)")
    }

    func swipe(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        let app = try app(input)
        let target = try target(input)
        let points = try ["fromX", "fromY", "toX", "toY"].map { try decimal(input, $0, from: 0, to: 10000) }
        let direction = input.string("direction")
        let how = "how to swipe: direction (up, down, left or right), or fromX, fromY, toX and toY for a slow drag between two points"
        if let direction, points.allSatisfy({ $0 == nil }) {
            guard ["up", "down", "left", "right"].contains(direction) else { throw Refusal(how) }
            guard !input.has("hold") else { throw Refusal("hold goes with a drag between two points") }
            let reply = try ask(device, app, target.request.merging(["command": "swipe", "direction": direction]) { $1 }, about: target,
                                timeout: 90 + (target.wait ?? 0))
            return .text("swiped \(direction)" + ((reply["element"] as? [String: Any]).map { " on \(line($0))" } ?? ""))
        }
        let all = points.compactMap { $0 }
        guard !input.has("direction"), all.count == 4, !target.isNamed else { throw Refusal(how) }
        guard all[0] != all[2] || all[1] != all[3] else { throw Refusal("a drag ends somewhere else than it starts") }
        let hold = try decimal(input, "hold", from: 0, to: 30)
        var request: [String: Any] = ["command": "swipe", "from": [all[0], all[1]], "to": [all[2], all[3]]]
        if let hold { request["hold"] = hold }
        _ = try ask(device, app, request, timeout: 120 + (hold ?? 0))
        return .text("dragged from \(jsonText(all[0])),\(jsonText(all[1])) to \(jsonText(all[2])),\(jsonText(all[3]))")
    }

    func press(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        guard let button = input.string("button"), buttons.contains(button) else {
            throw Refusal("button: one of \(buttons.joined(separator: ", "))")
        }
        if !device.isPhone, button.hasPrefix("volume") { throw Refusal("not on a simulator: a simulator has no volume buttons") }
        _ = try ask(device, Self.springboard, ["command": "press", "button": button])
        return .text("pressed \(button)")
    }
}

let buttons = ["home", "action", "camera", "volumeUp", "volumeDown"]
