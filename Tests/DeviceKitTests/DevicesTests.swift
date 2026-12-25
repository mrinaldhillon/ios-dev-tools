import DeviceKit
import Foundation
import Testing
import ToolKit

/// Stands in for `devicectl`: writes `answer` where `--json-output` points.
private func devicectl(answering answer: String, status: Int32 = 0, stderr: String = "") -> Runner {
    { argv, _ in
        if let flag = argv.firstIndex(of: "--json-output"), status == 0 {
            try Data(answer.utf8).write(to: URL(fileURLWithPath: argv[flag + 1]))
        }
        return CommandResult(status: status, stderr: stderr)
    }
}

private let twoDevices = """
    {"result": {"devices": [
      {"hardwareProperties": {"platform": "iOS", "reality": "physical", "marketingName": "iPhone 18 Pro",
                              "udid": "00008160-AAAA"},
       "deviceProperties": {"name": "Test Phone", "osVersionNumber": "27.3.1", "bootState": "booted"},
       "connectionProperties": {"pairingState": "paired", "tunnelState": "disconnected"}},
      {"hardwareProperties": {"platform": "watchOS", "reality": "simulated", "udid": "W"},
       "deviceProperties": {"name": "A Watch"}, "connectionProperties": {}},
      {"hardwareProperties": {"platform": "iOS", "reality": "simulated", "marketingName": "iPhone 17",
                              "udid": "8A6B5B81-BBBB"},
       "deviceProperties": {"name": "iPhone 17", "osVersionNumber": "27.3", "bootState": "booted"},
       "connectionProperties": {"pairingState": "paired", "tunnelState": "disconnected"}}
    ]}}
    """

@Test func listShowsSimulatorsThenPhonesAndLeavesOutOtherPlatforms() throws {
    let list = try #require(deviceTools(run: devicectl(answering: twoDevices)).first { $0.name == "list" })
    #expect(try list.call([:]) == """
        iPhone 17 · simulator · iPhone 17 · iOS 27.3 · booted · 8A6B5B81-BBBB
        Test Phone · phone · iPhone 18 Pro · iOS 27.3.1 · not connected · 00008160-AAAA
        """)
}

@Test func listSaysSoWhenThereIsNoDevice() throws {
    let devices = try DeviceCtl(run: devicectl(answering: #"{"result": {"devices": []}}"#)).devices()
    #expect(devices.isEmpty)
    #expect(describe(devices).hasPrefix("No simulator and no paired phone."))
}

@Test func aFailingDevicectlIsARefusalWithItsWords() {
    let run = devicectl(answering: "", status: 1, stderr: "ERROR: CoreDevice is unavailable\n")
    #expect(throws: Refusal("devicectl list devices failed: ERROR: CoreDevice is unavailable")) {
        try DeviceCtl(run: run).devices()
    }
}

@Test func anAnswerThatIsNotJSONIsARefusal() {
    #expect(throws: Refusal("devicectl list devices gave no JSON answer")) {
        try DeviceCtl(run: devicectl(answering: "not json")).devices()
    }
}
