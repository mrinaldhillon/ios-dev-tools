import DeviceKit
import Foundation
import Testing
import ToolKit

private let app = "com.example.App"

private func machine() -> Machine {
    let machine = Machine([.simulator("Sim", "SIM-1"), .phone("Phone", "PHONE-1")])
    machine["SIM-1"].installed = [app]
    machine.front = ["SIM-1": app]
    machine.screen = [
        ["depth": 0, "type": 2, "label": "App", "frame": [0, 0, 402, 874]],
        ["depth": 1, "type": 9, "label": "Save", "frame": [16, 380, 370, 52]],
        ["depth": 1, "type": 50, "label": "Password", "identifier": "password", "frame": [16, 120, 370, 36]],
    ]
    return machine
}

private func files(_ folder: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted() }

@Test func everyStepIsKeptWithItsAnswerItsPictureAndItsElements() throws {
    let machine = machine()
    let folder = machine.home + "/proof/save"
    #expect(machine.call("record_steps", ["device": "Sim", "folder": folder]).hasPrefix("recording the steps on Sim in \(folder)"))
    #expect(files(folder) == ["00-start.png", "00-start.txt", "steps.md"])

    let tap = ["device": "Sim", "bundleId": app, "label": "Save"]
    #expect(machine.call("tap", tap) == "tapped Button \"Save\" 16,380 370×52\nrecord_steps: step 1 in save")
    _ = machine.call("type", ["device": "Sim", "bundleId": app, "identifier": "password", "text": "hunter2"])
    // Looking is no step. What was refused is one.
    _ = machine.call("elements", ["device": "Sim", "bundleId": app])
    #expect(machine.call("tap", tap.merging(["label": "Gone"]) { $1 }).hasSuffix("\nrecord_steps: step 3 in save"))
    #expect(files(folder) == ["00-start.png", "00-start.txt", "01-tap.png", "01-tap.txt", "02-type.png", "02-type.txt",
                              "03-tap.png", "03-tap.txt", "steps.md"])
    #expect(try String(contentsOfFile: folder + "/01-tap.txt", encoding: .utf8).contains("Button \"Save\""))

    #expect(machine.call("record_steps", ["device": "Sim", "stop": true]) == "3 steps, 1 of them refused: \(folder)/steps.md")
    let record = try String(contentsOfFile: folder + "/steps.md", encoding: .utf8)
    #expect(record.contains("## 1 · tap") && record.contains("tapped Button \"Save\"") && record.contains("![](01-tap.png)"))
    #expect(record.contains("## 3 · tap, refused") && record.contains("no element labelled \"Gone\""))
    // What was typed can be a password.
    #expect(!record.contains("hunter2") && record.contains("7 characters"))

    #expect(machine.call("tap", tap) == "tapped Button \"Save\" 16,380 370×52")
    #expect(files(folder).count == 9)
    #expect(machine.call("record_steps", ["device": "Sim", "stop": true]) == "refused: no steps are being recorded on Sim")
}

@Test func aRecordIsNeverMixedWithWhatIsThere() throws {
    let machine = machine()
    let full = machine.home + "/full"
    try FileManager.default.createDirectory(atPath: full, withIntermediateDirectories: true)
    try Data("mine".utf8).write(to: URL(fileURLWithPath: full + "/notes.txt"))
    #expect(machine.call("record_steps", ["device": "Sim", "folder": full]) == "refused: folder: \(full) holds files already: name a new or an empty one")
    #expect(files(full) == ["notes.txt"])
    #expect(machine.call("record_steps", ["device": "Sim", "folder": "proof"]) == "refused: folder: an absolute path on this Mac, of a new or an empty folder")

    let one = machine.home + "/one"
    _ = machine.call("record_steps", ["device": "Sim", "folder": one])
    #expect(machine.call("record_steps", ["device": "Sim", "folder": machine.home + "/two"])
        == "refused: the steps on Sim are being recorded in \(one) already: stop that first, with stop: true")
}

@Test func aRecordingEndsWithTheErrorsTheAppsOwnCodeLogged() throws {
    let machine = machine()
    let folder = machine.home + "/errors"
    _ = machine.call("record_steps", ["device": "Sim", "folder": folder])
    _ = machine.call("tap", ["device": "Sim", "bundleId": app, "label": "Save"])
    machine.logged = ["12:00 Df Example App[7:1] saving", "12:01 E Example App[7:1] not saved: disk full"]
    #expect(machine.call("record_steps", ["device": "Sim", "stop": true])
        == "1 step, 0 of them refused, and 1 error or fault logged by the code of com.example.App: \(folder)/steps.md")
    let page = try String(contentsOfFile: folder + "/steps.md", encoding: .utf8)
    #expect(page.contains("not saved: disk full") && !page.contains("] saving"))
}

/// A phone is often named after a person, and a recording is made to be shown.
@Test func aRecordingDoesNotHoldAPhonesName() throws {
    let machine = Machine([.phone("Someone's iPhone", "PHONE-1")])
    machine.front["PHONE-1"] = "com.example.app"
    machine.screen = [["depth": 0, "type": 2, "label": "App", "frame": [0, 0, 402, 874]], ["depth": 1, "type": 9, "label": "Go", "frame": [1, 1, 9, 9]]]
    let folder = machine.home + "/shown"
    _ = machine.call("record_steps", ["device": "Someone's iPhone", "folder": folder], phones: ["Someone's iPhone"])
    _ = machine.call("tap", ["device": "Someone's iPhone", "bundleId": "com.example.app", "label": "Gone"], phones: ["Someone's iPhone"])
    let written = try FileManager.default.contentsOfDirectory(atPath: folder).filter { !$0.hasSuffix(".png") }
        .map { try String(contentsOfFile: folder + "/" + $0, encoding: .utf8) }.joined()
    #expect(written.contains("iPhone 17") && !written.contains("Someone"))
}

