import DeviceKit
import Foundation
import ToolKit

let environment = ProcessInfo.processInfo.environment
let phones = (environment["IOS_DEVICE_PHONES"] ?? environment["CLAUDE_PLUGIN_OPTION_PHONES"] ?? "")
    .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }

commandLine(
    program: "ios-device",
    about: "simulators and paired phones, through Apple's devicectl and simctl.",
    notes: """
        IOS_DEVICE_PHONES   the phones, by name or UDID and separated by commas, that install and
                            uninstall may touch. Unset: none. A simulator needs none.
        """,
    server: MCPServer(name: "device", version: suiteVersion, instructions: deviceInstructions,
                      tools: deviceTools(run: SystemCommand.run, phones: phones)))
