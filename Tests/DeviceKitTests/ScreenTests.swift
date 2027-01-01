import DeviceKit
import Foundation
import Testing
import ToolKit

private let settings = "com.apple.Preferences"

/// A screen of Settings, as the runner reports one: a title, a row with its inner text, a field,
/// a row below the screen's edge, and a keyboard.
nonisolated(unsafe) private let rows: [[String: Any]] = [
    ["depth": 0, "type": 2, "label": "Settings", "frame": [0, 0, 402, 874]],
    ["depth": 1, "type": 1, "frame": [0, 0, 402, 874]],
    ["depth": 2, "type": 21, "identifier": "Settings", "frame": [0, 62, 402, 106]],
    ["depth": 2, "type": 9, "label": "General", "identifier": "com.apple.settings.general", "frame": [16, 380.3, 370, 52]],
    ["depth": 3, "type": 48, "label": "General", "frame": [34, 392.3, 101.3, 28]],
    ["depth": 2, "type": 45, "label": "Search", "placeholder": "Search", "value": "wifi", "frame": [16, 120, 370, 36], "focused": true],
    ["depth": 2, "type": 40, "label": "Airplane Mode", "value": "0", "frame": [16, 440, 370, 52], "disabled": true],
    ["depth": 2, "type": 9, "label": "Screen Time", "frame": [16, 883.3, 370, 52]],
    ["depth": 1, "type": 19, "frame": [0, 538, 402, 336]],
    ["depth": 2, "type": 20, "label": "q", "frame": [4, 550, 36, 44]],
    ["depth": 2, "type": 20, "label": "w", "frame": [44, 550, 36, 44]],
]

private func machine() -> Machine {
    let machine = Machine([.simulator("Sim", "SIM-1"), .phone("Phone", "PHONE-1")])
    machine["SIM-1"].installed = [settings]
    machine["PHONE-1"].installed = [settings]
    machine.front = ["SIM-1": settings, "PHONE-1": settings]
    machine.screen = rows
    return machine
}

