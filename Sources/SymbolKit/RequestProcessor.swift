public import Foundation
public import LanguageServerKit

/// Routes decoded requests to the appropriate query function.
///
/// Keeps an open `IndexQuerier` cached by store path so repeated queries
/// against the same project don't re-open the database each time.
public actor RequestProcessor {
    private var querierCache: [String: IndexQuerier] = [:]
    /// The session's folder: a call that names no project is about the one in it.
    private let sessionDirectory: String?
    /// Where the kept indexes are, and how long an answer waits for one to be
    /// brought up to date. Tests give their own.
    private let keptFolder: String
    private let patience: Duration
    /// The index that this process itself keeps.
    private let here: KeptHere?

    public init(keptFolder: String = Settings.read(ProcessInfo.processInfo.environment).settings.home, patience: Duration = .seconds(3), here: KeptHere? = nil,
                sessionDirectory: String? = nil) {
        self.sessionDirectory = sessionDirectory
        self.keptFolder = keptFolder
        self.here = here
        self.patience = patience
    }

    func handle(_ request: Request) async -> Response {
        var request = request
        do { request.projectPath = try asked(request.projectPath, indexStorePath: request.indexStorePath) } catch { return Response(error: error.localizedDescription) }
        switch request.op {
        case "findRefs":
            return await handleFindRefs(request)
        case "findSymbol":
            return await handleFindSymbol(request)
        case "findDefinition":
            return await handleFindDefinition(request)
        case "findOverrides":
            return await handleFindOverrides(request)
        case "findConformances":
            return await handleFindConformances(request)
        case "blastRadius":
            return await handleBlastRadius(request)
        case "status":
            return await handleStatus(request)
        case "planRename":
            return await handlePlanRename(request)
        default:
            return Response(error: "Unknown op '\(request.op)'")
        }
    }

    // MARK: - findRefs

    private func handleFindRefs(_ request: Request) async -> Response {
        let usr = request.usr.flatMap { $0.isEmpty ? nil : $0 }
        let symbolName = request.symbolName.flatMap { $0.isEmpty ? nil : $0 }
        guard usr != nil || symbolName != nil else {
            return Response(error: "findRefs requires 'symbolName' or 'usr'")
        }
        do {
            let querier = try await makeQuerier(request)
            let asked = usr.map { AskedUSRs(all: [$0], exact: [$0], sdkLeftOut: nil) }
                ?? querier.usrs(asked: symbolName ?? "")
            // The rows of the symbols named exactly as asked come first, so a
            // bare name's functions, matched by their labels, never push a
            // property of that name (or ObjC's `init`) past the rows shown.
            let rows = querier.findRefs(usrs: asked.all, first: asked.exact)
            let occurrences = rows.filter { asked.exact.contains($0.usr) } + rows.filter { !asked.exact.contains($0.usr) }
            var found = Self.naming(stale: querier, Response(occurrences: occurrences))
            found.sdkFunctionsLeftOut = asked.sdkLeftOut
            if let symbolName, occurrences.isEmpty {
                found.staleFiles = Self.changedFiles(mentioning: symbolName, querier: querier, request: request)
            }
            // Name each symbol in the answer, so rows of same-named symbols
            // can be told apart.
            found.symbols = Set(occurrences.map(\.usr)).sorted().compactMap { querier.symbolSummary(usr: $0) }
            if let symbol = found.symbols?.first, found.symbols?.count == 1,
               let root = Coverage.projectRoot(projectPath: request.projectPath, storePath: querier.storePath) {
                // A file with no unit is named by the note on those.
                found.unindexedUses = UnindexedUses.places(of: symbol.usr, named: symbol.name, querier: querier, root: root)
                    .filter { querier.fileState($0.path) != .noUnit }
                    .map { "\(Coverage.relative($0.path, to: root)):\($0.line):\($0.column)" }
            }
            return Self.covering(
                found, querier: querier, request: request, name: symbolName ?? occurrences.first?.symbolName
            )
        } catch {
            return Response(error: error.localizedDescription)
        }
    }

    // MARK: - findSymbol

    private func handleFindSymbol(_ request: Request) async -> Response {
        guard let symbolName = request.symbolName, !symbolName.isEmpty else {
            return Response(error: "findSymbol requires 'symbolName'")
        }
        do {
            let querier = try await makeQuerier(request)
            let answer = querier.findSymbolAnswer(symbolName: symbolName)
            var response = Response(symbols: answer.symbols)
            response.sdkFunctionsLeftOut = answer.sdkLeftOut
            if answer.symbols.isEmpty {
                response.staleFiles = Self.changedFiles(mentioning: symbolName, querier: querier, request: request)
            }
            return response
        } catch {
            return Response(error: error.localizedDescription)
        }
    }

    // MARK: - findDefinition

    private func handleFindDefinition(_ request: Request) async -> Response {
        guard let usr = request.usr, !usr.isEmpty else {
            return Response(error: "findDefinition requires 'usr'")
        }
        do {
            let querier = try await makeQuerier(request)
            let found = querier.findDefinition(usr: usr).map { [$0] } ?? []
            let named = Self.naming(stale: querier, Response(occurrences: found))
            return Self.covering(named, querier: querier, request: request, name: found.first?.symbolName)
        } catch {
            return Response(error: error.localizedDescription)
        }
    }

    // MARK: - findOverrides

    private func handleFindOverrides(_ request: Request) async -> Response {
        guard let usr = request.usr, !usr.isEmpty else {
            return Response(error: "findOverrides requires 'usr'")
        }
        do {
            let querier = try await makeQuerier(request)
            var response = Response(occurrences: querier.findOverrides(usr: usr))
            response.overridden = querier.findOverridden(usr: usr)
            return Self.namingUnread(response, mentioning: usr, querier: querier, request: request)
        } catch {
            return Response(error: error.localizedDescription)
        }
    }

    // MARK: - findConformances

    private func handleFindConformances(_ request: Request) async -> Response {
        guard let usr = request.usr, !usr.isEmpty else {
            return Response(error: "findConformances requires 'usr'")
        }
        do {
            let querier = try await makeQuerier(request)
            let found = querier.findConformances(usr: usr)
            return Self.namingUnread(Response(occurrences: found), mentioning: usr, querier: querier, request: request)
        } catch {
            return Response(error: error.localizedDescription)
        }
    }

    // MARK: - blastRadius

    private func handleBlastRadius(_ request: Request) async -> Response {
        guard let filePath = request.filePath, !filePath.isEmpty else {
            return Response(error: "blastRadius requires 'filePath'")
        }
        do {
            let querier = try await makeQuerier(request)
            let radius = querier.blastRadius(filePath: filePath)
            var response = Response(blastRadius: radius)
            Self.markStale(&response, querier: querier, among: [filePath] + radius.affectedFiles)
            response.askedFileState = "\(querier.fileState(filePath))"
            if let root = Coverage.projectRoot(projectPath: request.projectPath, storePath: querier.storePath) {
                response.uncoveredFiles = querier.uncoveredSources(under: root).map { Coverage.relative($0, to: root) }
                response.askedFileElsewhere = Coverage.elsewhere(filePath, root: root)
            }
            return response
        } catch {
            return Response(error: error.localizedDescription)
        }
    }

    // MARK: - status

    private func handleStatus(_ request: Request) async -> Response {
        do {
            let storePath = try locate(projectPath: request.projectPath, indexStorePath: request.indexStorePath)
            let querier = try await querierForStore(storePath, projectPath: request.projectPath, waits: false)
            var status = querier.status(storePath: storePath)
            status.keptStores = querier.kept?.storePaths ?? []
            status.isKept = querier.kept?.isKept ?? false
            status.sources = querier.sources
            status.additionalStores = querier.stores.dropFirst().map(\.path)
            status.staleRebuiltByPackage = status.staleFiles.filter(querier.rebuiltByPackageOnly)
            let root = Coverage.projectRoot(projectPath: request.projectPath, storePath: storePath)
            status.otherPlatformFiles = querier.otherPlatformFiles(under: root).map { path in
                root.map { Coverage.relative(path, to: $0) } ?? path
            }
            if let root {
                status.projectRoot = root
                status.uncoveredFiles = querier.uncoveredSources(under: root).map { Coverage.relative($0, to: root) }
            }
            return Response(status: status)
        } catch {
            // Surface the real failure rather than a synthetic "fresh
            // empty index": a broken store, missing libIndexStore, or
            // a permissions error would otherwise render identically
            // to a project with zero edits.
            return Response(error: error.localizedDescription)
        }
    }

    /// `response` with the files its occurrences name that changed after
    /// the index last read them.
    private static func naming(stale querier: IndexQuerier, _ response: Response) -> Response {
        var named = response
        markStale(&named, querier: querier, among: (response.occurrences ?? []).map(\.path))
        return named
    }

    /// Set the stale files among `paths`, and which of them only a package's
    /// own build re-indexes.
    private static func markStale(_ response: inout Response, querier: IndexQuerier, among paths: [String]) {
        let stale = querier.staleFiles(among: paths)
        response.staleFiles = stale
        response.staleRebuiltByPackage = stale.filter(querier.rebuiltByPackageOnly)
    }

    /// `response` with the files that mention the symbol `usr` and that the index has
    /// not read as they are, also where nothing was found: one of them can declare
    /// another override of it, or another type that conforms to it.
    private static func namingUnread(
        _ response: Response, mentioning usr: String, querier: IndexQuerier, request: Request
    ) -> Response {
        let name = querier.name(ofUSR: usr)
        var named = naming(stale: querier, response)
        if let name, case let changed = changedFiles(mentioning: name, querier: querier, request: request), !changed.isEmpty {
            named.changedMentioning = changed
            named.uncoveredName = RenamePlanner.baseName(of: name)
        }
        return covering(named, querier: querier, request: request, name: name)
    }

    /// The project's files that changed after the index last read them and mention
    /// `name`, which the index does not have: it can have been added there.
    private static func changedFiles(mentioning name: String, querier: IndexQuerier, request: Request) -> [String] {
        guard let root = Coverage.projectRoot(projectPath: request.projectPath, storePath: querier.storePath) else { return [] }
        return Coverage.files(querier.staleFiles(among: querier.sources(under: root)), mentioning: RenamePlanner.baseName(of: name))
    }

    /// `response` with the files that mention `name` where its uses may be
    /// missing from the answer: files whose code for another platform the
    /// index has not read since they changed, and, when a project root is
    /// known, files the index has no unit for.
    private static func covering(
        _ response: Response, querier: IndexQuerier, request: Request, name: String?
    ) -> Response {
        guard let name, case let base = RenamePlanner.baseName(of: name), !base.isEmpty else { return response }
        let root = Coverage.projectRoot(projectPath: request.projectPath, storePath: querier.storePath)
        let shown: (String) -> String = { path in root.map { Coverage.relative(path, to: $0) } ?? path }
        var covered = response
        let otherPlatform = querier.otherPlatformFiles(under: root, mentioning: base)
        if !otherPlatform.isEmpty {
            covered.otherPlatformFiles = otherPlatform.map(shown)
            covered.uncoveredName = base
        }
        if let root {
            let mentioning = Coverage.files(querier.uncoveredSources(under: root), mentioning: base)
            if !mentioning.isEmpty {
                covered.uncoveredFiles = mentioning.map(shown)
                covered.uncoveredName = base
            }
        }
        return covered
    }

    // MARK: - planRename

    private func handlePlanRename(_ request: Request) async -> Response {
        guard let usr = request.usr, !usr.isEmpty else {
            return Response(error: "planRename requires 'usr'")
        }
        guard let newName = request.newName, !newName.isEmpty else {
            return Response(error: "planRename requires 'newName'")
        }
        do {
            let querier = try await makeQuerier(request)
            let planner = RenamePlanner(querier: querier, isStale: { querier.fileState($0) == .stale })
            let plan = planner.plan(usr: usr, newName: newName)
            if plan.refusal != nil || plan.ranges.isEmpty {
                return Response(renamePlan: plan)
            }
            let staleInPlan = querier.staleFiles(among: plan.ranges.map(\.path))
            let root = Coverage.projectRoot(projectPath: request.projectPath, storePath: querier.storePath)
            let whole = UnindexedUses.adding(to: plan, querier: querier, root: root, sources: planner.sources)
            var response = Self.covering(
                Response(renamePlan: whole), querier: querier, request: request, name: whole.oldName
            )
            if response.uncoveredFiles != nil || response.otherPlatformFiles != nil {
                response.renamePlan = whole.replacingWarnings(whole.warnings + [.usesOutsideIndex])
            }
            response.staleFiles = staleInPlan
            response.staleRebuiltByPackage = staleInPlan.filter(querier.rebuiltByPackageOnly)
            return response
        } catch {
            return Response(error: error.localizedDescription)
        }
    }

    // MARK: - Warm-up

    /// Opens and caches the querier for a project ahead of the first query.
    /// IndexStoreDB init scans the whole DataStore (seconds on a large app);
    /// paid here, it overlaps the model's thinking instead of the first tool
    /// call, which queues behind this on the actor and reuses the result.
    /// Returns false, silently, when there is no index to open.
    @discardableResult
    public func warmUp(indexStorePath: String? = nil) async -> Bool {
        do {
            let projectPath = try asked(nil, indexStorePath: indexStorePath)
            let storePath = try locate(projectPath: projectPath, indexStorePath: indexStorePath)
            _ = try await querierForStore(storePath, projectPath: projectPath, waits: false)
            return true
        } catch {
            return false
        }
    }

    func querierCacheCount() -> Int {
        querierCache.count
    }

    /// Close every index database. Called on normal EOF and from the
    /// SIGINT/SIGTERM handlers in main.swift; idempotent.
    ///
    /// Dropping the queriers closes their IndexStoreDB databases, and a closed
    /// database is moved to `v13/saved` under its `$TMPDIR/xcsym-db-<key>`
    /// folder. The next server start takes `saved` over and imports only the
    /// units that changed, instead of building the database again from the
    /// whole store.
    public func shutdownAll() {
        querierCache.removeAll()
    }
}

