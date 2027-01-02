import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
import ToolKit
@testable import DeviceKit

private let phone = "PHONE-1"

/// The tools on a made-up Mac whose commands go through `run` first.
private func tools(_ machine: Machine, _ run: @escaping Runner) -> (_ name: String, _ input: [String: Any]) -> String {
    { name, input in
        do {
            guard case .text(let text) = try deviceTools(run: run, automation: machine.automation).first(where: { $0.name == name })!.call(input) else { return "" }
            return text
        } catch { return "\(error)" }
    }
}

@Test func aFilterWhoseKindCannotBeReadIsNotForgotten() {
    let machine = Machine([.phone("Phone", phone)])
    machine[phone].filter = "protanopia"
    #expect(machine.call("set", ["device": "Phone", "colorFilter": "grayscale"]).contains("putBack cannot bring it back"))
    #expect(machine.call("set", ["device": "Phone", "putBack": true]).contains("put it back on the device"))
}

@Test func aSettingThatCannotBeReadIsNotChanged() {
    let machine = Machine([.phone("Phone", phone)])
    let call = tools(machine) { argv, timeout in
        argv.contains("info") && argv.contains("voiceover") ? CommandResult(status: 1, stderr: "timed out") : try machine.run(argv, timeout)
    }
    #expect(call("set", ["device": "Phone", "voiceOver": true]).hasPrefix("nothing was changed: what voiceOver is now cannot be read"))
    #expect(!machine[phone].voiceOver)
}

@Test func twoCallersAtOnceKeepWhatBothFoundFirst() {
    let machine = Machine([.phone("Phone", phone)])
    let done = DispatchSemaphore(value: 0)
    let isSecondAsked = Mutex(false)
    let call = tools(machine) { argv, timeout in
        if argv.contains("--mode"), !isSecondAsked.withLock({ let was = $0; $0 = true; return was }) {
            Thread { _ = machine.call("set", ["device": "Phone", "voiceOver": true]); done.signal() }.start()
            _ = done.wait(timeout: .now() + 0.3)  // without the lock the second call ends here, inside the first
        }
        return try machine.run(argv, timeout)
    }
    let style = machine[phone].style
    _ = call("set", ["device": "Phone", "appearance": "dark"])
    _ = done.wait(timeout: .now() + 5)
    _ = machine.call("set", ["device": "Phone", "putBack": true])
    #expect(machine[phone].style == style && !machine[phone].voiceOver)
}
