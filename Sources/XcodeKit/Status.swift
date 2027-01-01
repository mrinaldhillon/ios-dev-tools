import Foundation
import ToolKit

extension XcodeTools {
    /// The tools the bridge serves. `DocumentationSearch` has been seen missing for seconds after
    /// the service starts, so a list without it is asked for again, a few times.
    public func toolList() throws -> String {
        var tools: [[String: Any]] = []
        for attempt in 1...6 {
            let session = try connect()
            defer { session.close() }
            try session.start(as: "ios-xcode", timeout: 30)
            tools = try session.tools(timeout: 30)
            if tools.contains(where: { $0["name"] as? String == "DocumentationSearch" }) {
                _ = try? learnScopedTools(from: session)
                break
            }
            if attempt < 6 { pause(3) }
        }
        let complete = tools.contains { $0["name"] as? String == "DocumentationSearch" }
        let changes = complete ? changedSinceTheLastXcode(tools) : []
        return (["\(tools.count) tools" + (complete ? "" : ", and DocumentationSearch is not among them: the service may still be starting")]
            + tools.map { tool in
                let scoped = (((tool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])?["workspaceIdentifier"]) != nil
                return (tool["name"] as? String ?? "?") + (scoped ? "  (takes a workspace)" : "")
            } + changes).joined(separator: "\n")
    }

    /// What an Xcode update changed in Apple's tools: the list of this build is kept, and compared with that of the newest other build.
    private func changedSinceTheLastXcode(_ tools: [[String: Any]]) -> [String] {
        guard let build = xcodeBuild() else { return [] }
        struct Known: Codable { var takes: [String], said: String }
        var now: [String: Known] = [:]
        for tool in tools {
            let takes = ((tool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])?.keys.sorted() ?? []
            now[tool["name"] as? String ?? "?"] = Known(takes: takes, said: (tool["description"] as? String ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " "))
        }
        let files = FileManager.default, own = "catalog-\(build).json"
        try? files.createDirectory(atPath: home, withIntermediateDirectories: true)
        try? JSONEncoder().encode(now).write(to: URL(fileURLWithPath: home + "/" + own), options: .atomic)
        func written(_ name: String) -> Date { (try? files.attributesOfItem(atPath: home + "/" + name))?[.modificationDate] as? Date ?? .distantPast }
        guard let last = ((try? files.contentsOfDirectory(atPath: home)) ?? []).filter({ $0.hasPrefix("catalog-") && $0 != own }).max(by: { written($0) < written($1) }),
              let before = files.contents(atPath: home + "/" + last).flatMap({ try? JSONDecoder().decode([String: Known].self, from: $0) }) else { return [] }
        var lines: [String] = []
        let new = now.filter { before[$0.key] == nil }.sorted { $0.key < $1.key }
        for (name, tool) in new {
            lines.append("  new: \(name)" + (tool.takes.isEmpty ? "" : " (takes \(tool.takes.joined(separator: ", ")))") + (readingTools.contains(name) ? "" : ", which the plugin does not mark as only reading"))
        }
        let gone = before.keys.filter { now[$0] == nil }.sorted()
        if !gone.isEmpty { lines.append("  gone: \(gone.joined(separator: ", "))") }
        for (name, tool) in now.sorted(by: { $0.key < $1.key }) {
            guard let old = before[name] else { continue }
            let more = tool.takes.filter { !old.takes.contains($0) }, fewer = old.takes.filter { !tool.takes.contains($0) }
            if !more.isEmpty { lines.append("  \(name) also takes \(more.joined(separator: ", "))") }
            if !fewer.isEmpty { lines.append("  \(name) no longer takes \(fewer.joined(separator: ", "))") }
            if old.said != tool.said { lines.append("  \(name) is described in other words") }
        }
        return ["Since Xcode \(last.dropFirst("catalog-".count).dropLast(".json".count)):"] + (lines.isEmpty ? ["  nothing changed"] : lines)
    }

    /// One screen: what is set up, what is not, and what to do about each fault.
    public func status(in directory: String) -> String {
        var lines: [String] = []
        let build = xcodeBuild()
        lines.append("Xcode: " + (build.map { "build \($0), at \((try? developerDirectory()) ?? "?")" } ?? "none selected. Fix: sudo xcode-select -s /Applications/Xcode.app"))
        var service: ServiceStatus?
        do {
            service = try serviceStatus()
            lines.append("headless mode: " + (service!.enabled ? "on" : "off. Fix, once, in a terminal: sudo xcrun mcp-server enable"))
            let pids = (try? servicePIDs()) ?? []
            lines.append("service: " + (pids.isEmpty ? "not running. It starts with the first session, or with: ios-xcode open"
                : pids.count == 1 ? "running, process \(pids[0])" : "\(pids.count) processes, where one is expected. Fix: xcrun mcp-server stop"))
        } catch {
            lines.append("service: \(error)")
        }
        if let workspace = findWorkspace(from: directory, environment: environment), !isFolder(workspace) {
            lines.append("this project's workspace: IOS_XCODE_WORKSPACE names \(workspace), which is not there. Fix: correct it or unset it")
        } else if let workspace = findWorkspace(from: directory, environment: environment) {
            let open = service?.open.contains { real($0) == real(workspace) } ?? false
            lines.append("this project's workspace: \(workspace)")
            // Asked only of a service that runs: asking starts one.
            let held = service?.running == true ? (try? reachable(timeout: lookupTimeout)).flatMap { identifier(of: workspace, in: $0) } : nil
            if let held, isWindow(held) {
                lines.append("open in Xcode.app: yes, so not usable from here. Fix: close its window there, then ios-xcode open")
            } else {
                lines.append("open in the service: " + (open ? "yes" : "no. Fix: ios-xcode open"))
            }
            if let held, !isWindow(held), let session = try? connect() {
                defer { session.close() }
                try? session.start(as: "ios-xcode", timeout: lookupTimeout)
                for package in packages(of: workspace) where (try? knows(package.name + "/Package.swift", as: held, in: session)) == false {
                    lines.append("package: " + missing(package, from: workspace))
                }
            }
            if let last = try? String(contentsOfFile: resultFile(for: workspace), encoding: .utf8) {
                lines.append("last background open: " + last.split(separator: "\n").suffix(2).joined(separator: "; "))
            }
        } else {
            lines.append("this project's workspace: none found at \(repositoryRoot(of: directory)), nor in the folders from there down to this one. "
                + "Fix: run from the project's folder, or set IOS_XCODE_WORKSPACE to the .xcworkspace, the .xcodeproj or the package's folder")
        }
        lines.append("guard: " + (environment["IOS_XCODE_GUARD"] == "0" ? "off (IOS_XCODE_GUARD=0)"
            : rememberedScopedTools().map { "on; \($0.count) of this Xcode's tools take a workspace" }
            ?? "on; it asks the bridge which tools take a workspace at its first call"))
        let skills = skillsInstalled()
        let stale = skills.filter { $0.build != build }.map(\.name)
        lines.append("Xcode's skills installed: \(skills.count)"
            + (stale.isEmpty ? "" : "; \(stale.count) are from another Xcode build. Fix: ios-xcode skills refresh"))
        lines.append("state: \(home)")
        return lines.joined(separator: "\n")
    }
}