// MARK: - Opening the stores

extension RequestProcessor {
    /// The project a call is about: the one it names, else, where it names no index either, the session's.
    private func asked(_ projectPath: String?, indexStorePath: String?) throws -> String? {
        guard projectPath?.isEmpty ?? true, indexStorePath?.isEmpty ?? true, let sessionDirectory else { return projectPath }
        let projects = SessionProject.candidates(near: sessionDirectory).map(\.path)
        guard projects.count < 2 else { throw DerivedDataLocator.LocatorError.severalProjects(projects) }
        return projects.first ?? sessionDirectory
    }

    /// What a call waits for that is the first about a package: its index, which the question starts unless it `asks` for nothing but how
    /// things stand. Nil once all is read, after at most `patience`, and where nobody here makes an index.
    func building(_ projectPath: String?, indexStorePath: String?, asks: Bool) async -> FirstIndex? {
        guard let here, indexStorePath?.isEmpty ?? true, let project = try? asked(projectPath, indexStorePath: nil),
              let root = Coverage.projectRoot(projectPath: project, storePath: "").map(real) else { return nil }
        func hasEntries() -> Bool { (try? locate(projectPath: project, indexStorePath: nil)) != nil }
        // Of a project that Xcode has not indexed the packages' own indexes alone do not answer.
        guard !SessionProject.hasXcodeProject(root) || hasEntries() else { return nil }
        if asks { here.ask(for: root) } else if here.waits(for: root) { return hasEntries() ? nil : FirstIndex(root: root, isAsked: false, hasEntries: false) }
        let end = ContinuousClock.now + patience
        while case let now = here.now, now.building.contains(where: { isIn(root, $0) || isIn($0, root) }) {
            guard asks, ContinuousClock.now < end, !Task.isCancelled else {
                return FirstIndex(root: root, isAsked: true, hasEntries: hasEntries())
            }
            await here.change(since: now.turn, within: end - .now)
        }
        return nil
    }

