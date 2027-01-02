import Foundation
import Testing
@testable import SymbolKit

/// Coverage harness for the canary fixture.
///
/// Reads `GroundTruth/canary.json`, runs `RenamePlanner` against each
/// target symbol, and computes recall + precision against the
/// hand-verified expected ranges.
///
/// Range comparison uses a normalized tuple of
/// `(path_basename, line, column)` — path prefixes are randomized per
/// test run (SwiftPM scratch dir), so full paths aren't comparable.
@Suite("CoverageHarness", .serialized)
struct CoverageHarnessTests {
    // MARK: - Ground truth shapes (decoded from canary.json)

    struct GroundTruth: Codable {
        let fixture: String
        let fixtureSource: String
        let generatedAt: String
        let curationMethod: String
        let caveats: [String]
        let symbols: [GroundTruthSymbol]

        enum CodingKeys: String, CodingKey {
            case fixture
            case fixtureSource = "fixture_source"
            case generatedAt = "generated_at"
            case curationMethod = "curation_method"
            case caveats
            case symbols
        }
    }

    struct GroundTruthSymbol: Codable {
        let description: String
        let symbolQuery: String
        let kind: String
        let newName: String
        let expectedRanges: [GroundTruthRange]

        enum CodingKeys: String, CodingKey {
            case description
            case symbolQuery = "symbol_query"
            case kind
            case newName = "new_name"
            case expectedRanges = "expected_ranges"
        }
    }

    struct GroundTruthRange: Codable, Hashable {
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

    struct SymbolResult {
        let symbolQuery: String
        let kind: String
        let expectedCount: Int
        let retrievedCount: Int
        let truePositives: Int
        let falseNegatives: [String]
        let falsePositives: [String]
        let recall: Double
        let precision: Double
    }

    // MARK: - Range normalization

    /// `(basename:line:column)` tuple for comparing tool output to ground truth.
    private static func key(basename: String, line: Int, column: Int) -> String {
        "\(basename):\(line):\(column)"
    }

    private static func key(range: RenameRange) -> String {
        let basename = (range.path as NSString).lastPathComponent
        return key(basename: basename, line: range.line, column: range.column)
    }

    private static func key(expected: GroundTruthRange) -> String {
        key(basename: expected.pathBasename, line: expected.line, column: expected.column)
    }

    // MARK: - Harness

    @Test("canary.json recall + precision report")
    func runCoverageHarness() async throws {
        let fixture = try FixtureHolder.shared()
        let querier = try await IndexQuerier.open(storePath: fixture.storePath)
        let planner = RenamePlanner(querier: querier, isDisabled: false)

        let truthURL = FixtureBuilder.groundTruth("canary")
        let truthData = try Data(contentsOf: truthURL)
        let decoder = JSONDecoder()
        let truth = try decoder.decode(GroundTruth.self, from: truthData)

        var perSymbol: [SymbolResult] = []
        var expectedTotal = 0
        var truePositivesTotal = 0

        for symbol in truth.symbols {
            // Resolve USR via findSymbol + findRefs (matches how Claude
            // would obtain a USR in practice).
            let usr = try resolveUSR(symbol: symbol, querier: querier)

            let plan = planner.plan(usr: usr, newName: symbol.newName)
            #expect(plan.refusal == nil,
                    "\(symbol.symbolQuery): unexpected refusal \(plan.refusal?.reason ?? "")")

            let expectedKeys = Set(symbol.expectedRanges.map(Self.key(expected:)))
            let retrievedKeys = Set(plan.ranges.map(Self.key(range:)))
            let truePositives = expectedKeys.intersection(retrievedKeys)
            let falseNegatives = expectedKeys.subtracting(retrievedKeys).sorted()
            let falsePositives = retrievedKeys.subtracting(expectedKeys).sorted()

            let recall = expectedKeys.isEmpty
                ? 1.0
                : Double(truePositives.count) / Double(expectedKeys.count)
            let precision = retrievedKeys.isEmpty
                ? 1.0
                : Double(truePositives.count) / Double(retrievedKeys.count)

            perSymbol.append(SymbolResult(
                symbolQuery: symbol.symbolQuery,
                kind: symbol.kind,
                expectedCount: expectedKeys.count,
                retrievedCount: retrievedKeys.count,
                truePositives: truePositives.count,
                falseNegatives: falseNegatives,
                falsePositives: falsePositives,
                recall: recall,
                precision: precision
            ))

            expectedTotal += expectedKeys.count
            truePositivesTotal += truePositives.count
        }

        let aggregateRecall = expectedTotal == 0
            ? 1.0
            : Double(truePositivesTotal) / Double(expectedTotal)
        // Assertion floor: recall must be 1.0 on the canary. The canary
        // is the smallest, cleanest fixture and contains no macro or
        // cross-language edge cases — anything less than perfect recall
        // here is a regression, not a coverage gap.
        #expect(aggregateRecall == 1.0,
                "canary recall < 1.0 — per-symbol: \(perSymbol.map { "\($0.symbolQuery)=\($0.recall)" }.joined(separator: ", "))")
    }

    // MARK: - Helpers

    private func resolveUSR(
        symbol: GroundTruthSymbol,
        querier: IndexQuerier
    ) throws -> String {
        // Method USRs are resolved through findRefs (IndexStoreDB stores
        // method names in full-selector form); class/protocol USRs land
        // cleanly via findSymbol.
        if symbol.kind.contains("Method") {
            let refs = querier.findRefs(symbolName: symbol.symbolQuery)
            let def = try #require(
                refs.first { $0.roles.contains("definition") },
                "no definition for method \(symbol.symbolQuery)"
            )
            return def.usr
        }

        let candidates = querier.findSymbol(symbolName: symbol.symbolQuery)
        let match = try #require(
            candidates.first { $0.kind == symbol.kind },
            "no \(symbol.kind) candidate for \(symbol.symbolQuery); got \(candidates.map(\.kind))"
        )
        return match.usr
    }
}

// MARK: - Shared fixture

private enum FixtureHolder {
    private nonisolated(unsafe) static var _built: BuiltIndex?
    private static let lock = NSLock()

    static func shared() throws -> BuiltIndex {
        lock.lock()
        defer { lock.unlock() }
        if let built = _built {
            return built
        }
        let built = try FixtureBuilder.buildCanaryIndex()
        _built = built
        return built
    }
}
