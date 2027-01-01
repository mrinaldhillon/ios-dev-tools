// The live proof of plugins/device/test-support/UITestSupport.swift, which scripts/live-device copies
// beside this file with `ios-device support`.
import Foundation
import XCTest

nonisolated final class UITestSupportTests: XCTestCase {
    @MainActor private func short() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-screen", "short"]
        app.launch()
        return app
    }

    /// The button without a name fails the audit, until a verdict passes it over.
    @MainActor func testAVerdictPassesAFindingOver() throws {
        let app = short()
        let plain = try UITestSupport.audit(app, kinds: .sufficientElementDescription)
        XCTAssertEqual(plain.failing.map(\.id), ["element description@#nameless"])
        let file = #"{"element description@#nameless": {"verdict": "false alarm", "reason": "planted"}}"#
        let judged = try UITestSupport.audit(app, kinds: .sufficientElementDescription, judged: try UITestSupport.Verdict.verdicts(from: Data(file.utf8)))
        XCTAssertTrue(judged.passed, judged.failing.map(\.description).joined(separator: "\n"))
        XCTAssertEqual(judged.judged.count, 1)
    }

    @MainActor func testVoiceOverReadsTheScreenToItsEnd() throws {
        _ = try UITestSupport.voiceOverOff()
        let reading = try UITestSupport.voiceOverReading(of: short(), most: 20)
        XCTAssertTrue(reading.stopped.hasPrefix("end of screen"), "\(reading)")
        var rest = reading.lines[...]
        for words in ["Short screen", "Count 3", "Sound", "Save"] {
            let at = rest.firstIndex { $0.hasPrefix(words) }
            XCTAssertNotNil(at, "\(words) is not said, or out of its order: \(reading.lines)")
            rest = rest[((at ?? rest.startIndex - 1) + 1)...]
        }
    }
}
