public import Foundation
public import ToolKit

// The only part of ios-docs that uses the network. Nothing here runs unless a person or a model typed
// `ios-docs download-data` or `ios-docs download-sample`: no tool of the MCP server reaches it.

/// Gets one file over https from one of `hosts` into `file`, and refuses one of more than `most` bytes. Tests pass a stand-in.
public typealias Fetcher = @Sendable (_ address: String, _ hosts: Set<String>, _ most: Int, _ file: URL) throws -> Void

public enum Web {
    /// An address is asked for, and a redirect followed, only when this holds.
    static func allowed(_ url: URL?, _ hosts: Set<String>) -> Bool {
        guard let url, url.scheme == "https", let host = url.host()?.lowercased() else { return false }
        return hosts.contains(host) && [nil, 443].contains(url.port) && url.user() == nil
    }

    public static func fetch(_ address: String, from hosts: Set<String>, most: Int, into file: URL) throws {
        guard let url = URL(string: address, encodingInvalidCharacters: false), allowed(url, hosts) else {
            throw Refusal("\(address) is not https from \(hosts.sorted().joined(separator: " or ")), and is not asked for")
        }
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw Refusal("\(file.path) cannot be written") }
        let transfer = Transfer(hosts: hosts, most: most, into: try FileHandle(forWritingTo: file))
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 30
        settings.timeoutIntervalForResource = 600
        settings.httpShouldSetCookies = false
        settings.httpAdditionalHeaders = ["User-Agent": "ios-docs", "Accept-Language": "en"]
        let session = URLSession(configuration: settings, delegate: transfer, delegateQueue: nil)
        session.dataTask(with: url).resume()
        session.finishTasksAndInvalidate()
        transfer.done.wait()
        if let reason = transfer.refusal { throw Refusal("\(url.host() ?? ""): \(reason), for \(url.path())") }
    }

    /// Its delegate's calls come one after another, and `done` is signalled after the last.
    private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let hosts: Set<String>, most: Int, file: FileHandle, done = DispatchSemaphore(value: 0)
        var refusal: String?, got = 0

        init(hosts: Set<String>, most: Int, into file: FileHandle) { self.hosts = hosts; self.most = most; self.file = file }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            if allowed(request.url, hosts) { return completionHandler(request) }
            refusal = "it sends on to \(request.url?.host() ?? "another place"), which is not followed"
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status != 200 { refusal = refusal ?? "it answered \(status)" } else if response.expectedContentLength > most { refusal = tooLong }
            completionHandler(refusal == nil ? .allow : .cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            got += data.count
            if got > most { refusal = refusal ?? tooLong }
            do { if refusal == nil { try file.write(contentsOf: data) } } catch { refusal = error.localizedDescription }
            if refusal != nil { dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            if let error { refusal = refusal ?? error.localizedDescription }
            try? file.close()
            done.signal()
        }

        private var tooLong: String { "the file is over \(most >> 20) MB" }
    }
}

/// What was downloaded of Apple's and of swift.org, kept beside the index of the SDK.
public struct Downloads: Sendable {
    static let site: Set<String> = ["developer.apple.com"]
    static let pages = "https://developer.apple.com/tutorials/data/documentation/"
    let home: IndexHome, run: Runner, fetch: Fetcher

    public init(home: IndexHome = IndexHome(), run: @escaping Runner, fetch: @escaping Fetcher = Web.fetch) {
        self.home = home; self.run = run; self.fetch = fetch
    }

    static func none(_ what: String) -> Refusal {
        Refusal("\(what) not on this Mac yet. Download them once, in a shell: ios-docs download-data (a few megabytes, from Apple and swift.org)")
    }

    func file(_ name: String) -> URL { home.directory.appendingPathComponent(name) }

    /// A file, Apple's unless another site is named. One that fails is asked for once more.
    func got(_ address: String, from hosts: Set<String> = site) throws -> Data {
        let scratch = try ScratchDirectory()
        defer { scratch.remove() }
        let file = scratch.url.appendingPathComponent("page")
        do { try fetch(address, hosts, 32 << 20, file) } catch { try fetch(address, hosts, 32 << 20, file) }
        return try Data(contentsOf: file)
    }

    func json(_ address: String, from hosts: Set<String> = site) throws -> [String: Any] {
        guard let page = try JSONSerialization.jsonObject(with: got(address, from: hosts)) as? [String: Any] else { throw Refusal("\(address) is no JSON object") }
        return page
    }

