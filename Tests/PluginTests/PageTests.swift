import DeviceKit
import DocsKit
import Foundation
import Testing
import ToolKit
import XcodeCloudKit

private let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func text(_ path: String) throws -> String { try String(contentsOf: repository.appending(path: path), encoding: .utf8) }

/// A tool or a setting that its plugin's page in `docs` leaves out is one that nobody finds.
@Test func thePageOnAPluginNamesEachOfItsToolsAndSettings() throws {
    let run: Runner = { _, _ in throw Refusal("no command runs in this test") }
    let tools = ["device": deviceTools(run: run), "ios-docs": docsTools(run: run),
                 "xcode-cloud": cloudTools(settings: KeySettings(keyID: "", issuerID: "", environment: [:]), template: ""),
                 "xcode-bridge": [], "swift-language-server": []]
    let plugins = try FileManager.default.contentsOfDirectory(atPath: repository.appending(path: "plugins").path).filter { !$0.hasPrefix(".") }
    #expect(Set(plugins) == Set(tools.keys))
    for plugin in plugins.sorted() {
        let page = try text("docs/\(plugin).md")
        for tool in tools[plugin] ?? [] {
            let name = try Regex("\\b\(tool.name)\\b")
            #expect(page.contains(name), "docs/\(plugin).md does not name the tool \(tool.name)")
        }
        let manifest = try JSONSerialization.jsonObject(with: Data(text("plugins/\(plugin)/.claude-plugin/plugin.json").utf8)) as? [String: Any]
        for option in (manifest?["userConfig"] as? [String: [String: Any]])?.values.map({ $0["title"] as? String ?? "" }) ?? [] {
            #expect(page.localizedCaseInsensitiveContains(option), "docs/\(plugin).md does not name the setting \(option)")
        }
    }
}
