import Foundation

/// A tool's arguments, as the caller's JSON gave them. Each reader refuses a wrong value in words
/// that say what the argument takes.
public struct Input {
    public let values: [String: Any]
    public init(_ values: [String: Any]) { self.values = values }

    public func has(_ name: String) -> Bool { values[name] != nil && !(values[name] is NSNull) }

    /// JSON's true and false. A number is not one, though Foundation would cast it.
    public static func flag(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    public static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }

    public func string(_ name: String) -> String? { values[name] as? String }

    /// A list of texts; one text alone counts as a list of one. Nil for anything else.
    public func strings(_ name: String) -> [String]? { values[name] as? [String] ?? string(name).map { [$0] } }

    public func flag(_ name: String, says what: String) throws -> Bool? {
        guard has(name) else { return nil }
        guard let flag = Self.flag(values[name]) else { throw Refusal("\(name): \(what)") }
        return flag
    }

    public func whole(_ name: String, default fallback: Int, from low: Int, to high: Int) throws -> Int {
        guard has(name) else { return fallback }
        guard let number = Self.number(values[name]), number == number.rounded(),
              Double(low)...Double(high) ~= number
        else { throw Refusal("\(name): a whole number from \(low) to \(high)") }
        return Int(number)
    }

    /// The text of an argument, or nil when it was not given or is empty. Anything but a text is refused.
    public func text(_ name: String) throws -> String? {
        guard has(name) else { return nil }
        guard let text = values[name] as? String else { throw Refusal("\(name): a text") }
        return text.isEmpty ? nil : text
    }

    /// A string that matches `pattern` as a whole.
    public func matching(_ name: String, _ pattern: String, says what: String) throws -> String {
        guard let text = values[name] as? String, text.wholeMatch(of: try Regex(pattern)) != nil else {
            throw Refusal("\(name): \(what)")
        }
        return text
    }
}

/// A value as JSON writes it: a string in quotes, a flag as true or false, a number plainly.
public func jsonText(_ value: Any?) -> String {
    switch value {
    case let text as String:
        let data = try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: data ?? Data(), as: UTF8.self)
    case let other?:
        if let flag = Input.flag(other) { return flag ? "true" : "false" }
        if let number = Input.number(other) {
            return number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(number)
        }
        return "\(other)"
    case nil:
        return "\"not read\""
    }
}
