import Foundation
import ToolKit

/// The device plugin's tools. The command line and the MCP server both call these.
public func deviceTools(run: @escaping Runner) -> [Tool] {
    let devicectl = DeviceCtl(run: run)
    return [
        Tool(
            name: "list",
            description: "The simulators and paired phones on this Mac: name, kind, model, iOS, state and UDID.",
            call: { _ in describe(try devicectl.devices()) }),
    ]
}

public let deviceInstructions =
    "These tools work on iOS simulators and paired phones through Apple's devicectl and simctl. "
    + "Call `list` first, and name a device exactly as it lists it."
