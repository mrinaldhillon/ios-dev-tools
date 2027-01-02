import DeviceKit
import Foundation
import ServerKit
import SuiteVersion
import ToolKit

let environment = ProcessInfo.processInfo.environment
let phones = (environment["IOS_DEVICE_PHONES"] ?? environment["CLAUDE_PLUGIN_OPTION_PHONES"] ?? "")
    .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }

let pasteboard = ["1", "true"].contains((environment["IOS_DEVICE_PASTEBOARD"] ?? environment["CLAUDE_PLUGIN_OPTION_PASTEBOARD"] ?? "").lowercased())

// What a phone's settings were before a change stands among the sessions, and is to be put back.
if CommandLine.arguments.dropFirst().first?.hasPrefix("-") == false { Automation.cacheFolder(environment).replaceOld(["device"]) { $0 == "sessions" } }
let automation = Automation.system(environment: environment)

await commandLine(
    program: "ios-device",
    about: "simulators and paired phones, through Apple's devicectl and simctl, and a test runner for the screen.",
    notes: """
        IOS_DEVICE_PHONES   the phones, by name or UDID and separated by commas, on which apps may be installed
                            and uninstalled, the screen read and driven, and the log and an app's files read.
                            Unset: none. A simulator needs none.
        IOS_DEVICE_PASTEBOARD
                            1 allows the tool `pasteboard`. Unset: off, since with Device Hub open a simulator
                            shares this Mac's own pasteboard.
        IOS_DEVICE_TEAM     the Apple developer team that signs the screen runner for a phone. Unset: the one
                            team of this Mac's valid Apple Development certificates.
        IOS_DEVICE_RUNNER   the folder that holds the screen runner's source (Runner.xcodeproj). Unset: the
                            folder `runner` beside this program's folder, as the plugin ships it.
        IOS_DEVICE_HOME     where the built runner and each device's session are kept. Unset:
                            ~/Library/Caches/ios-dev-tools/device
        """,
    pictures: automation.home + "/pictures",
    server: MCPServer(name: "device", version: suiteVersion, instructions: deviceInstructions,
                      tools: deviceTools(run: SystemCommand.run, phones: phones, pasteboard: pasteboard, automation: automation)),
    commands: [
        ("team", "the Apple developer team that would sign for a phone", { _ in
            print(try Host(run: SystemCommand.run, phones: phones, automation: automation).signingTeam())
        }),
        ("support", "a project's copies of the test-support files: screen states, VoiceOver, audits", { words in
            if words.contains("--help") || words.contains("-h") { print(supportHelp) } else {
                print(try testSupport(words, source: automation.testSupport, version: suiteVersion))
            }
        }),
        ("compare-pictures", "where two pictures differ, or one from its last commit", { words in
            if words.contains("--help") || words.contains("-h") { print(comparePicturesHelp); return }
            let found = try comparePictures(words, run: SystemCommand.run)
            print(found.text)
            if !found.same { exit(1) }
        }),
    ])
