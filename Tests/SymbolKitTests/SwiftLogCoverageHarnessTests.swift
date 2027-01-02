import Foundation
import Testing
@testable import SymbolKit

/// Coverage harness for the pinned apple/swift-log external fixture.
/// Thin wrapper over `ExternalFixtureHarness` — supplies the fixture's
/// name. Skipped where no swift-log checkout is available
/// (`FixtureBuilder.locateExternalCheckout`).
///
/// swift-log is a deliberately small, macro-free SPM library. It
/// complements the TCA fixture (heavy macros + many deps) by exercising
/// the planner against plain Swift, where any regression in the
/// indexstore-only baseline surfaces cleanly.
@Suite("SwiftLogCoverageHarness", .serialized, .enabled(if: FixtureBuilder.locateExternalCheckout(name: "swift-log") != nil))
struct SwiftLogCoverageHarnessTests {
    @Test("swift-log fixture builds + reports per-symbol coverage")
    func runSwiftLogCoverageHarness() async throws {
        try await ExternalFixtureHarness.run(name: "swift-log")
    }
}
