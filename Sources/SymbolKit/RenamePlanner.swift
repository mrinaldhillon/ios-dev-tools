import Foundation
import IndexStoreDB
import SwiftParser

// MARK: - RenamePlanner
//
// plan(usr:newName:) makes a plan from the index and the source at each place.
// Per-occurrence classification:
//   • old name not at the range  → red-stale (wins over every other tier)
//   • file changed after its unit → red-stale
//   • name that cannot be read there → yellow-disagreement
//   • row the compiler generated, name not there → left out
//   • override / extension / ref → green-indexstore + reason (the override
//     case carries .override or .conformanceWitness depending on the relation)

/// The narrow read-only slice of `IndexQuerier` that `RenamePlanner`
/// exercises. Extracted so tests can substitute a hand-crafted fake
/// for branches (SDK-path refusal, synthesized-symbol refusal) that
/// a real SPM fixture can't reliably produce.
protocol RenamePlannerQueryBackend {
    func findDefinition(usr: String) -> OccurrenceResult?
    func findOverrides(usr: String) -> [OccurrenceResult]
    func findOverridden(usr: String) -> [SymbolResult]
    func memberwiseCalls(ofProperty usr: String) -> [SymbolOccurrence]
    func macroCompanions(ofProperty usr: String) -> [String]
    func codingCounterparts(of usr: String) -> [String]
    func nameIsStored(usr: String) -> Bool
    func isCodingKeyOfCase(usr: String) -> Bool
    func occurrences(ofUSR usr: String, roles: SymbolRole) -> [SymbolOccurrence]
    func writtenColumn(of occurrence: SymbolOccurrence, sources: SourceLines) -> Int?
}

extension IndexQuerier: RenamePlannerQueryBackend {}

struct RenamePlanner {
    let querier: any RenamePlannerQueryBackend
    /// True for a file that changed after the index last read it.
    let isStale: (String) -> Bool
    let isDisabled: Bool
    /// Reads and parses each file once per plan.
    let sources = SourceLines()

    /// `isDisabled` is injectable so tests can exercise the kill-switch
    /// branch without mutating process-global env state.
    init(
        querier: any RenamePlannerQueryBackend,
        isStale: @escaping (String) -> Bool = { _ in false },
        isDisabled: Bool = RenamePlanner.readEnvKillSwitch()
    ) {
        self.querier = querier
        self.isStale = isStale
        self.isDisabled = isDisabled
    }

    static func readEnvKillSwitch() -> Bool {
        ProcessInfo.processInfo.environment["XCSYM_DISABLE_PLAN_RENAME"] == "1"
    }

    func plan(usr: String, newName: String) -> RenamePlan {
        let generatedAt = ISO8601DateFormatter().string(from: Date())
        let freshness = IndexFreshness(staleFiles: 0)

        if let refusal = preconditionRefusal(
            usr: usr, newName: newName, generatedAt: generatedAt, freshness: freshness
        ) {
            return refusal
        }

        // Resolve the definition to derive oldName and detect SDK /
        // synthesized cases. Missing definition refuses rather than
        // emitting an empty plan, so the caller can't read "no ranges"
        // as "nothing to rename" instead of "USR not found."
        guard let def = querier.findDefinition(usr: usr) else {
            return RenamePlan.refused(
                usr: usr, newName: newName,
                generatedAt: generatedAt, indexFreshness: freshness,
                refusal: RefusalReason.usrNotFound(usr: usr).refusal()
            )
        }
        let oldName = def.symbolName

        func made(_ ranges: [RenameRange], allLabelsRead: Bool) -> RenamePlan {
            let staleFiles = Set(ranges.filter { $0.reasons.contains(.fileNewerThanUnit) }.map(\.path))
            return RenamePlan(
                usr: usr,
                oldName: oldName,
                newName: newName,
                generatedAt: generatedAt,
                indexFreshness: IndexFreshness(staleFiles: staleFiles.count),
                ranges: ranges,
                summary: PlanSummary.counting(ranges),
                refusal: nil,
                warnings: (allLabelsRead ? [] : [.callLabelsNotRead]) + (isInUse(newName, in: ranges) ? [.newNameInUse] : [])
            )
        }

        if let refusal = definitionRefusal(
            def: def, usr: usr, newName: newName, generatedAt: generatedAt, freshness: freshness
        ) {
            return refusal
        }

        if let parameter = querier.occurrences(ofUSR: usr, roles: [.definition]).first(where: { $0.symbol.kind == .parameter }) {
            let found = parameterRanges(parameter, name: oldName)
            guard let ranges = found.ranges else {
                return RenamePlan.refused(
                    usr: usr, oldName: oldName, newName: newName,
                    generatedAt: generatedAt, indexFreshness: freshness, refusal: found.refusal.refusal()
                )
            }
            return made(ranges, allLabelsRead: found.allRead)
        }

        let family = overrideFamily(of: usr)
        if let outside = family.outsideProject {
            return RenamePlan.refused(
                usr: usr, oldName: oldName, newName: newName,
                generatedAt: generatedAt, indexFreshness: freshness,
                refusal: RefusalReason.overridesSymbolOutsideProject(name: outside.name, usr: outside.usr).refusal()
            )
        }

        let labels = memberwiseLabels(usrs: family.usrs, name: Self.baseName(of: oldName))
        return made(Self.merged(collectRanges(usrs: family.usrs, oldName: oldName), labels.ranges), allLabelsRead: labels.allRead)
    }

