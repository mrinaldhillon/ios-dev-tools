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
        return (["\(tools.count) tools" + (complete ? "" : ", and DocumentationSearch is not among them: the service may still be starting")]
            + tools.map { tool in
                let scoped = (((tool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])?["workspaceIdentifier"]) != nil
                return (tool["name"] as? String ?? "?") + (scoped ? "  (takes a workspace)" : "")
            }).joined(separator: "\n")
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
