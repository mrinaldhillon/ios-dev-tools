import Foundation
import LanguageServerKit
import SwiftBuild
import ToolKit

/// Asks the build service inside the installed Xcode, through Apple's own library for it. The service is one process that
/// keeps the project loaded, so a question costs what changed and not a new start.
actor XcodeBuild: BuildSystem {
    private let app: AppFiles, run: Runner
    private var service: SWBBuildService?
    private var loaded: Loaded?

    /// The project as the service holds it.
    private struct Loaded {
        var session: SWBBuildServiceSession
        var request: SWBBuildRequest
        /// The service's plan of the build: which file is compiled how. A build that names it is not planned again.
        var plan: SWBBuildDescriptionID
        /// The plan's own identifier of each target, by Xcode's.
        var targets: [String: SWBConfiguredTargetIdentifier]
        /// Each source file as the service spells it, by its real path: they differ where the project goes through a link.
        var paths: [String: AbsolutePath]
        var described: Described
    }

    init(_ app: AppFiles, run: @escaping Runner = SystemCommand.run) {
        self.app = app
        self.run = run
    }

    // MARK: What the project holds

    func describe() async throws -> Described {
        let project = try app.read(run: run).project
        do { return try await load(project) } catch {
            // Without a project to go on answering for, the service has no use, and the next reading starts one.
            if loaded == nil { await close() }
            throw error
        }
    }

    private func load(_ project: XcodeProject) async throws -> Described {
        let session = try await session()
        try await session.loadWorkspace(containerPath: app.dump)
        try await session.setSystemInfo(.default())

        var request = SWBBuildRequest()
        request.parameters.action = "indexbuild"
        request.parameters.configurationName = project.configuration
        request.parameters.activeRunDestination = SWBRunDestinationInfo(platform: app.platform.name, sdk: app.platform.name, sdkVariant: nil, targetArchitecture: "arm64",
                                                                        supportedArchitectures: ["arm64"], disableOnlyActiveArch: false)
        // As in Xcode's DerivedData: an index builds beside the products of a build, and into none of them.
        let index = app.derived + "/Index.noindex", build = app.derived + "/Build"
        request.parameters.arenaInfo = SWBArenaInfo(
            derivedDataPath: app.derived, buildProductsPath: index + "/Build/Products", buildIntermediatesPath: index + "/Build/Intermediates.noindex",
            pchPath: index + "/Build/Intermediates.noindex/PrecompiledHeaders", indexRegularBuildProductsPath: build + "/Products",
            indexRegularBuildIntermediatesPath: build + "/Intermediates.noindex", indexPCHPath: index + "/PrecompiledHeaders",
            indexDataStoreFolderPath: app.store, indexEnableDataStore: true)
        var overrides = SWBSettingsTable()
        overrides.set(value: "YES", for: "ONLY_ACTIVE_ARCH")
        overrides.set(value: app.modules, for: "MODULE_CACHE_DIR")
        request.parameters.overrides.commandLine = overrides
        request.buildCommand = .prepareForIndexing(buildOnlyTheseTargets: nil, enableIndexBuildArena: true)
        request.enableIndexBuildArena = true
        request.continueBuildingAfterErrors = true
        request.useImplicitDependencies = true
        for target in project.targets { request.add(target: SWBConfiguredTarget(guid: target)) }

        let plan = try await plan(request, in: session)
        request.buildDescriptionID = plan.rawValue
        // One target can stand in the plan more than once, as when a macro and the app both use it: the service says which is the index's.
        let names = Dictionary(grouping: try await session.configuredTargets(buildDescription: plan, buildRequest: request)) { $0.identifier.targetGUID.rawValue }
        let chosen = try await session.selectConfiguredTargetsForIndex(targets: project.targets.filter { names[$0] != nil }.map { SWBTargetGUID(rawValue: $0) }, buildDescription: plan, buildRequest: request)
        let targets = Dictionary(uniqueKeysWithValues: chosen.map { ($0.targetGUID.rawValue, $0) })
        let sources = try await session.sources(of: chosen, buildDescription: plan, buildRequest: request)
        let graph = try await session.computeDependencyGraph(targetGUIDs: project.targets.map { SWBTargetGUID(rawValue: $0) }, buildParameters: request.parameters, includeImplicitDependencies: true)

        var described = Described(), paths: [String: AbsolutePath] = [:]
        for item in sources {
            let id = item.configuredTarget.targetGUID.rawValue
            var target = Described.Target(id: id, name: names[id]?.first?.name ?? id)
            for file in item.sourceFiles {
                guard let output = file.indexOutputPath else { continue }
                let place = real(file.path.pathString)
                target.files[place] = output
                paths[place] = file.path
            }
            if !target.files.isEmpty { described.targets.append(target) }
        }
        described.connect(Dictionary(uniqueKeysWithValues: graph.map { ($0.key.rawValue, $0.value.map(\.rawValue)) }), variants: project.variants)
        described.configuration = project.configuration
        guard !described.targets.isEmpty else { throw Refusal("Xcode names no source file of \(app.project)") }
        if let before = loaded { await before.session.releaseBuildDescription(id: before.plan) }
        loaded = Loaded(session: session, request: request, plan: plan, targets: targets, paths: paths, described: described)
        return described
    }

    private func session() async throws -> SWBBuildServiceSession {
        if let loaded, service?.terminated == false { return loaded.session }
        await close()
        let selected = try run(["/usr/bin/xcode-select", "-p"], 10).text.trimmingCharacters(in: .whitespacesAndNewlines)
        let bundle = (selected as NSString).deletingLastPathComponent + "/SharedFrameworks/SwiftBuild.framework/Versions/A/PlugIns/SWBBuildService.bundle"
        guard FileManager.default.fileExists(atPath: bundle) else { throw Refusal("no build service at \(bundle). Fix: sudo xcode-select -s /Applications/Xcode.app") }
        let service = try await SWBBuildService(connectionMode: .outOfProcess, serviceBundleURL: URL(fileURLWithPath: bundle))
        self.service = service
        let (made, said) = await service.createSession(name: "ios-lsp", cachePath: nil, inferiorProductsPath: nil, environment: nil)
        do { return try made.get() } catch {
            throw Refusal("Xcode's build service opened no session: \((said.map(\.message) + ["\(error)"]).joined(separator: "; "))")
        }
    }

    private func plan(_ request: SWBBuildRequest, in session: SWBBuildServiceSession) async throws -> SWBBuildDescriptionID {
        let operation = try await session.createBuildOperationForBuildDescriptionOnly(request: request, delegate: Unasked(), retainBuildDescription: true)
        var plan: String?, errors: [String] = []
        for await event in try await operation.start() {
            if case .reportBuildDescription(let info) = event { plan = info.buildDescriptionID }
            errors += event.errors
        }
        guard let plan else { throw Refusal("Xcode's build service made no plan of \(app.project): \(errors.isEmpty ? "it said nothing" : errors.joined(separator: "\n"))") }
        return SWBBuildDescriptionID(plan)
    }

    // MARK: A file, and the modules

    func arguments(of path: String, in target: String) async throws -> [String]? {
        guard let loaded, let id = loaded.targets[target], loaded.described.targets.first(where: { $0.id == target })?.files[path] != nil, let file = loaded.paths[path] else { return nil }
        return try await loaded.session.indexCompilerArguments(of: file, in: id, buildDescription: loaded.plan, buildRequest: loaded.request)
    }

    func prepare(_ targets: [String]) async throws -> String? {
        guard let loaded else { return "Xcode has not said what \(app.project) holds" }
        var request = loaded.request
        request.buildCommand = .prepareForIndexing(buildOnlyTheseTargets: targets, enableIndexBuildArena: true)
        let operation = try await loaded.session.createBuildOperation(request: request, delegate: Unasked())
        var errors: [String] = [], result = "it did not end"
        for await event in try await operation.start() {
            errors += event.errors
            if case .buildCompleted(let info) = event { result = info.result.rawValue }
        }
        await operation.waitForCompletion()
        if result == "ok" { return nil }
        return errors.isEmpty ? "the build of the modules ended as: \(result)" : errors.prefix(20).joined(separator: "\n")
    }

    func close() async {
        try? await loaded?.session.close()
        await service?.close()
        loaded = nil
        service = nil
    }
}

private extension SwiftBuildMessage {
    var errors: [String] {
        guard case .diagnostic(let info) = self, info.kind == .error else { return [] }
        let message = String(info.message.prefix(400))
        guard case .path(let path, let place) = info.location else { return [message] }
        guard case .textual(let line, let column) = place else { return ["\(path): \(message)"] }
        return ["\(path):\(line):\(column ?? 0): \(message)"]
    }
}

/// An index build signs nothing, and leaves it to the service to run its tools.
private struct Unasked: SWBPlanningOperationDelegate, Sendable {
    func provisioningTaskInputs(targetGUID: String, provisioningSourceData: SWBProvisioningTaskInputsSourceData) async -> SWBProvisioningTaskInputs { SWBProvisioningTaskInputs() }
    func executeExternalTool(commandLine: [String], workingDirectory: String?, environment: [String: String]) async throws -> SWBExternalToolResult { .deferred }
}

private extension Platform {
    var name: String {
        switch self {
        case .iphone: "iphoneos"
        case .simulator: "iphonesimulator"
        case .mac: "macosx"
        }
    }
}
