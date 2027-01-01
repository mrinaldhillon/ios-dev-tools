import Foundation
import Testing
@testable import LanguageServerKit

@Test func issuesNeedsNoQuestionUnlessTheProjectNamesAProgramForTheServer() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ios-lsp-leave-\(UUID().uuidString)")
    let sources = root.appendingPathComponent("Kit/Sources")
    try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func decision() -> String? {
        issuesDecision(["cwd": root.path, "tool_input": ["files": ["Kit/Sources/A.swift"]]])?["permissionDecision"] as? String
    }
    #expect(decision() == "allow")
    try Data("{}".utf8).write(to: root.appendingPathComponent("Kit/buildServer.json"))
    #expect(decision() == nil)
}
