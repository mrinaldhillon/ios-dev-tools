import CoreGraphics
import Foundation
import ImageIO
import Testing
import ToolKit
@testable import DeviceKit

private let sim = "SIM-1", phone = "PHONE-1"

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
    var isSecondAsked = false
    let call = tools(machine) { argv, timeout in
        if argv.contains("--mode"), !isSecondAsked {
            isSecondAsked = true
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

@Test func aRecordingSaysThatTheErrorsCouldNotBeRead() {
    let machine = Machine([.simulator("Sim", sim)])
    machine[sim].installed = ["com.example.app"]
    machine.front[sim] = "com.example.app"
    let call = tools(machine) { argv, timeout in
        if argv.contains("spawn"), argv.contains("log") { throw Refusal("it did not finish in 120 seconds") }
        return try machine.run(argv, timeout)
    }
    _ = call("record_steps", ["device": "Sim", "folder": machine.home + "/steps"])
    _ = call("launch", ["device": "Sim", "bundleId": "com.example.app"])
    #expect(call("record_steps", ["device": "Sim", "stop": true]).contains("what com.example.app logged could not be read"))
    #expect((try? String(contentsOfFile: machine.home + "/steps/steps.md", encoding: .utf8))?.contains("it did not finish in 120 seconds") == true)
}

@Test func coloursOutsideSRGBAreToldApart() throws {
    let machine = Machine([])
    func picture(_ name: String, _ space: CFString, _ colour: [CGFloat]) throws -> String {
        let path = machine.home + "/" + name
        let space = CGColorSpace(name: space)!
        let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(colorSpace: space, components: colour + [1])!)
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let file = try #require(CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(file, context.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(file))
        return path
    }
    let strong = try picture("a.png", CGColorSpace.displayP3, [1, 0, 0]), other = try picture("b.png", CGColorSpace.displayP3, [0.93, 0.1, 0.05])
    let red = try picture("c.png", CGColorSpace.sRGB, [1, 0, 0]), grey = try picture("d.png", CGColorSpace.sRGB, [0.5, 0.5, 0.5])
    let sameGrey = try picture("e.png", CGColorSpace.displayP3, [0.5, 0.5, 0.5])
    #expect(try !comparePictures([strong, other], run: machine.run).same)
    #expect(try !comparePictures([strong, red], run: machine.run).same)
    #expect(try comparePictures([grey, sameGrey], run: machine.run).same)
}
