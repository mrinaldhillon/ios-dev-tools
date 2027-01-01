import Foundation
import Testing
@testable import ToolKit

@Test func aHookIsAnsweredInJSONOrNotAtAll() throws {
    let answer = try #require(hookAnswer(["permissionDecision": "allow", "permissionDecisionReason": "it reads \"A/B.swift\""]))
    let read = try JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: [String: String]]
    #expect(read == ["hookSpecificOutput": ["permissionDecision": "allow", "permissionDecisionReason": "it reads \"A/B.swift\""]])
    #expect(hookAnswer(nil) == nil)
}