    /// Whether `name` already stands in the code of a file the ranges are in:
    /// it may be another symbol there, which the renamed one would then hide,
    /// clash with or be taken for.
    private func isInUse(_ name: String, in ranges: [RenameRange]) -> Bool {
        Set(ranges.map(\.path)).contains { path in
            guard !sources.mentions(name, path: path).isEmpty else { return false }
            return !path.hasSuffix(".swift") || !sources.words(name, path: path).isEmpty
        }
    }
}

// MARK: - Preconditions + range construction

extension RenamePlanner {
    /// Refuse before definition resolution: env kill-switch and invalid
    /// identifier. Returns the refusal plan, or nil to proceed.
    private func preconditionRefusal(
        usr: String, newName: String, generatedAt: String, freshness: IndexFreshness
    ) -> RenamePlan? {
        if isDisabled {
            return RenamePlan.refused(
                usr: usr, newName: newName,
                generatedAt: generatedAt, indexFreshness: freshness,
                refusal: RefusalReason.disabledByEnv.refusal()
            )
        }
        if let reason = IdentifierValidator.validate(newName) {
            return RenamePlan.refused(
                usr: usr, newName: newName,
                generatedAt: generatedAt, indexFreshness: freshness,
                refusal: RefusalReason.invalidIdentifier(details: reason).refusal()
            )
        }
        return nil
    }

    /// Refuse after definition resolution: SDK-owned or synthesized
    /// symbols. Returns the refusal plan, or nil to proceed.
    private func definitionRefusal(
        def: OccurrenceResult, usr: String, newName: String,
        generatedAt: String, freshness: IndexFreshness
    ) -> RenamePlan? {
        let oldName = def.symbolName
        if let reason = unrenameableReason(usr: usr, name: Self.baseName(of: oldName)) {
            return RenamePlan.refused(
                usr: usr, oldName: oldName, newName: newName,
                generatedAt: generatedAt, indexFreshness: freshness,
                refusal: reason.refusal()
            )
        }
        if Self.isGenerated(def.path) {
            return RenamePlan.refused(
                usr: usr, oldName: oldName, newName: newName,
                generatedAt: generatedAt, indexFreshness: freshness,
                refusal: RefusalReason.generatedSource(path: def.path).refusal()
            )
        }
        if Self.isOutsideProject(def.path) {
            return RenamePlan.refused(
                usr: usr, oldName: oldName, newName: newName,
                generatedAt: generatedAt, indexFreshness: freshness,
                refusal: RefusalReason.sdkSymbolRename(defPath: def.path).refusal()
            )
        }
        if def.path.isEmpty || def.line == 0 {
            return RenamePlan.refused(
                usr: usr, oldName: oldName, newName: newName,
                generatedAt: generatedAt, indexFreshness: freshness,
                refusal: RefusalReason.synthesizedSymbolNotRenameable.refusal()
            )
        }
        return nil
    }