    /// Written whole or not at all: what was there stays until the new one is.
    func keep(_ value: some Encodable, as name: String) throws {
        try FileManager.default.createDirectory(at: home.directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: file(name), options: .atomic)
    }

    func kept<Value: Decodable>(_ type: Value.Type, _ name: String, what: String) throws -> Value {
        guard let data = try? Data(contentsOf: file(name)), let value = try? JSONDecoder().decode(type, from: data) else { throw Self.none(what) }
        return value
    }

    static var today: String { Date().formatted(.iso8601.year().month().day()) }

    /// Downloads what is named, or everything, and says what came. One that fails leaves what was there and lets the others go on.
    public func update(_ names: [String], say: (String) -> Void) throws {
        let all: [(name: String, get: () throws -> String)] = [("release-notes", getNotes), ("samples", getSamples), ("style-guide", getStyleGuide), ("swift-guides", getSwiftGuides)]
        if let unknown = names.first(where: { name in !all.contains { $0.name == name } }) {
            throw Refusal("\(unknown): download-data takes \(all.map(\.name).joined(separator: ", ")), or nothing for all")
        }
        var failed: [String] = []
        for (name, get) in all where names.isEmpty || names.contains(name) {
            do { say("\(name): \(try get())") } catch { failed.append("\(name): \(error). What was there before is unchanged") }
        }
        if !failed.isEmpty { throw Refusal(failed.joined(separator: "\n")) }
    }

    /// For `status`: what is here, and from when.
    func about() -> [String] {
        func line(_ name: String, _ text: () throws -> String) -> String { "\(name): \((try? text()) ?? "none. `ios-docs download-data` gets them")" }
        return [
            line("release notes") { let notes = try notes(); return "Xcode and iOS, for \(notes.sdk), downloaded \(notes.downloaded)" },
            line("samples") { let samples = try samples(); return "\(samples.samples.count), downloaded \(samples.downloaded)" },
            line("style guide") { let guide = try styleGuide(); return "edition \(guide.edition), downloaded \(guide.downloaded)" },
            line("Swift's guides", aboutSwift),
        ]
    }
}

/// The rows that a caller's words find, best first: those that hold every word, else those that hold any.
func wordSearch(_ words: String, in rows: [(title: String, text: String)]) throws -> (found: [Int], every: Bool) {
    let words = plainWords(words)
    guard !words.isEmpty else { throw Refusal("words: a word or several") }
    let index = try Database(path: ":memory:", readOnly: false)
    try index.execute("CREATE VIRTUAL TABLE t USING fts5(title, text, tokenize = 'porter unicode61'); BEGIN")
    for (row, entry) in rows.enumerated() { try index.run("INSERT INTO t(rowid, title, text) VALUES (?,?,?)", [row, entry.title, entry.text]) }
    for (joined, every) in [(" ", true), (" OR ", false)] {
        let found = try index.rows("SELECT rowid AS row FROM t WHERE t MATCH ? ORDER BY bm25(t, 5.0, 1.0), rowid", [words.map { "\"\($0)\"" }.joined(separator: joined)])
            .compactMap { $0["row"] as? Int }
        if !found.isEmpty { return (found, every) }
    }
    return ([], true)
}

/// Said above an answer whose rows hold only some of the words.
let someWords = "Nothing holds all of these words; these hold some:\n\n"

/// `Foundation Models`, `FoundationModels` and Apple's area `Foundation Models framework` are one framework.
func frameworkKey(_ name: String) -> String {
    name.lowercased().replacing(/\s+(framework|api)$/, with: "").filter { $0.isLetter || $0.isNumber }
}

/// A downloaded text on one line, without characters that steer a terminal or cannot be seen.
func plainLine(_ text: String) -> String {
    let seen = text.unicodeScalars.filter { $0.properties.isWhitespace || ![.control, .format].contains($0.properties.generalCategory) }
    return String(String.UnicodeScalarView(seen)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

/// One part of a list, and how to read on.
func listed(_ rows: [String], _ input: Input, most fallback: Int, separator: String = "\n") throws -> String {
    let most = try input.whole("limit", default: fallback, from: 1, to: 200), offset = try input.whole("offset", default: 0, from: 0, to: 1_000_000)
    guard offset == 0 || offset < rows.count else { throw Refusal("offset: this list has \(rows.count) entries") }
    let left = rows.count - offset - most
    return (rows.dropFirst(offset).prefix(most) + (left > 0 ? ["… \(left) more: ask again with offset: \(offset + most)"] : [])).joined(separator: separator)
}
