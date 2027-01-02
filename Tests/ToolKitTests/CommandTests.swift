import Foundation
import Testing
import ToolKit

@Test func aCommandsOutputAndStatusComeBack() throws {
    let done = try SystemCommand.run(["/bin/sh", "-c", "printf out; printf err >&2; exit 3"], timeout: 10)
    #expect(done.text == "out")
    #expect(done.stderr == "err")
    #expect(done.status == 3)
}

@Test func whatACommandLeavesInItsTemporaryFolderGoesWithTheCall() throws {
    let left = try SystemCommand.run(["/bin/sh", "-c", "mkdir \"$TMPDIR/left\" && printf %s \"$TMPDIR/left\""], timeout: 10)
    #expect(left.text.hasSuffix("/left") && !FileManager.default.fileExists(atPath: left.text))
}

@Test func aCommandThatRunsTooLongOrIsNoLongerWantedIsStopped() {
    #expect(throws: Refusal("/bin/sleep 30 did not finish in 0 seconds and was stopped")) {
        try SystemCommand.run(["/bin/sleep", "30"], timeout: 0.2)
    }
    let begun = Date()
    #expect(throws: Refusal("/bin/sleep 30 was stopped")) {
        try SystemCommand.run(["/bin/sleep", "30"], timeout: 60) { Date().timeIntervalSince(begun) > 0.2 }
    }
}