    /// Why no plan can be made for a symbol by what it is: a name that is not
    /// written at its uses (`init`, `subscript`) or takes no identifier in its
    /// place (an operator).
    private func unrenameableReason(usr: String, name: String) -> RefusalReason? {
        let kind = querier.occurrences(ofUSR: usr, roles: [.definition, .declaration]).first?.symbol.kind
        if let kind, Self.namesKnownToCompiler[name]?.contains(kind) == true || querier.isCodingKeyOfCase(usr: usr) {
            return .nameKnownToCompiler(name: name)
        }
        if SourceLines.uncheckable.contains(name) || !SourceLines.isIdentifier(name) {
            return .notAPlainIdentifier(name: name)
        }
        return nil
    }

    /// Names the compiler looks for in a declaration of such a kind, without a
    /// protocol that requires them: of a result builder, a property wrapper, a
    /// string interpolation, `@dynamicCallable`, `@main` and `Codable`
    /// (swift: include/swift/AST/KnownIdentifiers.def).
    private static let namesKnownToCompiler: [String: Set<IndexSymbolKind>] = {
        let builders = [
            "buildBlock", "buildPartialBlock", "buildExpression", "buildOptional", "buildIf", "buildEither", "buildArray",
            "buildLimitedAvailability", "buildFinalResult"
        ]
        var names = Dictionary(uniqueKeysWithValues: (builders + ["main"]).map { ($0, Set([IndexSymbolKind.staticMethod, .classMethod])) })
        for name in ["callAsFunction", "dynamicallyCall", "appendInterpolation"] { names[name] = [.instanceMethod] }
        for name in ["wrappedValue", "projectedValue"] { names[name] = [.instanceProperty] }
        names["CodingKeys"] = [.enum, .struct, .typealias]
        return names
    }()

    /// Every symbol that is renamed with `usr`: what it overrides or
    /// implements, the overrides and implementations of those, a property's
    /// coding key or a key's property, and so on until
    /// none is new. `outsideProject` is one of them the project does not
    /// declare, whose name cannot change.
    private func overrideFamily(of usr: String) -> (usrs: [String], outsideProject: SymbolResult?) {
        var usrs = [usr]
        var visited: Set<String> = [usr]
        var next = 0
        while next < usrs.count {
            let overridden = querier.findOverridden(usr: usrs[next])
            if let outside = overridden.first(where: { $0.definitionPath.map(Self.isOutsideProject) ?? true }) {
                return (usrs, outside)
            }
            let related = overridden.map(\.usr) + querier.findOverrides(usr: usrs[next]).map(\.usr)
                + querier.codingCounterparts(of: usrs[next])
            usrs += related.filter { visited.insert($0).inserted }
            next += 1
        }
        return (usrs, nil)
    }

    /// Collect, dedupe, and order rename ranges for `usrs`. IndexStoreDB
    /// assigns separate USRs to overriding declarations, so each one's
    /// occurrences are visited independently.
    private func collectRanges(usrs: [String], oldName: String) -> [RenameRange] {
        let stored = Set(usrs.filter(querier.nameIsStored(usr:)))

        // Same role set as findRefs so the two tools stay consistent. A
        // macro's `$name` and `_name` keep their first character.
        let roles: SymbolRole = [.definition, .declaration, .reference, .call, .read, .write, .overrideOf]
        let marked = usrs.flatMap(querier.macroCompanions(ofProperty:))
        let occurrences = usrs.flatMap { querier.occurrences(ofUSR: $0, roles: roles) }.map { (occ: $0, mark: 0) }
            + marked.flatMap { querier.occurrences(ofUSR: $0, roles: roles) }.map { (occ: $0, mark: 1) }

        // Dedupe by (path, line, column) — matches findRefs semantics.
        var seen = Set<String>()
        var ranges: [RenameRange] = []
        for (occ, mark) in occurrences {
            guard !occ.location.isSystem else { continue }
            let (path, line) = (occ.location.path, occ.location.line)
            guard let column = mark > 0
                ? occ.location.utf8Column + mark : querier.writtenColumn(of: occ, sources: sources) else { continue }
            let range = buildRange(
                occ: occ, column: column, isMarked: mark > 0, oldName: oldName, isStored: stored.contains(occ.symbol.usr)
            )
            // A use written `Self` follows the type by itself.
            if range.reasons.contains(.nameNotAtRange), !range.reasons.contains(.fileNewerThanUnit),
               sources.holds(name: "Self", path: path, line: line, column: column) == true {
                continue
            }
            // A row the compiler generated (`Self(...)`, a macro call, a class
            // that inherits an implementation) where the name is not written:
            // there is nothing to rename, unless the file has changed since.
            if occ.roles.contains(.implicit), range.reasons.contains(.nameNotAtRange),
               !range.reasons.contains(.fileNewerThanUnit) {
                continue
            }
            guard seen.insert("\(path):\(line):\(column)").inserted else { continue }
            ranges.append(range)
        }

        ranges.sort(by: RenameRange.locationOrder)
        return ranges
    }

