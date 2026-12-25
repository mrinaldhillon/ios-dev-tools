import DeviceKit
import Foundation
import ToolKit

let help = """
    ios-device: simulators and paired phones, through Apple's devicectl and simctl.

    usage:
      ios-device <tool> [JSON arguments]   run one tool and print its answer
      ios-device tools                     the tools, one a line
      ios-device mcp                       serve the tools as an MCP server on standard input and output
      ios-device --version

    Exit status: 0 done, 1 the tool refused or failed (the reason is on standard error), 2 wrong usage.
    """

func fail(_ message: String, status: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(status)
}

let arguments = Array(CommandLine.arguments.dropFirst())
let tools = deviceTools(run: SystemCommand.run)

switch arguments.first {
case nil, "--help", "-h", "help":
    print(help)
case "--version":
    print(suiteVersion)
case "mcp":
    MCPServer(name: "device", version: suiteVersion, instructions: deviceInstructions, tools: tools).serve()
case "tools":
    for tool in tools { print("\(tool.name)\t\(tool.description)") }
case let name?:
    guard let tool = tools.first(where: { $0.name == name }) else {
        fail("ios-device: no tool is named \"\(name)\". `ios-device tools` lists them.", status: 2)
    }
    var input: [String: Any] = [:]
    if arguments.count > 1 {
        guard arguments.count == 2,
              let parsed = try? JSONSerialization.jsonObject(with: Data(arguments[1].utf8)) as? [String: Any]
        else {
            fail("ios-device: a tool's arguments are one JSON object, for example '{\"device\": \"iPhone 17\"}'.", status: 2)
        }
        input = parsed
    }
    do {
        print(try tool.call(input))
    } catch {
        fail("ios-device \(name): \(error)", status: 1)
    }
}
