public import Foundation

/// Answers one of Claude Code's hooks: reads its input on standard input, and prints what `decide` makes of it, its `hookSpecificOutput`,
/// as JSON. Prints nothing where `decide` has no opinion or the input cannot be read: the user's own rules decide then. Input that `isMeant`
/// turns away is not read any further.
public func answerHook(_ decide: ([String: Any]) -> [String: Any]?, where isMeant: (Data) -> Bool = { _ in true }) {
    if case let input = FileHandle.standardInput.readDataToEndOfFile(), isMeant(input), let call = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any],
       let answer = hookAnswer(decide(call)) {
        print(answer)
    }
}

func hookAnswer(_ output: [String: Any]?) -> String? {
    guard let output, let data = try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": output], options: [.withoutEscapingSlashes, .sortedKeys])
    else { return nil }
    return String(decoding: data, as: UTF8.self)
}