    /// The labels of a struct's stored properties at the calls of its
    /// memberwise initializer, read in the source (`SwiftText`): the index
    /// does not always hold them. `allRead` is false when a call could not be
    /// followed to its end.
    private func memberwiseLabels(usrs: [String], name: String) -> (ranges: [RenameRange], allRead: Bool) {
        var ranges: [RenameRange] = []
        var allRead = true
        for call in usrs.flatMap(querier.memberwiseCalls(ofProperty:)) {
            let path = call.location.path
            let stale = isStale(path)
            guard let places = sources.labels(
                name, path: path, line: call.location.line, column: call.location.utf8Column
            ) else {
                allRead = false
                continue
            }
            ranges += places.map { range(of: name, path: path, line: $0.line, column: $0.column, [.memberwiseLabel], isStale: stale) }
        }
        return (ranges, allRead)
    }

    /// A range where the name was read in the source.
    private func range(of name: String, path: String, line: Int, column: Int, _ reasons: [RenameReason], isSure: Bool = true, isStale: Bool) -> RenameRange {
        RenameRange(
            path: path, line: line, column: column, endColumn: column + sources.writtenLength(of: name, path: path, line: line, column: column),
            tier: isStale ? .redStale : isSure ? .greenIndexstore : .yellowDisagreement,
            reasons: reasons + (isStale ? [.fileNewerThanUnit] : []), module: nil, source: isSure ? .indexstore : .text
        )
    }

