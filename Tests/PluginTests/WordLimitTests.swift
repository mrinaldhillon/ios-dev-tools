import DeviceKit
import DocsKit
import Foundation
import LanguageServerKit
import Testing
import ToolKit
import XcodeCloudKit
import XcodeKit

/// The most words each text that a plugin puts before an agent may have. Every project that installs the plugin pays for
/// them, in every session or whenever a skill loads. Raised only on the owner's word: a text that is too long is made
/// shorter, or its reasons go where CLAUDE.md says.
private let limits: [String: Int] = [
    // Loaded when needed.
    "device/skills/drive-app/SKILL.md": 480,
    "ios-docs/agents/researcher.md": 700,
    "ios-docs/skills/api-facts/SKILL.md": 760,
    "swift-language-server/skills/swift-lsp-tool/SKILL.md": 420,
    "xcode-bridge/skills/xcode-tools/SKILL.md": 480,
    "xcode-bridge/skills/xcode-tools/references/device-interaction.md": 330,
    // In every session.
    "device's server instructions": 260,
    "ios-docs' server instructions": 300,
    "xcode-cloud's server instructions": 120,
    "swift-language-server's server instructions": 100,
    "xcode-bridge's added instructions": 70,
    // The descriptions of a server's tools together, each with its arguments': Claude Code holds them back until a tool is
    // looked for, and then they are read whole.
    "device's tool descriptions": 2200,
    "ios-docs' tool descriptions": 1050,
    "swift-language-server's tool descriptions": 80,
    "xcode-cloud's tool descriptions": 210,
]

/// A tool's description and each of its arguments' descriptions, in words.
private func described(_ tools: [Tool]) -> Int {
    tools.reduce(0) { sum, tool in
        let arguments = (tool.inputSchema["properties"] as? [String: [String: Any]] ?? [:]).values.compactMap { $0["description"] as? String }
        return sum + words(tool.description) + arguments.reduce(0) { $0 + words($1) }
    }
}
/// Of the description of one skill or agent, which every session is given: 60, but for the agent that must say when not to use it.
private let descriptionLimits = ["ios-docs/agents/researcher.md": 90]

private let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func words(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

@Test func noTextAnAgentIsGivenIsOverItsLimit() throws {
    let plugins = repository.appending(path: "plugins")
    var found = ["device's server instructions": words(deviceInstructions), "ios-docs' server instructions": words(docsInstructions),
                 "xcode-cloud's server instructions": words(cloudInstructions),
"swift-language-server's server instructions": 0,
                 "xcode-bridge's added instructions": words(bridgeInstructions(opens: true))]
    let run: Runner = { _, _ in throw Refusal("no command runs in this test") }
    var packages = Settings()
    packages.appFiles = false
    // The longer of its two forms: with app files on it says less.
    found["swift-language-server's server instructions"] = max(words(lspInstructions(settings: Settings())), words(lspInstructions(settings: packages)))
    found["device's tool descriptions"] = described(deviceTools(run: run))
    found["ios-docs' tool descriptions"] = described(docsTools(run: run))
    found["swift-language-server's tool descriptions"] = max(described(lspTools(settings: Settings(), run: run)), described(lspTools(settings: packages, run: run)))
    found["xcode-cloud's tool descriptions"] = described(cloudTools(settings: KeySettings(keyID: "", issuerID: "", environment: [:]), template: ""))
    for name in FileManager.default.enumerator(atPath: plugins.path)?.compactMap({ $0 as? String }) ?? []
    where name.hasSuffix(".md") && name.contains(/\/(skills|agents|commands)\//) {
        let text = try String(contentsOf: plugins.appending(path: name), encoding: .utf8)
        found[name] = words(text)
        if let description = text.firstMatch(of: /(?m)^description: (.*)$/)?.1 {
            #expect(words(String(description)) <= descriptionLimits[name] ?? 60, "the description of \(name)")
        }
    }
    #expect(found.count >= limits.count)
    for (name, count) in found.sorted(by: { $0.key < $1.key }) {
        let limit = limits[name]
        #expect(limit != nil && count <= limit!, "\(name): \(count) words, \(limit.map { "limit \($0)" } ?? "and no limit covers it")")
    }
}