    private func makeQuerier(_ request: Request) async throws -> IndexQuerier {
        let storePath = try locate(projectPath: request.projectPath, indexStorePath: request.indexStorePath)
        return try await querierForStore(storePath, projectPath: request.projectPath)
    }

    /// The store to open: the one given, else Xcode's for the project, else, where
    /// Xcode has none (a new worktree), the kept index, and for packages without an
    /// Xcode project their own, whoever wrote it.
    private func locate(projectPath: String?, indexStorePath: String?) throws -> String {
        do {
            return try DerivedDataLocator.indexStorePath(projectPath: projectPath, indexStorePath: indexStorePath)
        } catch {
            guard let projectPath, let root = Coverage.projectRoot(projectPath: projectPath, storePath: "") else { throw error }
            let hasProject = SessionProject.hasXcodeProject(root)
            let packages = hasProject ? [] : ProjectFiles(under: root).packages
            if let kept = KeptIndex.find(projectPath: projectPath, root: root, packages: packages, in: keptFolder, here: here) { return kept.storePaths[0] }
            if let store = Coverage.packageStores(of: packages).first { return store }
            let isOwn = sessionDirectory.map(IndexQuerier.canonical) == IndexQuerier.canonical(root)
            guard let missing = MissingIndex(root: root, hasProject: hasProject, packages: packages, keeping: isOwn ? here?.now : nil) else { throw error }
            throw missing
        }
    }

