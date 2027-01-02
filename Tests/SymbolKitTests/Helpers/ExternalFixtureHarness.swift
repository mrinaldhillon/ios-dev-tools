import Foundation
import Testing
@testable import SymbolKit

// MARK: - ExternalFixtureHarness
//
// Shared runner for external-fixture coverage tests (TCA, swift-log,
// and any additional SPM projects we pin for regression). Fixture-
// specific test suites call `ExternalFixtureHarness.run(...)` with a
// fixture's name; the runner handles build + USR resolution +
// recall/precision computation + the "verified-symbols-must-hit-1.0"
// gate uniformly.
//
// The canary has its own bespoke harness (CoverageHarnessTests) that
// enforces flat `aggregate.recall == 1.0` — the canary is the smallest,
// cleanest fixture and any regression there is a real bug. External
// fixtures are bigger and messier (protocol witnesses, macros); we
// only gate on entries explicitly marked `needs_verification: false`,
// keeping stub entries informational until a reviewer curates them.

// MARK: - Ground-truth shapes (external fixtures)

struct ExternalGroundTruth: Codable {
    let fixture: String
    let fixtureSource: String
    let upstream: ExternalUpstream
    let curationMethod: String
    let generatedAt: String
    let caveats: [String]
    let symbols: [ExternalSymbol]

    enum CodingKeys: String, CodingKey {
        case fixture
        case fixtureSource = "fixture_source"
        case upstream
        case curationMethod = "curation_method"
        case generatedAt = "generated_at"
        case caveats
        case symbols
    }
}

struct ExternalUpstream: Codable {
    let tag: String
    let sha: String
    let pinnedOn: String

    enum CodingKeys: String, CodingKey {
        case tag
        case sha
        case pinnedOn = "pinned_on"
    }
}

struct ExternalSymbol: Codable {
    let description: String
    let symbolQuery: String
    let kind: String
    let newName: String
    let needsVerification: Bool
    let expectedRanges: [ExternalRange]

    enum CodingKeys: String, CodingKey {
        case description
        case symbolQuery = "symbol_query"
        case kind
        case newName = "new_name"
        case needsVerification = "needs_verification"
        case expectedRanges = "expected_ranges"
    }
}

struct ExternalRange: Codable, Hashable {
    let pathBasename: String
    let line: Int
    let column: Int
    let role: String

    enum CodingKeys: String, CodingKey {
        case pathBasename = "path_basename"
        case line
        case column
        case role
    }
}

// MARK: - Result of one symbol

struct ExternalSymbolResult {
    let symbolQuery: String
    let kind: String
    let needsVerification: Bool
    let expectedCount: Int
    let retrievedCount: Int
    let truePositives: Int
    let falseNegatives: [String]
    let falsePositives: [String]
    let recall: Double
    let precision: Double
    let refusalReason: String?
    /// Wall time for the `RenamePlanner.plan(...)` call, in
    /// milliseconds. Measured after the fixture has been built so the
    /// number reflects a warm-cache plan cost, not first-run index
    /// open time. Nil when USR resolution
    /// failed before `plan` was invoked.
    let planElapsedMs: Double?
}

// MARK: - Runner

enum ExternalFixtureHarness {
    /// Warm-build SLO for a single `RenamePlanner.plan(...)` call on an
    /// external fixture, in milliseconds. The design target is "5s
    /// warm on TCA"; verified (non-stub) symbols must stay under this
    /// bound. Override via `XCSYM_PLAN_SLO_MS` when profiling on a
    /// slower host. Stub symbols are informational and never fail the run.
    static let defaultPlanSloMs: Double = 5000

