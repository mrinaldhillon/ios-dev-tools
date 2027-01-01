import DeviceKit
import DocsKit
import Foundation
import Testing
import XcodeCloudKit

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
]
/// Of the description of one skill or agent, which every session is given: 60, but for the agent that must say when not to use it.
private let descriptionLimits = ["ios-docs/agents/researcher.md": 90]

private let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func words(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

@Test func noTextAnAgentIsGivenIsOverItsLimit() throws {
    let plugins = repository.appending(path: "plugins")
    var found = ["device's server instructions": words(deviceInstructions), "ios-docs' server instructions": words(docsInstructions),
                 "xcode-cloud's server instructions": words(cloudInstructions)]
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