    /// The cached querier for a store, or a new one, with the project's local
    /// package stores and its kept index attached, and every store refreshed
    /// against the sources. While the kept index is being brought up to date, an
    /// answer that `waits` does so for at most `patience`.
    /// Opening awaits the unit reader, and the actor takes other requests
    /// meanwhile, so the cache is checked again before a second querier is
    /// built for the same store.
    private func querierForStore(_ storePath: String, projectPath: String? = nil, waits: Bool = true) async throws -> IndexQuerier {
        let querier: IndexQuerier
        if let cached = querierCache[storePath] {
            querier = cached
        } else {
            let reader = try await UnitReader.open(storePath: storePath, libraryPath: indexStoreLibraryPath())
            if let cached = querierCache[storePath] {
                querier = cached
            } else {
                querier = try IndexQuerier(storePath: storePath, reader: reader)
                querierCache[storePath] = querier
            }
        }
        guard let root = Coverage.projectRoot(projectPath: projectPath, storePath: storePath) else {
            try querier.refresh()
            return querier
        }
        await attachPackageStores(to: querier, under: root)
        let packages = querier.listedPackages
        var kept = KeptIndex.find(projectPath: projectPath, root: root, packages: packages, in: keptFolder, here: here)
        if let kept { await attach(kept.storePaths, to: querier) }
        try querier.refresh(kept: kept)

        let end = ContinuousClock.now + patience
        while waits, !Task.isCancelled, case let awaited = querier.awaited(), !awaited.isEmpty {
            if ContinuousClock.now >= end {
                querier.giveUp(awaited)
                break
            }
            // This process's own keeper says when it has read a file; another's writes it into a file.
            if let here, let turn = kept?.turn { await here.change(since: turn, within: end - .now) } else { try? await Task.sleep(for: .milliseconds(50)) }
            kept = KeptIndex.find(projectPath: projectPath, root: root, packages: packages, in: keptFolder, here: here)
            try querier.refresh(kept: kept)
        }
        return querier
    }

