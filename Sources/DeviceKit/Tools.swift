import Foundation
import ToolKit

private func schema(_ properties: [String: Any], required: [String] = []) -> [String: Any] {
    ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
}

private func text(_ description: String) -> [String: Any] { ["type": "string", "description": description] }
private func flag(_ description: String) -> [String: Any] { ["type": "boolean", "description": description] }

/// The device plugin's tools. The command line and the MCP server both call these.
public func deviceTools(run: @escaping Runner, phones: [String] = [], pasteboard: Bool = false, automation: Automation = .system()) -> [Tool] {
    let host = Host(run: run, phones: phones, pasteboard: pasteboard, automation: automation)
    let ready = ["device": text("a booted simulator's or a connected phone's exact name, or its UDID")]
    let simulator = ["device": text("a simulator's exact name, or its UDID")]
    let bundle = ["bundleId": text("the app's bundle identifier, as apps lists it")]
    let onScreen: [String: Any] = ready.merging(["bundleId": text("the app in front. Left out: the Home Screen, which also holds iOS's own alerts")]) { $1 }
    let element: [String: Any] = [
        "label": text("its exact label, as elements prints it"),
        "identifier": text("its exact id=, as elements prints it"),
        "type": text("only this type: Button, TextField…"),
        "index": ["type": "integer", "minimum": 1, "description": "which of several matches, from 1"],
        "wait": ["type": "number", "minimum": 0, "maximum": 30, "description": "seconds to wait for it; default 3"],
    ]
    let sought = element.filter { $0.key != "wait" && $0.key != "index" }
        .merging(["contains": text("text that its label, identifier or value holds, in any case")]) { $1 }
    let point: [String: Any] = ["type": "number", "minimum": 0]
    var settable: [String: Any] = ready
    for setting in settings { settable[setting.name] = setting.rule.schema }

    func tool(_ name: String, _ description: String, _ properties: [String: Any] = [:], _ required: [String] = [], reads: Bool = false,
              kept: Kept? = nil, looksWithout changes: [String] = [], _ call: @escaping (Input) throws -> ToolAnswer) -> Tool {
        Tool(name: name, description: description, inputSchema: schema(properties, required: required),
             primary: properties["device"] == nil ? nil : "device", readOnly: reads) {
            let input = Input($0)
            let looks = reads || properties["device"] == nil || (!changes.isEmpty && !changes.contains(where: input.has))
            return try host.recorded(name, input, looks ? .nothing : kept ?? .screen, call)
        }
    }

    return [
        tool("list", "The simulators and paired phones on this Mac: name, kind, model, iOS, state and UDID.", reads: true) { _ in
            .text(describe(try host.devices()))
        },
        tool("get", "Every look and accessibility setting of a device, as it reads now.", ready, ["device"], reads: true, host.get),
        tool("set", "Set one or more settings of a device. Answers with what each was and what it reads now. "
            + "Nothing is put back later.", settable, ["device"], host.set),
        tool("screenshot", "The device's screen now, as an image.", ready, ["device"], reads: true, host.screenshot),
        tool("orientation", "Which way up the device is; with `to`, turn it.",
             ready.merging(["to": ["enum": orientations]]) { $1 }, ["device"], looksWithout: ["to"], host.orientation),
        tool("apps", "The apps installed on a device: name, bundle identifier, version.",
             ready.merging(["system": flag("also Apple's own apps")]) { $1 }, ["device"], reads: true, host.apps),
        tool("install", "Install an app bundle from this Mac: a simulator build on a simulator, a signed device build "
            + "on a phone. A phone must be allowed in the plugin's `phones` setting.",
             ready.merging(["app": text("the absolute path of the .app bundle on this Mac")]) { $1 }, ["device", "app"], host.install),
        tool("uninstall", "Remove an app and its data. A phone must be allowed in the plugin's `phones` setting.",
             ready.merging(bundle) { $1 }, ["device", "bundleId"], host.uninstall),
        tool("launch", "Start an installed app. Answers with its process id. A copy already running is quit first.",
             ready.merging(bundle) { $1 }.merging([
                "arguments": ["type": "array", "items": ["type": "string"], "description": "launch arguments, in order"],
                "environment": ["type": "object", "additionalProperties": ["type": "string"],
                                "description": "environment variables for the app"],
                "keepRunning": flag("leave a running copy as it is and bring it forward"),
                "console": ["type": "integer", "minimum": 5, "maximum": 120,
                            "description": "answer after this many seconds with what the app printed and logged; the app runs on"],
             ]) { $1 }, ["device", "bundleId"], host.launch),
        tool("terminate", "Quit a running app.", ready.merging(bundle) { $1 }, ["device", "bundleId"], host.terminate),
        tool("open_url", "Open a URL on a device: a web page, or an app's deep link.",
             ready.merging(["url": text("with its scheme: https://… or myapp://…")]) { $1 }, ["device", "url"], host.openURL),
        tool("status_bar", "Simulator only. A clean status bar for pictures (9:41, full battery, full signal), or the real one back.",
             ready.merging(["clean": flag("true for the clean one, false for the real one")]) { $1 }, ["device", "clean"], host.statusBar),
        tool("location", "Set where the device says it is, or clear it.",
             ready.merging([
                "latitude": ["type": "number", "minimum": -90, "maximum": 90],
                "longitude": ["type": "number", "minimum": -180, "maximum": 180],
                "clear": flag("true, with no coordinates: back to none"),
             ]) { $1 }, ["device"], host.location),
        tool("privacy", "Simulator only. Grant, revoke or reset a permission, so that no prompt appears. It can quit the app.",
             ready.merging([
                "action": ["enum": ["grant", "revoke", "reset"]], "service": ["enum": privacyServices],
                "bundleId": text("the app; grant and revoke need it"),
             ]) { $1 }, ["device", "action", "service"], host.privacy),
        tool("log", "The last lines one process logged, oldest first. On a phone this fetches a system diagnosis: about two "
            + "minutes, and the phone must be allowed in the `phones` setting; `launch` with `console` is the quick way to an app's own lines.",
             ready.merging([
                "process": text("the process's name: the app's executable, or SpringBoard"),
                "minutes": ["type": "integer", "minimum": 1, "maximum": 60, "description": "how far back; default 5"],
                "contains": text("only lines holding this text, in any case"),
                "lines": ["type": "integer", "minimum": 1, "maximum": 500, "description": "how many, the newest; default 100"],
             ]) { $1 }, ["device", "process"], reads: true, host.log),
        tool("elements", "The elements on an app's screen, one a line: type, label, identifier, value, frame and state. "
            + "The app must be in front: launch it first.",
             onScreen.merging([
                "type": text("only this type: Button, TextField…"),
                "contains": text("only elements whose label, identifier or value holds this, in any case"),
                "limit": ["type": "integer", "minimum": 1, "maximum": 1000, "description": "how many lines; default 150"],
             ]) { $1 }, ["device"], kept: .nothing, host.elements),
        tool("tap", "Tap an element named by its label or identifier, or a point (x and y, in points as elements prints frames).",
             onScreen.merging(element) { $1 }.merging([
                "x": point, "y": point,
                "hold": ["type": "number", "minimum": 0.1, "maximum": 30, "description": "seconds, for a long press"],
                "double": flag("tap twice"),
             ]) { $1 }, ["device"], host.tap),
        tool("scroll_to", "Bring an element into view, also one that `elements` does not list yet: searches the screen's list to its "
            + "end and back. With `toward` and no element, goes to that end of the list.",
             onScreen.merging(sought) { $1 }.merging([
                "toward": ["enum": sides, "description": "search only this way, which is faster when you know it; default: the nearer end first, then the other"],
                "inside": text("the label or id= of anything in the list to scroll; needed for one that moves sideways or is inside another"),
                "seconds": ["type": "number", "minimum": 1, "maximum": 120, "description": "give up after; default 60"],
             ]) { $1 }, ["device"], host.scrollTo),
        tool("wait_for", "Wait until an element is on the screen, or with `gone` until it is not.",
             onScreen.merging(sought) { $1 }.merging([
                "gone": flag("wait until no such element is there"),
                "seconds": ["type": "number", "minimum": 0, "maximum": 120, "description": "give up after; default 10"],
             ]) { $1 }, ["device"], host.waitFor),
        tool("adjust", "Set a switch, a slider or a picker's wheel, and read it back.",
             onScreen.merging(element) { $1 }.merging([
                "to": ["type": ["string", "number", "boolean"], "description": "on or off for a switch, 0 to 1 for a slider, a row's text for a wheel"],
             ]) { $1 }, ["device", "to"], host.adjust),
        tool("pinch", "Zoom with two fingers, on the screen or on a named element.",
             onScreen.merging(element) { $1 }.merging([
                "scale": ["type": "number", "minimum": 0.1, "maximum": 10, "description": "above 1 zooms in, below 1 out"],
             ]) { $1 }, ["device", "scale"], host.pinch),
        tool("type", "Type text into the field that has the keyboard, or into a field named by label or identifier, which is "
            + "tapped first. A line break in the text presses Return.",
             onScreen.merging(element) { $1 }.merging([
                "text": text("what to type"), "replace": flag("empty the field first"),
             ]) { $1 }, ["device", "text"], host.typeText),
        tool("swipe", "Flick the app's screen, or a named element, one way (`direction`); or drag slowly between two points, "
            + "which scrolls a list without letting it slide on.",
             onScreen.merging(element) { $1 }.merging([
                "direction": ["enum": ["up", "down", "left", "right"], "description": "the way the finger moves: up shows what is below"],
                "fromX": point, "fromY": point, "toX": point, "toY": point,
                "holdFirst": ["type": "number", "minimum": 0.1, "maximum": 30, "description": "seconds to hold before a drag, to pick something up: 1 lifts a row"],
                "hold": ["type": "number", "minimum": 0, "maximum": 30, "description": "seconds to hold at the end of a drag"],
             ]) { $1 }, ["device"], host.swipe),
        tool("press", "Press a hardware button. A simulator has no volume buttons.",
             ready.merging(["button": ["enum": buttons]]) { $1 }, ["device", "button"], host.press),
        tool("send_push", "Simulator only. Send an app a push notification, as its server would.",
             ready.merging(bundle) { $1 }.merging([
                "title": text("its title"), "body": text("its text"),
                "payload": ["type": "object", "description": "instead of both: the whole notification, with its aps object"],
             ]) { $1 }, ["device", "bundleId"], host.sendPush),
        tool("add_media", "Simulator only. Add pictures, videos or contacts from this Mac to its library.",
             ready.merging([
                "files": ["type": "array", "items": ["type": "string"], "description": "absolute paths; contacts as .vcf"],
             ]) { $1 }, ["device", "files"], host.addMedia),
        tool("pasteboard", "The text on the device's pasteboard; with `text`, put that there. Off until the user allows it in the plugin's `pasteboard` "
            + "setting, since a simulator can share this Mac's own; a phone must be in `phones` too.",
             ready.merging(["text": text("what to put there")]) { $1 }, ["device"], looksWithout: ["text"], host.pasteboard),
        tool("biometrics", "Simulator only. Whether Face ID or Touch ID is enrolled; change that, or answer an app that is asking for it.",
             ready.merging([
                "enrolled": flag("whether a face or finger is set up"),
                "answer": ["enum": ["match", "fail"], "description": "answer the app's question"],
             ]) { $1 }, ["device"], looksWithout: ["enrolled", "answer"], host.biometrics),
        tool("app_files", "The files in an app's data folder. With `path` and `copyTo`, copy a file or a folder to this Mac; with `copyFrom`, put a file "
            + "there. A phone must be allowed in the `phones` setting, and the app built for development.",
             ready.merging(bundle) { $1 }.merging([
                "path": text("in the app's folder: Documents, or Documents/store.sqlite"),
                "copyTo": text("absolute path on this Mac for the copy; nothing there is replaced"),
                "copyFrom": text("absolute path of the file on this Mac; the app's own at `path` is replaced"),
             ]) { $1 }, ["device", "bundleId"], looksWithout: ["copyTo", "copyFrom"], host.appFiles),
        tool("stop_runner", "Stop the test runner that the screen tools work through. It stops by itself "
            + "after ten minutes without a call.",
             ready.merging(["remove": flag("also uninstall the runner's app")]) { $1 }, ["device"], kept: .answer, host.stopRunner),
        tool("record_steps", "Keep proof of what is done on a device, for whoever was not there: from now on every step is saved in a folder, "
            + "with its answer, a picture and the screen's elements, refused steps too. `stop` ends it.",
             ready.merging([
                "folder": text("absolute path on this Mac of a new or an empty folder; its page is steps.md"),
                "stop": flag("true, with no folder: end the recording"),
             ]) { $1 }, ["device"], kept: .nothing, host.recordSteps),
        tool("boot", "Start a simulator and wait until it is ready.", simulator, ["device"], kept: .answer) { try host.power("boot", $0) },
        tool("shutdown", "Shut a simulator down. Whoever else is using it loses it.", simulator, ["device"], kept: .answer) {
            try host.power("shutdown", $0)
        },
        tool("restart", "Shut a simulator down and start it again, for one that is stuck.", simulator, ["device"], kept: .answer) {
            try host.power("restart", $0)
        },
        tool("models", "The iOS versions installed, and the models each can simulate: what create takes.", reads: true) { _ in
            try host.models()
        },
        tool("create", "Make a new simulator, shut down. Answers with its UDID.", [
            "name": text("a name no other device has"),
            "model": text("a model's exact name, as models lists it: iPhone 17"),
            "os": text("an installed version, as models lists it: iOS 27.3. Default: the newest iOS"),
        ], ["name", "model"], host.create),
        tool("erase", "Put a shut-down simulator back to factory state: every app and all data on it are removed. "
            + "Cannot be undone.", simulator, ["device"], kept: .answer) { try host.gone("erase", $0) },
        tool("delete", "Remove a shut-down simulator for good, with everything on it. Cannot be undone.",
             simulator, ["device"], kept: .answer) { try host.gone("delete", $0) },
    ]
}

public let deviceInstructions =
    "These tools work on iOS simulators and paired phones. `list` names them: pass a device exactly as it lists it. "
    + "`get` and `set` read and change look and accessibility settings; nothing is put back, so `get` first and set "
    + "it back after. `screenshot` shows whether the screen followed. `apps`, `install`, `launch`, `terminate` and "
    + "`uninstall` work with apps. `elements` reads an app's screen, and `tap`, `type`, `swipe`, `scroll_to`, `wait_for`, `adjust`, `pinch` and "
    + "`press` drive it: `launch` the app first, read `elements`, then name an element as it is printed. They work through a test runner "
    + "that the first call builds and starts on the device, in up to a minute; later calls take a second or two. On a "
    + "phone they need the phone unlocked and allowed in the `phones` setting. On a simulator only: `boot`, `shutdown`, "
    + "`restart`, `create`, `erase`, `delete`, `privacy`, `status_bar`, `send_push`, `add_media` and `biometrics`; `erase` and `delete` cannot be undone. A tool "
    + "a phone cannot do says \"not on a phone\": do not try it again there. To show the user or a reviewer that a change works in the running "
    + "app, call `record_steps` before the first step: it keeps every step with its picture."