    /// The places of a parameter's name: in the body and, where it is the label too, in every function of the family and at their calls. No
    /// `ranges` where there is no plan.
    private func parameterRanges(_ parameter: SymbolOccurrence, name: String) -> (ranges: [RenameRange]?, allRead: Bool, refusal: RefusalReason) {
        let place = parameter.location, refused = RefusalReason.localSymbol(name: name)
        func ranges(_ uses: [SourceLines.Use], _ path: String, _ reason: RenameReason) -> [RenameRange] {
            uses.map { range(of: name, path: path, line: $0.line, column: $0.column, $0.isSure ? [reason] : [.notInIndex], isSure: $0.isSure, isStale: isStale(path)) }
        }
        guard sources.holds(name: name, path: place.path, line: place.line, column: place.utf8Column) == true,
              let own = sources.parameter(path: place.path, line: place.line, column: place.utf8Column) else {
            let moved = isStale(place.path) ? [buildRange(occ: parameter, column: place.utf8Column, isMarked: false, oldName: name, isStored: false)] : nil
            return (moved, true, refused)
        }
        guard let named = own.labelOf else { return (ranges(own.uses, place.path, .directReference), true, refused) }

        // The index gives the parameter of a function inside another to the outer one, and has no call of the inner.
        guard let function = parameter.relations.first(where: { $0.roles.contains(.childOf) })?.symbol,
              querier.occurrences(ofUSR: function.usr, roles: [.definition, .declaration]).contains(where: {
                  $0.location.path == place.path && $0.location.line == named.line && $0.location.utf8Column == named.column
              }) else { return (nil, true, refused) }
        // `buildEither(first:)`, `init(wrappedValue:)`: the label is part of what the compiler looks for.
        if let known = [Self.baseName(of: function.name), name].first(where: { Self.namesKnownToCompiler[$0] != nil }),
           known != name || function.kind == .constructor {
            return (nil, true, .nameKnownToCompiler(name: function.name))
        }
        let family = overrideFamily(of: function.usr)
        if let outside = family.outsideProject { return (nil, true, .overridesSymbolOutsideProject(name: outside.name, usr: outside.usr)) }
        var found: [RenameRange] = [], allRead = true
        for occ in family.usrs.flatMap({ querier.occurrences(ofUSR: $0, roles: [.definition, .declaration, .reference, .call, .overrideOf]) })
            where !occ.location.isSystem {
            let isImplicit = occ.roles.contains(.implicit), isDeclared = !occ.roles.isDisjoint(with: [.definition, .declaration])
            // A property wrapper's attribute calls its initializer, in a row of the compiler's own. Nothing is written at the others.
            guard !isImplicit || function.kind == .constructor && !isDeclared else { continue }
            let (path, line, column) = (occ.location.path, occ.location.line, occ.location.utf8Column)
            // A selector takes the label into a word of its own.
            guard path.hasSuffix(".swift") else { return (nil, true, refused) }
            if !isDeclared {
                let labels = sources.labels(name, path: path, line: line, column: column)
                if labels == nil, !isImplicit { allRead = false }
                found += ranges((labels ?? []).map { .init(line: $0.line, column: $0.column, isSure: true) }, path, .directReference)
            } else if let places = sources.places(ofLabel: name, path: path, line: line, column: column) {
                found += ranges(places, path, kindOfUse(occ))
            } else if !isStale(path) { return (nil, true, refused) }
        }
        return (Self.merged([], found), allRead, refused)
    }

    /// A range's place, with links resolved: `/var/...` is `/private/var/...`.
    private static func rangeKey(_ range: RenameRange) -> String {
        "\((range.path as NSString).resolvingSymlinksInPath):\(range.line):\(range.column)"
    }

    /// `ranges` and those of `others` at places it does not have, in order.
    static func merged(_ ranges: [RenameRange], _ others: [RenameRange]) -> [RenameRange] {
        var seen = Set(ranges.map(rangeKey))
        return (ranges + others.filter { seen.insert(rangeKey($0)).inserted }).sorted(by: RenameRange.locationOrder)
    }

    /// `column` is where the name starts, past a macro's mark (`$count`,
    /// `isMarked`) or a module selector.
    private func buildRange(
        occ: SymbolOccurrence, column: Int, isMarked: Bool, oldName: String, isStored: Bool
    ) -> RenameRange {
        let path = occ.location.path
        let line = occ.location.line

        // IndexStoreDB names methods as full selectors ("fetchUser(id:)");
        // the source identifier is just the base name. Strip the
        // argument-label suffix for range-end computation.
        let baseName = Self.baseName(of: occ.symbol.name.isEmpty || isMarked ? oldName : occ.symbol.name)

        // Range end: byte length of the identifier in UTF-8, its backticks
        // included. Unverified for a name that isn't a plain identifier,
        // which gets downgraded to yellow-disagreement.
        let endColumn = column + sources.writtenLength(of: baseName, path: path, line: line, column: column)
        let baseNameIsIdentifier = SourceLines.isIdentifier(baseName)

        var reasons = [kindOfUse(occ)]
        var tier: RenameTier = .greenIndexstore

        if !baseNameIsIdentifier {
            tier = .yellowDisagreement
            reasons.append(.rangeEndComputedUnverified)
        }

        // Swift imports `fetchWithID:` as `fetch(withID:)`, and `@objc(name)`
        // renames for Objective-C: the new name is not simply put in place of
        // the other language's.
        // An Objective-C enum's name is also what Swift leaves out of its
        // cases': `.dark` is `ShadeDark` of `Shade`.
        if baseName != Self.baseName(of: oldName)
            || (occ.roles.contains(.definition) && occ.symbol.kind == .enum && occ.symbol.usr.hasPrefix("c:@E@")) {
            tier = .yellowDisagreement
            reasons.append(.objcBridge)
        }

        // The new name here also changes what is written as data, unless the
        // case has a raw value of its own.
        if isStored, occ.roles.contains(.definition), !(occ.symbol.kind == .enumConstant
            && sources.hasRawValue(path: path, line: line, column: column)) {
            tier = .yellowDisagreement
            reasons.append(.nameIsStored)
        }

        // A file that changed after its unit, or a range whose line no
        // longer holds the old name, is not safe to edit as it stands: red
        // wins over every other tier. Green means the name was read there, so
        // a name that cannot be checked by text (an operator, init, subscript,
        // callAsFunction, a file that cannot be read) is yellow.
        let holds = sources.holds(name: baseName, path: path, line: line, column: column)
        if holds == nil {
            tier = .yellowDisagreement
            reasons.append(.nameNotChecked)
        }
        if isStale(path) {
            tier = .redStale
            reasons.append(.fileNewerThanUnit)
        }
        if Self.isGenerated(path) {
            tier = .redStale
            reasons.append(.generatedSource)
        }
        if holds == false {
            tier = .redStale
            reasons.append(.nameNotAtRange)
        }

        return RenameRange(
            path: path,
            line: line,
            column: column,
            endColumn: endColumn,
            tier: tier,
            reasons: reasons,
            module: nil,
            source: .indexstore
        )
    }