@Test func elementsListsWhatHasANameOnceAndLeavesTheKeyboardsKeysOut() {
    #expect(machine().call("elements", ["device": "Sim", "bundleId": settings]) == """
        com.apple.Preferences "Settings" on Sim: 6 elements with a name, of 11. Frames are x,y width×height in points; the screen is 402×874.
        NavigationBar id="Settings" 0,62 402×106
        Button "General" id="com.apple.settings.general" 16,380 370×52
        SearchField "Search" value="wifi" placeholder="Search" 16,120 370×36 focused
        Switch "Airplane Mode" value="0" 16,440 370×52 disabled
        Button "Screen Time" 16,883 370×52 below the screen
        Keyboard 0,538 402×336 (its keys are left out)
        """)
}

@Test func theFirstCallBuildsAndStartsTheRunnerAndLaterCallsUseTheSameOne() throws {
    let machine = machine()
    _ = machine.call("elements", ["device": "Sim", "bundleId": settings])
    #expect(machine.call("tap", ["device": "Sim", "bundleId": settings, "label": "General", "type": "Button"])
        == "tapped Button \"General\" id=\"com.apple.settings.general\" 16,380 370×52")
    #expect(machine.starts == 1)
    #expect(machine.builds.count == 1)
    #expect(machine.did == ["tap General"])
    // The runner listens on this Mac alone, behind a token only this user's files hold, and films nothing.
    #expect(machine.runners.first?.address == "::1")
    #expect(machine.runners.first?.token.count == 32)
    let session = machine.home + "/state/sessions/SIM-1.json"
    #expect(try FileManager.default.attributesOfItem(atPath: session)[.posixPermissions] as? Int == 0o600)
    // xcodebuild's log, which would hold what is typed, is kept only for a start that fails, and
    // what its result bundle held by then has no name any more.
    #expect(!FileManager.default.fileExists(atPath: machine.home + "/state/sessions/SIM-1.log"))
    #expect(!FileManager.default.fileExists(atPath: machine.home + "/state/sessions/SIM-1.xcresult/Staging/Session.log"))
    let target = ((machine.testRun["TestConfigurations"] as? [[String: Any]])?.first?["TestTargets"] as? [[String: Any]])?.first
    #expect(target?["SystemAttachmentLifetime"] as? String == "keepNever")
    #expect(target?["UserAttachmentLifetime"] as? String == "keepNever")
    // With the install root Xcode writes there, a phone refuses the runner: "Root install style is not supported".
    #expect(target?["DSTROOTPath"] == nil)
    #expect(target?["TestHostBundleIdentifier"] as? String == "dev.iosdevtools.screen.xctrunner")
}

@Test func aHomePressThatLeavesTheAppInFrontIsNotReportedAsDone() {
    let machine = machine()
    machine.homeDoesNothing = true
    #expect(machine.call("press", ["device": "Sim", "button": "home"])
        == "refused: Home was pressed on Sim, but \(settings) is still in front: take a screenshot to see why, or press it again")
}

@Test func aSessionWhoseRunnerHasEndedIsNotTrustedWhateverAnswersOnItsPort() {
    let machine = machine()
    _ = machine.call("press", ["device": "Sim", "button": "home"])
    // The runner's process has ended, and something else answers on its port.
    machine.alive = []
    #expect(machine.call("type", ["device": "Sim", "bundleId": settings, "text": "secret"]) == "typed 6 characters")
    #expect(machine.starts == 2)
    // The other one was sent nothing: it is still there, and was not asked to end.
    #expect(machine.runners.count == 2)
}

@Test func aRunnerBuiltFromOlderSourceIsReplaced() throws {
    let machine = machine()
    _ = machine.call("press", ["device": "Sim", "button": "home"])
    try Data("a newer runner".utf8).write(to: URL(fileURLWithPath: machine.home + "/source/Runner/Runner.swift"))
    #expect(machine.call("press", ["device": "Sim", "button": "home"]) == "pressed home")
    #expect(machine.starts == 2)
    #expect(machine.runners.count == 1)
}

@Test func aLabelSeveralElementsShareIsRefusedWithEachOfThem() {
    let machine = machine()
    #expect(machine.call("tap", ["device": "Sim", "bundleId": settings, "label": "General"]) == """
        refused: 2 elements on the screen of com.apple.Preferences are labelled "General": pass type, or index from 1 in this order
        Button "General" id="com.apple.settings.general" 16,380 370×52
        StaticText "General" 34,392 101×28
        """)
    #expect(machine.call("tap", ["device": "Sim", "bundleId": settings, "label": "General", "index": 2])
        == "tapped StaticText \"General\" 34,392 101×28")
    #expect(machine.call("tap", ["device": "Sim", "bundleId": settings, "label": "Nothing"])
        == "refused: no element labelled \"Nothing\" is on the screen of com.apple.Preferences (the elements tool lists what is)")
    #expect(machine.did == ["tap General"])
    #expect(machine.call("adjust", ["device": "Sim", "bundleId": settings, "type": "Button", "to": "on"])
        .hasPrefix("refused: 2 Button elements are on the screen of com.apple.Preferences: pass index from 1 in this order"))
}

@Test func tapTakesAPointAHoldOrADoubleTapAndRefusesAHalfNamedTarget() {
    let machine = machine()
    #expect(machine.call("tap", ["device": "Sim", "bundleId": settings, "x": 40, "y": 80.5]) == "tapped at 40,80.5")
    #expect(machine.call("tap", ["device": "Sim", "bundleId": settings, "identifier": "Settings", "hold": 1.5])
        == "held for 1.5 seconds NavigationBar id=\"Settings\" 0,62 402×106")
    #expect(machine.call("tap", ["device": "Sim", "bundleId": settings, "x": 40])
        .hasPrefix("refused: what to tap: label or identifier, or x and y"))
    #expect(machine.call("tap", ["device": "Sim", "bundleId": settings, "label": "General", "x": 4, "y": 4])
        .hasPrefix("refused: what to tap: label or identifier, or x and y"))
    // What narrows a named element says nothing about a point.
    #expect(machine.call("tap", ["device": "Sim", "bundleId": settings, "x": 40, "y": 80, "type": "Button"])
        == "refused: type, index and wait go with a label or an identifier")
    #expect(machine.did == ["tap at 40,80.5", "hold Settings"])
}

@Test func aStepThatCrashesTheAppSaysWhereInTheCode() throws {
    let machine = machine()
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSS Z"
    let (now, earlier) = (Date(timeIntervalSinceNow: 2), Date(timeIntervalSinceNow: -300))  // the crash comes after the step began
    func report(_ device: String, _ time: Date) -> [String: Any] {
        ["procPath": "/Devices/\(device)/data/App.app/App", "captureTime": format.string(from: time),
         "exception": ["type": "EXC_BREAKPOINT", "signal": "SIGTRAP"], "faultingThread": 0,
         "threads": [["frames": [["symbol": "_assertionFailure(_:_:file:line:flags:)", "imageIndex": 0],
                                 ["symbol": "closure #1 in Traps.body.getter", "sourceFile": "Traps.swift", "sourceLine": 41, "imageIndex": 1]]]]]
    }
    let clock = format.string(from: now).split(separator: " ")[1].prefix(8)
    machine.crashesNext = report("SIM-1", now)
    #expect(machine.call("tap", ["device": "Sim", "bundleId": settings, "label": "General", "index": 1]).hasSuffix(
        " · com.apple.Preferences crashed at \(clock): EXC_BREAKPOINT (SIGTRAP) at Traps.swift:41, in closure #1 in Traps.body.getter. Report: \(machine.home)/reports/App-1.ips"))
    // It is told again to whoever reads the screen next, and another device's report is not this one's.
    #expect(machine.call("elements", ["device": "Sim", "bundleId": settings]).contains("crashed at \(clock)"))
    machine.front["SIM-1"] = settings
    machine.crashesNext = report("SIM-9", now)
    #expect(machine.call("tap", ["device": "Sim", "bundleId": settings, "label": "General", "index": 1]).hasSuffix(" · com.apple.Preferences is not running any more, and this Mac has no crash report of it"))
    machine.front["SIM-1"] = settings
    machine.crashesNext = report("SIM-1", earlier)
    #expect(machine.call("tap", ["device": "Sim", "bundleId": settings, "label": "General", "index": 1]).hasSuffix("has no crash report of it"))
}

@Test func theAuditListsWhatAppleFoundWithItsElement() {
    let machine = machine()
    #expect(machine.call("audit", ["device": "Sim", "bundleId": settings]) == "Apple's audit found nothing on the screen of com.apple.Preferences")
    machine.faults = [["kind": "contrast", "said": "Contrast nearly passed", "element": ["type": 48, "label": "Off", "frame": [1, 2, 30, 20]]],
                      ["kind": "text clipped", "said": "Text clipped"]]
    #expect(machine.call("audit", ["device": "Sim", "bundleId": settings]) == """
        Apple's audit found 2 issues on the screen of com.apple.Preferences:
        contrast: Contrast nearly passed · StaticText "Off" 1,2 30×20
        text clipped: Text clipped
        """)
}

@Test func typeGoesToTheFieldWithTheKeyboardOrToANamedOneAndDoesNotRepeatTheText() {
    let machine = machine()
    #expect(machine.call("type", ["device": "Sim", "bundleId": settings, "text": "s3cret"]) == "typed 6 characters")
    #expect(machine.call("type", ["device": "Sim", "bundleId": settings, "text": "wifi", "label": "Search", "type": "SearchField"])
        == "typed 4 characters into SearchField \"Search\" value=\"wifi\" placeholder=\"Search\" 16,120 370×36 focused")
    machine.screen = rows.filter { $0["focused"] == nil }
    #expect(machine.call("type", ["device": "Sim", "bundleId": settings, "text": "x"])
        == "refused: no field has the keyboard: name the field with label or identifier, or tap it first")
    #expect(machine.did == ["type s3cret", "type wifi into Search"])
}

@Test func aPhoneMustBeAllowedUnlockedAndSignedFor() {
    let machine = machine()
    #expect(machine.call("elements", ["device": "Phone", "bundleId": settings]).hasPrefix("refused: not on this phone: to drive the screen on a phone"))
    #expect(machine.starts == 0)
    machine["PHONE-1"].locked = true
    #expect(machine.call("elements", ["device": "Phone", "bundleId": settings], phones: ["PHONE-1"])
        == "refused: Phone is locked: unlock it, and keep it unlocked while its screen is driven")
    machine["PHONE-1"].locked = false
    machine.teams = ["TEAM123456", "OTHER54321"]
    #expect(machine.call("elements", ["device": "Phone", "bundleId": settings], phones: ["PHONE-1"]).hasPrefix(
        "refused: on a phone the screen runner is signed by an Apple developer team, and this Mac has valid Apple Development "
            + "certificates of 2 teams (OTHER54321, TEAM123456). Set the plugin's `team` setting"))
    machine.teams = ["TEAM123456"]
    #expect(machine.call("elements", ["device": "Phone", "bundleId": settings], phones: ["PHONE-1"]).hasPrefix("com.apple.Preferences"))
    // Signed by the one team of this Mac's certificates, under an identifier of that team's own, and reached through the phone's tunnel.
    #expect(machine.builds.last?.contains("DEVELOPMENT_TEAM=TEAM123456") == true)
    #expect(machine.builds.last?.contains("PRODUCT_BUNDLE_IDENTIFIER=dev.iosdevtools.screen.team123456") == true)
    #expect(machine.runners.first?.address == "fd00::7")
}

@Test func stopRunnerEndsItAndCanTakeItsAppOffTheDevice() {
    let machine = machine()
    #expect(machine.call("stop_runner", ["device": "Sim"]) == "no screen runner was on for Sim")
    _ = machine.call("press", ["device": "Sim", "button": "home"])
    machine["SIM-1"].installed.insert("dev.iosdevtools.screen.xctrunner")
    #expect(machine.call("stop_runner", ["device": "Sim", "remove": true]) == "the screen runner on Sim is stopped; its app is uninstalled")
    #expect(machine.runners.isEmpty)
    #expect(machine.alive.isEmpty)
    #expect(machine["SIM-1"].installed == [settings])
}

// MARK: finding, waiting, and setting controls

nonisolated(unsafe) private let deep: [String: Any] = ["depth": 2, "type": 9, "label": "Developer", "identifier": "dev", "frame": [16, 700, 370, 52]]

@Test func scrollToSaysWhetherTheListWasSearchedToItsEnd() {
    let machine = machine()
    machine.below = (1, [deep])
    #expect(machine.call("scroll_to", ["device": "Sim", "bundleId": settings, "label": "Nothing"])
        == "refused: no element labelled \"Nothing\" came into view on the screen of com.apple.Preferences: the list was searched to its ends in 1 drag. "
        + "A list inside that list, or one that moves sideways, is searched only with `inside`")
    machine.endless = true
    #expect(machine.call("scroll_to", ["device": "Sim", "bundleId": settings, "label": "Nothing", "seconds": 20])
        .hasSuffix("in 20 seconds and 9 drags. The list goes on: call again with toward: below"))
    #expect(machine.call("scroll_to", ["device": "Sim", "bundleId": settings, "toward": "below", "seconds": 20])
        == "refused: the end of the list was not reached in 20 seconds and 9 drags: call again")
    #expect(machine.call("scroll_to", ["device": "Sim", "bundleId": settings, "label": "Card 9", "inside": "Card 1"])
        .hasPrefix("refused: inside: no element labelled or identified \"Card 1\""))
}

@Test func aTapOnASwitchSaysWhatItReadsNowAndOneThatDoesNotFlipIsAnError() {
    let machine = machine()
    #expect(machine.call("tap", ["device": "Sim", "bundleId": settings, "label": "Airplane Mode"])
        == "tapped Switch \"Airplane Mode\" value=\"0\" 16,440 370×52 disabled · its value is now \"1\"")
    machine.unreadable = true
    #expect(machine.call("tap", ["device": "Sim", "bundleId": settings, "label": "Airplane Mode"]).hasSuffix("· it is gone from the screen"))
    #expect(machine.call("adjust", ["device": "Sim", "bundleId": settings, "label": "Airplane Mode", "to": "on"])
        == "refused: Switch \"Airplane Mode\" value=\"0\" 16,440 370×52 disabled was set, and is not on the screen any more: read elements for what is")
    machine.unreadable = false
    machine.stuckSwitch = true
    #expect(machine.call("tap", ["device": "Sim", "bundleId": settings, "label": "Airplane Mode"]).hasSuffix("and its value did not change"))
}

// MARK: a phone's log, and installing on one

@Test func aPhonesLogComesThroughASystemDiagnosisAndOnlyForAnAllowedPhone() {
    let machine = machine()
    machine["PHONE-1"].diagnosis = [
        "2026-12-27 16:00:01.000 Df App[67:12] [com.example:net] request started",
        "2026-12-27 16:00:02.000 E  App[67:12] [com.example:net] request failed",
        "2026-12-27 16:00:03.000 Df Other[70:1] something private",
    ]
    #expect(machine.call("log", ["device": "Phone", "process": "App"]).hasPrefix("refused: not on this phone: to read its log on a phone"))
    #expect(machine.call("log", ["device": "Phone", "process": "App", "lines": 1], phones: ["Phone"]) == """
        (1 earlier lines left out)
        2026-12-27 16:00:02.000 E  App[67:12] [com.example:net] request failed
        """)
}

// MARK: an app that a debugger has stopped

@Test func aRequestEndsAsSoonAsItCannotBeAnswered() throws {
    struct Hopeless: Error {}
    let listener = socket(AF_INET6, SOCK_STREAM, 0)
    defer { close(listener) }
    var address = sockaddr_in6()
    address.sin6_family = sa_family_t(AF_INET6)
    address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
    address.sin6_addr = in6addr_loopback
    var size = socklen_t(MemoryLayout<sockaddr_in6>.size)
    withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            _ = bind(listener, $0, size)
            _ = getsockname(listener, $0, &size)
        }
    }
    listen(listener, 1)
    let begun = Date()
    #expect(throws: Hopeless.self) {
        _ = try Automation.ask("::1", Int(UInt16(bigEndian: address.sin6_port)), ["command": "elements"], 60) { throw Hopeless() }
    }
    #expect(Date().timeIntervalSince(begun) < 5)
}
