import Foundation
import Testing
@testable import SymbolKit

/// Coverage harness for the pinned pointfreeco/swift-composable-architecture
/// external fixture. Delegates shape + logic to `ExternalFixtureHarness`;
/// this suite just supplies the fixture's name. Skipped where no TCA
/// checkout is available (`FixtureBuilder.locateExternalCheckout`).
@Suite("TCACoverageHarness", .serialized, .enabled(if: FixtureBuilder.locateExternalCheckout(name: "tca") != nil))
struct TCACoverageHarnessTests {
    @Test("TCA fixture builds + reports per-symbol coverage")
    func runTCACoverageHarness() async throws {
        try await ExternalFixtureHarness.run(name: "tca")
    }
}
