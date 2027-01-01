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
struct Target {
    var label: String?
    var identifier: String?
    var type: Int?
    var index: Int?
    var wait: Double?
    var contains: String?

    var isNamed: Bool { label != nil || identifier != nil || contains != nil }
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
        if let contains { request["contains"] = contains }
        return request
    }

    /// ` labelled "General"`, ` with the identifier "x"`, or both, each after a space; nothing for a type alone.
    var words: String {
        [label.map { "labelled \(jsonText($0))" }, identifier.map { "with the identifier \(jsonText($0))" },
         contains.map { "that holds \(jsonText($0))" }]
            .compactMap { $0 }.map { " " + $0 }.joined()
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

/// The element an answer is about, as a line, or else `noun`.
private func element(_ reply: [String: Any], _ noun: String) -> String {
    (reply["element"] as? [String: Any]).map { line($0) } ?? noun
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

    /// Text that an element's label, identifier or value is to hold.
    private func holding(_ input: Input) throws -> String? {
        guard input.has("contains") else { return nil }
        guard let text = input.string("contains"), !text.isEmpty, text.count <= 200 else {
            throw Refusal("contains: text, up to 200 characters")
        }
        return text
    }

    /// `byType`: a type alone names an element, as it has to where nothing else does.
    private func target(_ input: Input, byType: Bool = false) throws -> Target {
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
        if !target.isNamed, !(byType && target.type != nil), target.type != nil || target.index != nil || target.wait != nil {
            throw Refusal("type, index and wait go with a label or an identifier")
        }
        return target
    }

    /// One request to the device's runner, started if need be. What the runner could not do comes
    /// back as a refusal that says what to do next.
    func ask(_ device: Device, _ app: String, _ request: [String: Any], about target: Target = Target(),
                     timeout: TimeInterval = 90) throws -> [String: Any] {
        struct Held: Error {}
        let reply: [String: Any] = try alone(on: device) {
            // An app that a debugger has stopped cannot answer, and only whoever holds the debugger can let it go on: there is
            // nothing to wait for. One look does not show it, as a breakpoint that logs and goes on suspends the app too.
            var ran: UInt64?
            func standsStill() -> Bool {
                let now = automation.suspended(device.udid, app)
                defer { ran = now }
                return now != nil && now == ran
            }
            let causes = "by a debugger, or by iOS in the background: let it continue, or bring it forward with the launch tool, then"
            /// Refuses, unless the app is in the background, where it is iOS that suspends it and the runner says so itself.
            func refuseIfHeld(_ session: Session) throws {
                guard let reply = try? send(session, ["command": "state", "app": app], timeout: 2) else {
                    throw Refusal("\(app) is suspended on \(device.name), \(causes) call again")  // the runner still waits for it
                }
                if reply["state"] as? Int == appStates.firstIndex(of: "in front") {
                    throw Refusal("\(app) is stopped by a debugger on \(device.name): let it continue, then call again")
                }
            }
            var still = standsStill()
            if ran != nil {
                automation.pause(0.5)
                still = standsStill()
            }
            if still, let known = saved(device), isRunner(known.pid) { try refuseIfHeld(known) }
            let session = try session(on: device)
            if still { try refuseIfHeld(session) }
            do {
                return try send(session, request.merging(["app": app]) { $1 }, timeout: timeout) {
                    if !still, standsStill() { throw Held() }
                }
            } catch is Held {
                throw Refusal("\(app) was suspended on \(device.name) before the answer came, \(causes) read elements for what was done")
            } catch {
                throw Refusal("the screen runner on \(device.name) stopped answering: "
                    + (device.isPhone ? "if a debugger has stopped \(app), let it continue; then " : "") + "call again, and it is started anew")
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
                throw Refusal("index \(index): only \(count) \(noun)s\(target.words) are \(place)")
            }
            throw Refusal("no \(noun)\(target.words) is \(place) (the elements tool lists what is)")
        case "several":
            let matches = (reply["matches"] as? [[String: Any]] ?? []).map { line($0) }
            let are = [target.label.map { "are labelled \(jsonText($0))" }, target.identifier.map { "have the identifier \(jsonText($0))" }]
                .compactMap { $0 }.joined(separator: " and ")
            throw Refusal("\(jsonText(reply["count"])) \(noun)s \(are.isEmpty ? "are \(place)" : "\(place) \(are)"): pass \(target.type == nil ? "type, or " : "")index "
                + "from 1 in this order\n" + matches.joined(separator: "\n"))
        case "covered":
            throw Refusal("\(element(reply, noun)) is \(place) but cannot take a touch: "
                + "it is covered, or outside the screen" + (request["command"] as? String == "scroll" ? "" : ". scroll_to brings it into view"))
        case "waited":
            let time = "after \(seconds(request["seconds"]))"
            if let element = reply["element"] as? [String: Any] { throw Refusal("\(line(element)) is still \(place) \(time)") }
            throw Refusal("no \(noun)\(target.words) is \(place) \(time) (the elements tool lists what is)")
        case "not-scrolled-to":
            let drags = reply["drags"] as? Int ?? 0
            let time = "in \(seconds(request["seconds"])) and \(drags) drags"
            if target.words.isEmpty, target.type == nil { throw Refusal("the end of the list was not reached \(time): call again") }
            let what = "no \(noun)\(target.words)"
            if Input.flag(reply["ends"]) == true {
                throw Refusal("\(what) came into view \(place): the list was searched to its end\(request["toward"].map { " \($0)" } ?? "s") in \(drags) drag\(drags == 1 ? "" : "s"). "
                    + "A list inside that list, or one that moves sideways, is searched only with `inside`")
            }
            // Without the way, the next call would begin with the part this one has searched.
            throw Refusal("\(what) came into view \(place) \(time). The list goes on: call again with toward: \(reply["toward"] as? String ?? "below")")
        case "moves-back":
            throw Refusal("\(element(reply, noun)) was in view \(place), and the list moved back by itself: iOS keeps the field that "
                + "has the keyboard in view. Close the keyboard first")
        case "not-emptied":
            throw Refusal("the field could not be emptied \(place), and nothing was typed")
        case "no-room":
            throw Refusal("too little of the list is in view \(place) to drag it: close what covers it, such as the keyboard")
        case "not-read":
            throw Refusal("\(element(reply, noun)) was set, and is not on the screen any more: read elements for what is")
        case "no-list":
            throw Refusal("nothing \(place) scrolls")
        case "no-inside":
            throw Refusal("inside: no element labelled or identified \(jsonText(request["inside"])) is \(place) (the elements tool lists what is)")
        case "adjust-switch":
            throw Refusal("to: on or off, for \(element(reply, noun))")
        case "adjust-slider":
            throw Refusal("to: a number from 0 to 1, for \(element(reply, noun))")
        case "not-adjustable":
            throw Refusal("\(element(reply, noun)) is no Switch, Slider or PickerWheel: tap it instead")
        case "not-taken":
            throw Refusal("the switch was tapped and still reads otherwise: \(element(reply, noun))")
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

    func elements(_ input: Input) throws -> ToolAnswer { .text(try elements(input, atRest: false)) }

    /// `atRest` waits until nothing moves any more.
    func elements(_ input: Input, atRest: Bool) throws -> String {
        let device = try ready(input)
        let app = try app(input)
        let type = try elementType(input)
        let limit = try input.whole("limit", default: 150, from: 1, to: 1000)
        let holding = try holding(input)?.lowercased()
        let all = try ask(device, app, ["command": "elements", "atRest": atRest])["elements"] as? [[String: Any]] ?? []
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
        return ([head] + lines.prefix(limit)).joined(separator: "\n")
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
        let how = hold.map { "held for \(seconds($0))" } ?? (twice ? "double-tapped" : "tapped")
        if let x, let y { return .text("\(how) at \(jsonText(x)),\(jsonText(y))") }
        if Input.flag(reply["gone"]) == true { return .text("\(how) \(element(reply, "it")) · it is not on the screen any more") }
        if let flipped = Input.flag(reply["flipped"]) {
            guard flipped else { throw Refusal("tapped \(element(reply, "it")), and its value did not change") }
            return .text("\(how) \(element(reply, "it")) · its value is now \(jsonText(reply["now"]))")
        }
        return .text("\(how) \(element(reply, "it"))")
    }

    func waitFor(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        let app = try app(input)
        let target = try sought(input, or: nil)
        let gone = try input.flag("gone", says: "true to wait until no such element is there") ?? false
        let most = try decimal(input, "seconds", from: 0, to: 120) ?? 10
        let reply = try ask(device, app, target.request.merging(["command": "wait", "gone": gone, "seconds": most]) { $1 },
                            about: target, timeout: 90 + most)
        let took = "after \(seconds(((Input.number(reply["took"]) ?? 0) * 10).rounded() / 10))"
        if gone { return .text("gone \(took)") }
        let screen = (reply["screen"] as? [Any])?.compactMap(Input.number)
        return .text("there \(took): \((reply["element"] as? [String: Any]).map { line($0, screen: screen) } ?? "it")")
    }

    func scrollTo(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        let app = try app(input)
        let toward = input.string("toward")
        if input.has("toward"), !sides.contains(toward ?? "") { throw Refusal("toward: one of \(sides.joined(separator: ", "))") }
        let target = try sought(input, or: toward == nil ? "or toward by itself, for that end of the list" : "")
        let most = try decimal(input, "seconds", from: 1, to: 120) ?? 60
        var request = target.request.merging(["command": "scroll", "seconds": most]) { $1 }
        if let toward { request["toward"] = toward }
        if input.has("inside") {
            guard let inside = input.string("inside"), !inside.isEmpty, inside.count <= 1000 else {
                throw Refusal("inside: the label or identifier of an element in the list to scroll")
            }
            request["inside"] = inside
        }
        let reply = try ask(device, app, request, about: target, timeout: 120 + most)
        let drags = reply["drags"] as? Int ?? 0
        let how = drags == 0 ? "without scrolling" : "after \(drags) drag\(drags == 1 ? "" : "s")"
        guard reply["element"] != nil else { return .text("at the end of the list, as far \(toward ?? "") as it goes, \(how)") }
        return .text("in view \(how): \(element(reply, "it"))")
    }

    /// The element that `wait_for` and `scroll_to` look for. It may not be there yet, so its exact
    /// label need not be known: `contains` will do. `or` is what may stand in its place, "" when it does.
    private func sought(_ input: Input, or other: String?) throws -> Target {
        var target = try target(input, byType: true)
        target.contains = try holding(input)
        guard target.isNamed || target.type != nil || other == "" else {
            throw Refusal("which element: label, identifier, contains or type" + (other.map { ", \($0)" } ?? ""))
        }
        return target
    }

    func adjust(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        let app = try app(input)
        let target = try target(input, byType: true)
        guard target.isNamed || target.type != nil else { throw Refusal("which control: label or identifier, or type where it has neither") }
        let to = input.string("to") ?? Input.flag(input.values["to"]).map { $0 ? "on" : "off" } ?? Input.number(input.values["to"]).map { jsonText($0) }
        guard let to, !to.isEmpty, to.count <= 200 else {
            throw Refusal("to: on or off for a switch, a number from 0 to 1 for a slider, a row's text for a picker's wheel")
        }
        let reply = try ask(device, app, target.request.merging(["command": "adjust", "to": to]) { $1 }, about: target,
                            timeout: 120 + (target.wait ?? 0))
        return .text("was \(jsonText(reply["was"])), now \(element(reply, "set"))")
    }

    func pinch(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        let app = try app(input)
        let target = try target(input)
        guard let scale = try decimal(input, "scale", from: 0.1, to: 10), scale != 1 else {
            throw Refusal("scale: a number from 0.1 to 10: above 1 spreads two fingers and zooms in, below 1 zooms out")
        }
        let reply = try ask(device, app, target.request.merging(["command": "pinch", "scale": scale]) { $1 }, about: target,
                            timeout: 90 + (target.wait ?? 0))
        return .text("pinched by \(jsonText(scale)) on \(element(reply, "the screen"))")
    }

    func typeText(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        let app = try app(input)
        let target = try target(input, byType: true)
        guard let text = input.string("text"), !text.isEmpty, text.count <= 5000 else {
            throw Refusal("text: what to type, up to 5000 characters")
        }
        let replace = try input.flag("replace", says: "true to empty the field first") ?? false
        guard !replace || target.isNamed || target.type != nil else {
            throw Refusal("replace: name the field with label or identifier, or with type where it has neither")
        }
        let reply = try ask(device, app, target.request.merging(["command": "type", "text": text, "replace": replace]) { $1 }, about: target,
                            timeout: 120 + (target.wait ?? 0))
        // What was typed is not repeated: it can be a password.
        let into = (replace ? " in place of what was there" : "") + ((reply["element"] as? [String: Any]).map { " into \(line($0))" } ?? "")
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
            guard !input.has("hold"), !input.has("holdFirst") else { throw Refusal("hold and holdFirst go with a drag between two points") }
            let reply = try ask(device, app, target.request.merging(["command": "swipe", "direction": direction]) { $1 }, about: target,
                                timeout: 90 + (target.wait ?? 0))
            return .text("swiped \(direction)" + ((reply["element"] as? [String: Any]).map { " on \(line($0))" } ?? ""))
        }
        let all = points.compactMap { $0 }
        guard !input.has("direction"), all.count == 4, !target.isNamed else { throw Refusal(how) }
        guard all[0] != all[2] || all[1] != all[3] else { throw Refusal("a drag ends somewhere else than it starts") }
        let hold = try decimal(input, "hold", from: 0, to: 30)
        var request: [String: Any] = ["command": "swipe", "from": [all[0], all[1]], "to": [all[2], all[3]]]
        let first = try decimal(input, "holdFirst", from: 0.1, to: 30)
        if let hold { request["hold"] = hold }
        if let first { request["holdFirst"] = first }
        _ = try ask(device, app, request, timeout: 120 + (hold ?? 0) + (first ?? 0))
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

private func seconds(_ number: Any?) -> String { "\(jsonText(number)) second\(Input.number(number) == 1 ? "" : "s")" }

let sides = ["below", "above", "right", "left"]
let buttons = ["home", "action", "camera", "volumeUp", "volumeDown"]