    /// What the occurrence is: a range's first reason. IndexStoreDB uses
    /// .overrideOf for BOTH subclass overrides and protocol-witness
    /// declarations — told apart by the overridden symbol's enclosing kind (see
    /// Queries.findConformances for the authoritative witness pattern).
    private func kindOfUse(_ occ: SymbolOccurrence) -> RenameReason {
        if occ.roles.contains(.overrideOf) {
            return isProtocolWitness(occ) ? .conformanceWitness : .override
        }
        return occ.roles.contains(.extendedBy) ? .extensionMember : .directReference
    }

    /// The name as it is written, without a function's labels ("fetchUser(id:)"
    /// → "fetchUser") or a selector's further parts ("save:completion:" →
    /// "save"). Any other name is returned unchanged.
    static func baseName(of name: String) -> String {
        guard let end = name.firstIndex(where: { $0 == "(" || $0 == ":" }), end != name.startIndex else { return name }
        return String(name[..<end])
    }

    /// True when an `.overrideOf` occurrence is a protocol-conformance
    /// witness rather than a subclass override. Walks the overridden
    /// symbol's definition and checks whether its enclosing type is a
    /// protocol — the same signal `Queries.findConformances` uses.
    private func isProtocolWitness(_ occ: SymbolOccurrence) -> Bool {
        for relation in occ.relations where relation.roles.contains(.overrideOf) {
            let overriddenUSR = relation.symbol.usr
            let defs = querier.occurrences(ofUSR: overriddenUSR, roles: [.definition])
            for def in defs {
                for parent in def.relations where parent.roles.contains(.childOf) {
                    if parent.symbol.kind == .protocol {
                        return true
                    }
                }
            }
        }
        return false
    }

    /// A file the build writes, and writes again: an edit there does not last.
    static func isGenerated(_ path: String) -> Bool {
        [
            "/DerivedSources/", "/Intermediates.noindex/", "/BuildToolPluginIntermediates/",
            // What build plugins write: SwiftPM's folder, and Xcode's.
            "/plugins/outputs/", "/SourcePackages/plugins/"
        ].contains(where: path.contains)
    }

    /// The SDK's, or a dependency's: SwiftPM and Xcode build those from source,
    /// and index them, in a checkout that is fetched again.
    static func isOutsideProject(_ path: String) -> Bool {
        isSDKPath(path) || ["/.build/", "/SourcePackages/"].contains { folder in
            ["checkouts/", "registry/"].contains { path.contains(folder + $0) }
        }
    }

