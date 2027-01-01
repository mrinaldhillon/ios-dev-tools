// The live proof of plugins/device/test-support/ScreenState.swift, which scripts/live-device copies
// beside this file with `ios-device support`.
import Testing

@testable import Probe

@MainActor
@Suite(.serialized, .enabled(if: ScreenState.isSimulator, "the recorded trees are on the Mac"))
struct ScreenStateTests {
    @Test func theShortScreenReadsAsRecorded() async throws {
        let reading = try await ScreenState.read(Short(), named: "short")
        Attachment.record(reading.attachment, named: reading.attachmentName)
        try ScreenState.compare(reading, in: ScreenState.trees())
    }
}
