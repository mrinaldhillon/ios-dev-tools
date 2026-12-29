import Foundation

/// One piece of a language server's stream: a whole message with its header, or bytes that are none.
enum Piece: Equatable {
    case frame(Data)
    case other(Data)
}

/// Cuts a stream into messages. Nothing is lost or changed: the pieces and the rest, joined, are the stream.
struct Frames {
    private static let blank = Data("\r\n\r\n".utf8)
    /// A header longer than this is none.
    private static let longestHeader = 4096
    private var waiting = Data()

    mutating func add(_ bytes: Data) { waiting.append(bytes) }

    /// Whether what waits can be the start of a message. What cannot be goes on at once, and not when more has come.
    var beginsAsFrame: Bool {
        "content-".utf8.starts(with: waiting.prefix(8).map { (65...90).contains($0) ? $0 + 32 : $0 })
    }

    mutating func next() -> Piece? {
        guard let blank = waiting.range(of: Self.blank) else {
            return waiting.count > Self.longestHeader ? .other(rest()) : nil
        }
        var length: Int?
        for line in String(decoding: waiting[..<blank.lowerBound], as: UTF8.self).split(separator: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0].lowercased() == "content-length", parts[1].allSatisfy(\.isASCII), parts[1].allSatisfy(\.isNumber) {
                length = Int(parts[1])
            }
        }
        guard let length, length <= 1 << 32 else { return .other(take(blank.upperBound - waiting.startIndex)) }
        let whole = blank.upperBound - waiting.startIndex + length
        return waiting.count < whole ? nil : .frame(take(whole))
    }

    /// Everything that waits, whole or not.
    mutating func rest() -> Data { take(waiting.count) }

    private mutating func take(_ count: Int) -> Data {
        let taken = Data(waiting.prefix(count))
        waiting = Data(waiting.dropFirst(count))
        return taken
    }
}

/// A message as the stream carries it.
func frame(_ message: [String: Any]) -> Data {
    let body = (try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes, .sortedKeys])) ?? Data("{}".utf8)
    return Data("Content-Length: \(body.count)\r\n\r\n".utf8) + body
}

/// The message a frame carries; empty when it cannot be read.
func message(in frame: Data) -> [String: Any] {
    guard let blank = frame.range(of: Data("\r\n\r\n".utf8)) else { return [:] }
    return (try? JSONSerialization.jsonObject(with: Data(frame[blank.upperBound...])) as? [String: Any]) ?? [:]
}