    /// Heuristic match for Xcode toolchain / SDK / user-toolchain paths.
    /// Internal so tests can exercise the classification without
    /// arranging a real SDK-resolved USR. Covers the common cases.
    static func isSDKPath(_ path: String) -> Bool {
        let prefixes = [
            "/Applications/Xcode.app/",
            "/Applications/Xcode-beta.app/",
            "/Library/Developer/CommandLineTools/"
        ]
        let infixes = [
            "/XcodeDefault.xctoolchain/",
            "/usr/lib/swift/",
            "/.sdk/",
            // User-installed toolchains — swift.org installer drops
            // these under ~/Library/Developer/Toolchains; swiftly
            // manages its own toolchain tree under ~/.swiftly.
            "/Library/Developer/Toolchains/",
            "/.swiftly/toolchains/"
        ]
        if prefixes.contains(where: path.hasPrefix) {
            return true
        }
        if infixes.contains(where: path.contains) {
            return true
        }
        return false
    }
}

// MARK: - Plan + range value types (Codable for JSON emission)

struct RenamePlan: Codable {
    let usr: String
    let oldName: String
    let newName: String
    let generatedAt: String
    let indexFreshness: IndexFreshness
    let ranges: [RenameRange]
    let summary: PlanSummary
    let refusal: Refusal?
    let warnings: [RenameWarning]
    /// True when `ranges` has been capped below the caller's
    /// `maxRanges`. `summary` still counts every range the planner
    /// produced; consumers driving Edit calls need to re-invoke with a
    /// larger cap to see the rest.
    let truncated: Bool

    init(
        usr: String,
        oldName: String,
        newName: String,
        generatedAt: String,
        indexFreshness: IndexFreshness,
        ranges: [RenameRange],
        summary: PlanSummary,
        refusal: Refusal?,
        warnings: [RenameWarning],
        truncated: Bool = false
    ) {
        self.usr = usr
        self.oldName = oldName
        self.newName = newName
        self.generatedAt = generatedAt
        self.indexFreshness = indexFreshness
        self.ranges = ranges
        self.summary = summary
        self.refusal = refusal
        self.warnings = warnings
        self.truncated = truncated
    }

    static func refused(
        usr: String,
        oldName: String = "",
        newName: String,
        generatedAt: String,
        indexFreshness: IndexFreshness,
        refusal: Refusal
    ) -> RenamePlan {
        RenamePlan(
            usr: usr,
            oldName: oldName,
            newName: newName,
            generatedAt: generatedAt,
            indexFreshness: indexFreshness,
            ranges: [],
            summary: .zero,
            refusal: refusal,
            warnings: []
        )
    }

    /// Return a copy with `ranges` (and recomputed `summary`) replaced.
    func replacingRanges(_ newRanges: [RenameRange], warnings newWarnings: [RenameWarning]) -> RenamePlan {
        RenamePlan(
            usr: usr,
            oldName: oldName,
            newName: newName,
            generatedAt: generatedAt,
            indexFreshness: indexFreshness,
            ranges: newRanges,
            summary: PlanSummary.counting(newRanges),
            refusal: refusal,
            warnings: newWarnings,
            truncated: truncated
        )
    }

    /// Return a copy with only `warnings` replaced.
    func replacingWarnings(_ newWarnings: [RenameWarning]) -> RenamePlan {
        RenamePlan(
            usr: usr,
            oldName: oldName,
            newName: newName,
            generatedAt: generatedAt,
            indexFreshness: indexFreshness,
            ranges: ranges,
            summary: summary,
            refusal: refusal,
            warnings: newWarnings,
            truncated: truncated
        )
    }

    /// Return a copy of this plan with `ranges` capped at `limit`.
    /// Leaves `summary` untouched so consumers see the real totals.
    func capped(at limit: Int) -> RenamePlan {
        guard ranges.count > limit else { return self }
        return RenamePlan(
            usr: usr,
            oldName: oldName,
            newName: newName,
            generatedAt: generatedAt,
            indexFreshness: indexFreshness,
            ranges: Array(ranges.prefix(limit)),
            summary: summary,
            refusal: refusal,
            warnings: warnings,
            truncated: true
        )
    }
}

struct IndexFreshness: Codable {
    /// Files among the plan's ranges that changed after the index last read
    /// them; their ranges are red with `file_newer_than_unit`.
    let staleFiles: Int
}