    /// Attach the local package stores under `root`.
    private func attachPackageStores(to querier: IndexQuerier, under root: String) async {
        await attach(Coverage.packageStores(of: querier.listFiles(under: root).packages), to: querier)
    }

    /// Attach those of the stores at `paths` that the querier does not read yet. A
    /// store that cannot be opened is skipped and said on stderr; the answer then
    /// comes from the stores that could.
    private func attach(_ paths: [String], to querier: IndexQuerier) async {
        let attached = Set(querier.stores.map { IndexQuerier.canonical($0.path) })
        for path in paths where !attached.contains(IndexQuerier.canonical(path)) {
            do {
                let reader = try await UnitReader.open(storePath: path, libraryPath: indexStoreLibraryPath())
                try querier.addStore(path: path, reader: reader)
            } catch {
                FileHandle.standardError.write(Data("xcsym: skipping the store \(path): \(error)\n".utf8))
            }
        }
    }
}

/// A package's index that is built for the first time, or will be once it `isAsked` for.
struct FirstIndex {
    let root: String
    let isAsked: Bool
    /// Some of it can be read already.
    let hasEntries: Bool

    private var name: String { (root as NSString).lastPathComponent }

    /// What the answer that could not wait says: of itself, or where there was nothing to read, of the files that have the word `name`.
    func note(mentioning word: String?) -> String {
        guard isAsked else { return "\(name) is not indexed yet: the first question about it, to find_symbol for one, starts that." }
        guard !hasEntries else {
            return "The first index of \(name) is still being built, so symbols and uses can be missing here. Ask again: an answer without this note is from all of it."
        }
        let text = "\(name) had no index, and one is being built since the first question about it: seconds for a small package, minutes for one with large "
            + "dependencies. Ask again."
        guard let word, !word.isEmpty else { return text }
        let found = Coverage.files(ProjectFiles(under: root).sources, mentioning: word).map { Coverage.relative($0, to: root) }
        guard !found.isEmpty else { return text + " Until then: no Swift file here has the word '\(word)'." }
        return text + " Until then: '\(word)' stands in \(found.count) Swift file\(found.count == 1 ? "" : "s"): "
            + found.prefix(20).joined(separator: ", ") + (found.count > 20 ? ", …" : "")
    }
}

/// Why a folder has no index, and what gives it one. Nil where Xcode's own words fit: a project that no session of this process indexes.
private struct MissingIndex: LocalizedError {
    let errorDescription: String?

    /// `keeping`: what the keeper of this process says, for the session's own folder.
    init?(root: String, hasProject: Bool, packages: [String], keeping: (records: [KeptRecord], fault: String?, turn: Int, building: Set<String>)?) {
        let name = (root as NSString).lastPathComponent
        guard hasProject || !packages.isEmpty else {
            errorDescription = "There is no Xcode project and no Swift package in \(root), so there is no index of it. Pass the project to ask as projectPath."
            return
        }
        if hasProject {
            guard let keeping else { return nil }
            errorDescription = "No index of \(name) yet. " + (keeping.fault ?? "This session's server is making it: ask again in a moment.")
            return
        }
        let what = packages == [root] ? "The package \(name) is" : "The packages in \(name) are"
        errorDescription = what + " not indexed yet: " + (keeping.map { $0.fault ?? "no file was read so far, by this session's server or another's. Ask again in a moment." }
            ?? "the first question about it in a session started there starts that, and so does `swift build`.")
    }
}