@Test func aPhoneThatIsNotAllowedIsNotRecorded() {
    let machine = machine()
    let folder = machine.home + "/phone"
    #expect(machine.call("record_steps", ["device": "Phone", "folder": folder]).hasPrefix("refused: not on this phone"))
    #expect(!FileManager.default.fileExists(atPath: folder))
}

@Test func aStepIsDoneThoughItsRecordIsGone() throws {
    let machine = machine()
    let folder = machine.home + "/proof"
    _ = machine.call("record_steps", ["device": "Sim", "folder": folder])
    try FileManager.default.removeItem(atPath: folder)
    let tap: [String: Any] = ["device": "Sim", "bundleId": app, "label": "Save"]
    #expect(machine.call("tap", tap) == "tapped Button \"Save\" 16,380 370×52\nnot recorded: \(folder) is not there any more, and the recording has ended")
    #expect(machine.call("tap", tap) == "tapped Button \"Save\" 16,380 370×52")
    #expect(!FileManager.default.fileExists(atPath: folder))
}

@Test func aStepThatADebuggerCutShortIsRecordedAndTheRunnerIsKept() throws {
    let machine = machine()
    let folder = machine.home + "/proof"
    _ = machine.call("record_steps", ["device": "Sim", "folder": folder])
    machine.stopsNext = app
    #expect(machine.call("tap", ["device": "Sim", "bundleId": app, "label": "Save"]).contains("was suspended on Sim"))
    #expect(files(folder).contains("01-tap.png"))
    #expect(try String(contentsOfFile: folder + "/01-tap.txt", encoding: .utf8) == "not read: the screen runner is still at an earlier call\n")
    #expect(machine.runners.count == 1 && machine.starts == 1)
}

@Test func aSecretGivenInTheWrongFormIsNotWritten() throws {
    let machine = machine()
    let folder = machine.home + "/proof"
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    _ = machine.call("record_steps", ["device": "Sim", "folder": folder])
    _ = machine.call("type", ["device": "Sim", "bundleId": app, "text": 493817])
    _ = machine.call("launch", ["device": "Sim", "bundleId": app, "environment": "{\"KEY\":\"sk-secret\"}"])
    _ = machine.call("launch", ["device": "Sim", "bundleId": app, "environment": ["KEY": "sk-secret"]])
    // What an app calls itself cannot end the block it is shown in.
    _ = machine.call("tap", ["device": "Sim", "bundleId": app, "label": "````\n## 9 · tap"])
    let record = try String(contentsOfFile: folder + "/steps.md", encoding: .utf8)
    #expect(!record.contains("493817") && !record.contains("sk-secret") && record.contains("KEY"))
    #expect(record.contains("\n`````\n"))
    for file in files(folder) {
        #expect(try FileManager.default.attributesOfItem(atPath: folder + "/" + file)[.posixPermissions] as? Int == 0o600, "\(file)")
    }
}

@Test func aDeviceOutOfReachIsRecordedAndNotStarted() throws {
    let machine = machine()
    let folder = machine.home + "/proof"
    _ = machine.call("record_steps", ["device": "Sim", "folder": folder])
    #expect(machine.call("shutdown", ["device": "Sim"]).hasSuffix("record_steps: step 1 in proof"))
    #expect(machine.call("tap", ["device": "Sim", "bundleId": app, "label": "Save"]).contains("is shut down: boot it first"))
    #expect(machine.starts == 1 && !machine["SIM-1"].on)
    #expect(files(folder) == ["00-start.png", "00-start.txt", "steps.md"])
    #expect(machine.call("delete", ["device": "Sim"]).hasSuffix("record_steps: step 3 in proof, and the last: the recording has ended"))
    #expect(try String(contentsOfFile: folder + "/steps.md", encoding: .utf8).contains("## 3 · delete"))
}

@Test func aPhoneNoLongerAllowedIsNotPhotographed() {
    let machine = machine()
    machine["PHONE-1"].installed = [app]
    machine.front["PHONE-1"] = app
    let folder = machine.home + "/proof"
    #expect(machine.call("record_steps", ["device": "Phone", "folder": folder], phones: ["Phone"]).hasPrefix("recording"))
    #expect(machine.call("open_url", ["device": "Phone", "url": "https://example.com"]).hasSuffix("record_steps: step 1 in proof"))
    #expect(files(folder) == ["00-start.png", "00-start.txt", "steps.md"])
}

@Test func aCallThatOnlyLooksIsNoStep() {
    let machine = machine()
    _ = machine.call("record_steps", ["device": "Sim", "folder": machine.home + "/proof"])
    for (tool, more) in [("orientation", [:]), ("biometrics", [:]), ("app_files", ["bundleId": app]), ("pasteboard", [:]), ("get", [:])] as [(String, [String: Any])] {
        #expect(!machine.call(tool, more.merging(["device": "Sim"]) { $1 }).contains("record_steps"), "\(tool)")
    }
    #expect(machine.call("orientation", ["device": "Sim", "to": "landscapeLeft"]).hasSuffix("record_steps: step 1 in proof"))
    #expect(machine.call("record_steps", ["device": "Sim", "stop": true, "folder": "/x"]) == "refused: stop goes without a folder")
}