/// `column` and `endColumn` are 1-indexed UTF-8 byte columns. The range covers a name's backticks, so the new name replaces it whole.
struct RenameRange: Codable {
    let path: String
    let line: Int
    let column: Int
    let endColumn: Int
    let tier: RenameTier
    let reasons: [RenameReason]
    let module: String?
    let source: OccurrenceSource

    /// Stable ordering for plan output: by path, then line, then column.
    static func locationOrder(_ lhs: RenameRange, _ rhs: RenameRange) -> Bool {
        if lhs.path != rhs.path {
            return lhs.path < rhs.path
        }
        if lhs.line != rhs.line {
            return lhs.line < rhs.line
        }
        return lhs.column < rhs.column
    }
}

enum RenameTier: String, Codable {
    case greenIndexstore = "green-indexstore"
    case yellowDisagreement = "yellow-disagreement"
    case redStale = "red-stale"
}

/// Typed codes for the `warnings` field on a plan. Keeping the raw
/// values in sync with docs/xcsym.md, "Warnings", is a
/// compile-time contract now that `RenamePlan.warnings` is
/// `[RenameWarning]` instead of `[String]`.
enum RenameWarning: String, Codable, Equatable {
    /// The old name appears in Swift files the index has no unit for; the
    /// plan cannot include uses there.
    case usesOutsideIndex = "uses_outside_index"
    /// A call of the memberwise initializer could not be read to its end, so
    /// the property's label there may be missing from the plan.
    case callLabelsNotRead = "call_labels_not_read"
    /// The new name already stands in a file the plan edits.
    case newNameInUse = "new_name_in_use"
}

enum RenameReason: String, Codable {
    case directReference = "direct_reference"
    case override
    case conformanceWitness = "conformance_witness"
    case extensionMember = "extension_member"
    case memberwiseLabel = "memberwise_label"
    case nameIsStored = "name_is_stored"
    case notInIndex = "not_in_index"
    case generatedSource = "generated_source"
    case objcBridge = "objc_bridge"
    case fileNewerThanUnit = "file_newer_than_unit"
    case nameNotAtRange = "name_not_at_range"
    case nameNotChecked = "name_not_checked"
    case sdkSymbol = "sdk_symbol"
    case rangeEndComputedUnverified = "range_end_computed_unverified"
    case synthesizedSymbol = "synthesized_symbol"
}

enum OccurrenceSource: String, Codable {
    case indexstore
    case text
}

struct PlanSummary: Codable {
    let greenIndexstore: Int
    let yellowDisagreement: Int
    let redStale: Int

    static let zero = PlanSummary(
        greenIndexstore: 0, yellowDisagreement: 0, redStale: 0
    )

    static func counting(_ ranges: [RenameRange]) -> PlanSummary {
        var indexstore = 0, disagreement = 0, stale = 0
        for range in ranges {
            switch range.tier {
            case .greenIndexstore: indexstore += 1
            case .yellowDisagreement: disagreement += 1
            case .redStale: stale += 1
            }
        }
        return PlanSummary(
            greenIndexstore: indexstore,
            yellowDisagreement: disagreement,
            redStale: stale
        )
    }

    enum CodingKeys: String, CodingKey {
        case greenIndexstore = "green_indexstore"
        case yellowDisagreement = "yellow_disagreement"
        case redStale = "red_stale"
    }
}

// MARK: - Identifier validation

enum IdentifierValidator {
    /// Returns nil if `name` can be put in place of another name as it is,
    /// otherwise a short human-readable reason suitable for the refusal
    /// message. The Swift parser decides what an identifier is. Names it takes
    /// that are written with a mark (backticks, a macro's `$`) are not plain
    /// ones, and a call of `await` reads as the keyword.
    static func validate(_ name: String) -> String? {
        if name.isEmpty {
            return "empty identifier"
        }
        if let mark = name.first(where: { $0 == "`" || $0 == "$" }) {
            return "'\(mark)' is not valid in an identifier"
        }
        guard name != "await", name.isValidSwiftIdentifier(for: .variableName) else {
            return "'\(name)' is a Swift keyword, or not an identifier"
        }
        return nil
    }
}