    /// Run the coverage harness for a named external fixture (e.g. "tca",
    /// "swift-log"), against `GroundTruth/<name>.json`.
    static func run(name: String) async throws {
        let fixture = try #require(try FixtureBuilder.buildExternalIndexIfAvailable(name: name))
        let truth = try JSONDecoder().decode(
            ExternalGroundTruth.self,
            from: Data(contentsOf: FixtureBuilder.groundTruth(name))
        )

        let querier = try await IndexQuerier.open(storePath: fixture.storePath)
        let planner = RenamePlanner(querier: querier, isDisabled: false)

        var perSymbol: [ExternalSymbolResult] = []

        for symbol in truth.symbols {
            guard let usr = resolveUSR(for: symbol, querier: querier) else {
                perSymbol.append(ExternalSymbolResult(
                    symbolQuery: symbol.symbolQuery,
                    kind: symbol.kind,
                    needsVerification: symbol.needsVerification,
                    expectedCount: symbol.expectedRanges.count,
                    retrievedCount: 0,
                    truePositives: 0,
                    falseNegatives: symbol.expectedRanges.map(key(expected:)),
                    falsePositives: [],
                    recall: symbol.expectedRanges.isEmpty ? 1.0 : 0.0,
                    precision: 1.0,
                    refusalReason: "usr_not_found",
                    planElapsedMs: nil
                ))
                continue
            }

            let start = DispatchTime.now()
            let plan = planner.plan(usr: usr, newName: symbol.newName)
            let elapsedNs = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
            let elapsedMs = Double(elapsedNs) / 1_000_000

            let expectedKeys = Set(symbol.expectedRanges.map(key(expected:)))
            let retrievedKeys = Set(plan.ranges.map(key(range:)))
            let truePositives = expectedKeys.intersection(retrievedKeys)
            let falseNegatives = expectedKeys.subtracting(retrievedKeys).sorted()
            let falsePositives = retrievedKeys.subtracting(expectedKeys).sorted()

            let recall = expectedKeys.isEmpty
                ? 1.0
                : Double(truePositives.count) / Double(expectedKeys.count)
            let precision = retrievedKeys.isEmpty
                ? 1.0
                : Double(truePositives.count) / Double(retrievedKeys.count)

            perSymbol.append(ExternalSymbolResult(
                symbolQuery: symbol.symbolQuery,
                kind: symbol.kind,
                needsVerification: symbol.needsVerification,
                expectedCount: expectedKeys.count,
                retrievedCount: retrievedKeys.count,
                truePositives: truePositives.count,
                falseNegatives: falseNegatives,
                falsePositives: falsePositives,
                recall: recall,
                precision: precision,
                refusalReason: plan.refusal?.reason,
                planElapsedMs: elapsedMs
            ))
        }

        let sloMs = Self.resolvePlanSlo()
        for result in perSymbol where !result.needsVerification {
            // Authoring guard: a verified entry with no expected_ranges
            // auto-passes the recall check (1.0 / 1.0) — that's a
            // curation bug, not a green signal. Flip needs_verification
            // back to true or add at least one ground-truth range.
            #expect(result.expectedCount > 0,
                    "\(truth.fixture) verified symbol '\(result.symbolQuery)' has needs_verification=false but no expected_ranges — either curate the ground truth or set needs_verification=true.")
            #expect(result.recall == 1.0,
                    "\(truth.fixture) verified symbol '\(result.symbolQuery)' dropped to recall=\(result.recall); missing: \(result.falseNegatives)")
            if let elapsed = result.planElapsedMs {
                #expect(elapsed <= sloMs,
                        "\(truth.fixture) verified symbol '\(result.symbolQuery)' plan took \(elapsed) ms (SLO: \(sloMs) ms). Override via XCSYM_PLAN_SLO_MS when profiling on a slower host.")
            }
        }
    }

    private static func resolvePlanSlo() -> Double {
        if let override = ProcessInfo.processInfo.environment["XCSYM_PLAN_SLO_MS"],
           let parsed = Double(override), parsed > 0 {
            return parsed
        }
        return defaultPlanSloMs
    }

    // MARK: - Helpers

    private static func resolveUSR(
        for symbol: ExternalSymbol,
        querier: IndexQuerier
    ) -> String? {
        if symbol.kind.contains("Method") {
            let refs = querier.findRefs(symbolName: symbol.symbolQuery)
            return refs.first(where: { $0.roles.contains("definition") })?.usr
        }
        return querier.findSymbol(symbolName: symbol.symbolQuery)
            .first(where: { $0.kind == symbol.kind })?.usr
    }

    private static func key(basename: String, line: Int, column: Int) -> String {
        "\(basename):\(line):\(column)"
    }

    private static func key(range: RenameRange) -> String {
        key(basename: (range.path as NSString).lastPathComponent, line: range.line, column: range.column)
    }

    private static func key(expected: ExternalRange) -> String {
        key(basename: expected.pathBasename, line: expected.line, column: expected.column)
    }
}
