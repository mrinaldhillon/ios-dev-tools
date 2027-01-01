import DeviceKit
import Foundation
import ImageIO
import Testing
import ToolKit

private func machine() -> Machine {
    Machine([.simulator("Sim", "SIM-1"), .simulator("Off", "SIM-2", on: false), .phone("Phone", "PHONE-1")])
}

// MARK: finding a device

@Test func listShowsSimulatorsThenPhones() {
    #expect(machine().call("list") == """
        Off · simulator · iPhone 17 · iOS 27.3 · shutdown · SIM-2
        Sim · simulator · iPhone 17 · iOS 27.3 · booted · SIM-1
        Phone · phone · iPhone 17 · iOS 27.3 · connected · PHONE-1
        """)
}

@Test func aNameTwoDevicesShareNeedsTheUDID() {
    let machine = Machine([.simulator("Twin", "A"), .simulator("Twin", "B")])
    #expect(machine.call("get", ["device": "Twin"]).hasPrefix("refused: 2 devices in reach are named \"Twin\": pass one's UDID"))
    #expect(machine.call("get", ["device": "B"]).hasPrefix("appearance: light"))
    #expect(machine.call("shutdown", ["device": "Twin"]).hasPrefix("refused: 2 devices are named \"Twin\""))
}

// MARK: settings

@Test func setSaysWhatEachWasAndIsNowOnASimulatorAndOnAPhone() {
    let machine = machine()
    #expect(machine.call("set", ["device": "Sim", "appearance": "dark", "textSize": "accessibility-large",
                                 "increaseContrast": true, "colorFilter": "protanopia", "voiceOver": true]) == """
        appearance: was "light", now "dark"
        textSize: was "large", now "accessibility-large"
        increaseContrast: was false, now true
        colorFilter: was "off", now "on"
        voiceOver: was false, now true
        """)
    #expect(machine["SIM-1"].filter == "protanopia")
    #expect(machine.call("set", ["device": "Sim", "textSize": "small"]) == "textSize: was \"accessibility-large\", now \"small\"")
    #expect(machine.call("set", ["device": "Phone", "reduceMotion": true]) == "reduceMotion: was false, now true")
    #expect(machine["PHONE-1"].switches["reduceMotion"] == true)
}

/// A session can end before it has put a phone's settings back: what they were first is kept, whoever asks for it later.
@Test func whatSettingsWereFirstIsKeptAndPutBackOnRequest() {
    let machine = machine()
    #expect(machine.call("set", ["device": "Phone", "putBack": true]) == "refused: nothing to put back: no setting of Phone was changed by these tools")
    _ = machine.call("set", ["device": "Phone", "textSize": "accessibility-large", "voiceOver": true])
    _ = machine.call("set", ["device": "Phone", "textSize": "small"])
    #expect(machine.call("get", ["device": "Phone"]).contains("textSize: small (before these tools: large)\n"))
    #expect(machine.call("set", ["device": "Phone", "putBack": true, "textSize": "small"]).hasPrefix("refused: putBack goes by itself"))
    #expect(machine.call("set", ["device": "Phone", "putBack": true]) == "textSize: was \"small\", now \"large\"\nvoiceOver: was true, now false")
    #expect(machine["PHONE-1"].textSize == "Large" && !machine["PHONE-1"].voiceOver)
    #expect(!machine.call("get", ["device": "Phone"]).contains("before these tools"))
}

@Test func setNamesEveryWrongValueAndChangesNothing() {
    let machine = machine()
    #expect(machine.call("set", ["device": "Sim", "appearance": "blue", "reduceMotion": 1, "nope": 2, "liquidGlassOpacity": 3]) == """
        refused: appearance: one of light, dark
        liquidGlassOpacity: a number from 0 to 1
        nope: no such setting (appearance, textSize, increaseContrast, reduceMotion, reduceTransparency, showBorders, \
        liquidGlassOpacity, lookAndFeel, colorFilter, colorFilterIntensity, voiceOver, appAccessibility)
        reduceMotion: true or false
        """)
    #expect(machine.call("set", ["device": "Sim"]).hasPrefix("refused: nothing to set"))
    #expect(machine.call("set", ["device": "Sim", "colorFilterIntensity": 0.5]).hasPrefix("refused: colorFilterIntensity: pass it with"))
    #expect(machine["SIM-1"].style == "Light")
}

@Test func aSettingThatDoesNotTakeIsARefusalThatShowsWhatItReads() {
    #expect(machine().call("set", ["device": "Sim", "lookAndFeel": "tinted"])
        == "refused: lookAndFeel: was \"liquid glass\", now \"liquid glass\" — asked for \"tinted\", and it does not read so")
}

// MARK: apps

@Test func anAppIsInstalledLaunchedWithItsArgumentsQuitAndRemoved() throws {
    let machine = machine()
    let app = FileManager.default.temporaryDirectory.appendingPathComponent("Sample-\(UUID().uuidString).app")
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: app) }
    let bundle = "com.example." + app.deletingPathExtension().lastPathComponent

    #expect(machine.call("apps", ["device": "Sim"]) == "no app is installed (system: true lists Apple's)")
    #expect(machine.call("install", ["device": "Sim", "app": app.path]) == "installed \(app.lastPathComponent) · \(bundle)")
    #expect(machine.call("apps", ["device": "Sim"]).hasSuffix("· \(bundle) · 1.0"))

    let launched = machine.call("launch", ["device": "Sim", "bundleId": bundle, "arguments": ["-flag", "--json-output"],
                                           "environment": ["MODE": "test"]])
    #expect(launched == "launched \(bundle) · process 501")
    #expect(machine["SIM-1"].received.arguments == ["-flag", "--json-output"])
    #expect(machine["SIM-1"].received.environment == ["MODE": "test"])
    // A second launch quits the first copy, unless told to keep it.
    #expect(machine.call("launch", ["device": "Sim", "bundleId": bundle, "keepRunning": true]) == "launched \(bundle) · process 501")
    #expect(machine.call("launch", ["device": "Sim", "bundleId": bundle]) == "launched \(bundle) · process 502")

    #expect(machine.call("terminate", ["device": "Sim", "bundleId": bundle]) == "\(bundle) is quit")
    #expect(machine.call("terminate", ["device": "Sim", "bundleId": bundle]) == "refused: \(bundle) is not running on Sim")
    #expect(machine.call("uninstall", ["device": "Sim", "bundleId": bundle]) == "\(bundle) is uninstalled")
    #expect(machine["SIM-1"].installed.isEmpty)
}

// MARK: a phone

@Test func aPhoneTakesAnAppOnlyWhenItsOwnerNamedIt() throws {
    let machine = machine()
    let app = FileManager.default.temporaryDirectory.appendingPathComponent("Owned-\(UUID().uuidString).app")
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: app) }

    #expect(machine.call("install", ["device": "Phone", "app": app.path]).hasPrefix("refused: not on this phone: to install an app"))
    #expect(machine["PHONE-1"].installed.isEmpty)
    #expect(machine.call("install", ["device": "Phone", "app": app.path], phones: ["Phone"]).hasPrefix("installed "))
    let bundle = try #require(machine["PHONE-1"].installed.first)
    #expect(machine.call("uninstall", ["device": "Phone", "bundleId": bundle]).hasPrefix("refused: not on this phone: to uninstall an app"))
    #expect(machine.call("uninstall", ["device": "Phone", "bundleId": bundle], phones: ["PHONE-1"]) == "\(bundle) is uninstalled")
}

@Test func whatOnlyASimulatorHasSaysNotOnAPhone() {
    let machine = machine()
    for (tool, arguments) in [
        ("boot", [:]), ("shutdown", [:]), ("restart", [:]), ("erase", [:]), ("delete", [:]),
        ("status_bar", ["clean": true]),
        ("privacy", ["action": "reset", "service": "all"]),
    ] as [(String, [String: Any])] {
        #expect(machine.call(tool, arguments.merging(["device": "Phone"]) { $1 }).hasPrefix("refused: not on a phone: "), "\(tool)")
    }
    #expect(machine.units.count == 3)
}

// MARK: a simulator's power and life

@Test func aDeviceAnotherSessionUsesIsNamedWithThatSessionsFolder() throws {
    let machine = machine()
    let sessions = machine.home + "/state/sessions"
    try FileManager.default.createDirectory(atPath: sessions, withIntermediateDirectories: true)
    let file = sessions + "/SIM-1.user-1"
    try Data("/Users/someone/Developer/other".utf8).write(to: URL(fileURLWithPath: file))
    let held = open(file, O_RDWR)
    flock(held, LOCK_EX)
    #expect(machine.call("list").contains("SIM-1 · also used by a session in /Users/someone/Developer/other"))
    #expect(machine.call("shutdown", ["device": "Sim"]) == "Sim is shut down. A session in /Users/someone/Developer/other was using it too")
    close(held)  // as when that session ends, however it ends
    #expect(!machine.call("list").contains("also used"))
}

@Test func eraseAndDeleteTakeOnlyASimulatorThatIsShutDown() {
    let machine = machine()
    machine["SIM-1"].installed = ["com.example.app"]
    #expect(machine.call("erase", ["device": "Sim"]) == "refused: Sim is booted: shut it down first, then erase it. It cannot be undone.")
    #expect(machine.call("delete", ["device": "Sim"]).hasPrefix("refused: Sim is booted"))
    #expect(machine["SIM-1"].installed == ["com.example.app"])
    #expect(machine.call("erase", ["device": "Off"]) == "Off · SIM-2 is erased: it is as new, and shut down")
    #expect(machine["SIM-2"].erased)
    #expect(machine.call("delete", ["device": "Off"]) == "Off · SIM-2 is deleted")
    #expect(machine.units.map(\.udid) == ["SIM-1", "PHONE-1"])
}

// MARK: the screen and the rest

/// Claude Code gives a server only the settings that the manifest hands to it, and says nothing of the others.
@Test func everySettingOfThePluginReachesItsServer() throws {
    let manifest = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../plugins/device/.claude-plugin/plugin.json")
    let plugin = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
    let server = try #require((plugin["mcpServers"] as? [String: Any])?["device"] as? [String: Any])
    let given = server["env"] as? [String: String] ?? [:]
    for setting in try #require(plugin["userConfig"] as? [String: Any]).keys.sorted() {
        #expect(given["CLAUDE_PLUGIN_OPTION_" + setting.uppercased()] == "${user_config.\(setting)}")
    }
}
