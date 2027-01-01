import Foundation

/// Answers one of Claude Code's hooks: reads its input on standard input, and prints what `decide` makes of it, its `hookSpecificOutput`,
/// as JSON. Prints nothing where `decide` has no opinion or the input cannot be read: the user's own rules decide then.
public func answerHook(_ decide: ([String: Any]) -> [String: Any]?) {
    if let call = (try? JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile())) as? [String: Any],
       let answer = hookAnswer(decide(call)) {
        print(answer)
    }
}

func hookAnswer(_ output: [String: Any]?) -> String? {
    guard let output, let data = try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": output], options: [.withoutEscapingSlashes, .sortedKeys])
    else { return nil }
    return String(decoding: data, as: UTF8.self)
}
