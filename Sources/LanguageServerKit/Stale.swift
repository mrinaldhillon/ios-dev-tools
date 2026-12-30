import Foundation

/// The files whose entry in the index is out of date though it is newer than the file. The language server reads a file
/// again only when the file is newer than its entry, which leaves out two that are to be read again:
/// - one that did not compile, once any other file has changed: where a call is written before the function it calls, the
///   call is missing from the index, and stays so once the function is there;
/// - one that was written while the compiler read it: its entry holds the text from before.
///
/// Sessions that share a project's folder share its index, and none reads a file that another has just read. So such a
/// reading stands in the folder's record, where the others, and later sessions, find it.
final class Stale: @unchecked Sendable {
    /// When such a reading began and ended, and when the file was last read well after it.
    private struct Reading { var begun: Double, ended: Double, good: Double? = nil }
    private struct Run { var files: [String], begun: Double, target = "", failed: Set<String> = [] }
    /// A file has an entry for each target that holds it, and each is read by itself.
    private struct Entry: Hashable { var file: String, target: String }

    /// The modules a file imports are built a moment before the file is read, and may be older than a change made in between.
    private static let modules = 2.0
    private let app: AppFiles, started: Double
    private let lock = NSLock()
    private var runs: [Substring: Run] = [:] // the compiler's, by the mark its lines in the log begin with
    private var readings: [Entry: Reading] = [:]
    private var asked: [Entry: (begun: Double, looked: Double)] = [:] // for which reading a file was read again, and when the disk was looked at before that
    private var good: [Entry: Double] = [:] // when this session last began to read a file well

    init(_ app: AppFiles, now: Double = Date().timeIntervalSince1970) { (self.app, started) = (app, now) }

    /// Takes what the server says. Of its log it reads the lines on the index: `Indexing <file>, <file>`, the compiler's
    /// arguments below it, its errors, and `Finished with exit code`.
    func hear(_ frame: Data, now: Double = Date().timeIntervalSince1970) {
        guard frame.range(of: Data("SourceKit-LSP: Indexing".utf8)) != nil, case let message = message(in: frame), message["method"] as? String == "window/logMessage",
              let text = (message["params"] as? [String: Any])?["message"] as? String else { return }
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, case let (mark, said) = (parts[0], parts[1]) else { continue }
            if said.hasPrefix("Indexing /") {
                let files = said.dropFirst(10).components(separatedBy: ", /").map { "/" + $0 }
                lock.withLock { runs[mark] = Run(files: files, begun: now) }
            } else if let module = Self.word(after: "-module-name", in: said) {
                // Two targets of one project may give their module the same name, for two platforms.
                let target = module + " " + (Self.word(after: "-target", in: said) ?? "")
                lock.withLock { runs[mark]?.target = target }
            } else if let error = said.firstMatch(of: #/^(/.+?\.swift):[0-9]+:[0-9]+: error: /#) {
                lock.withLock { _ = runs[mark]?.failed.insert(String(error.1)) }
            } else if let end = said.firstMatch(of: #/^Finished with (exit code 0 )?/#), var run = lock.withLock({ runs.removeValue(forKey: mark) }) {
                // A line heard a little late does no harm: the compiler opens the file 0.08 s or more after it has begun.
                if let took = said.firstMatch(of: #/ in ([0-9.]+) seconds/#).flatMap({ Double($0.1) }) { run.begun = min(run.begun, now - took) }
                // A run may also fail without a word on any of its files.
                finished(run, failed: end.1 == nil && run.failed.isEmpty ? Set(run.files) : run.failed, now: now)
            }
        }
    }

    private static func word(after option: String, in said: Substring) -> String? {
        said.range(of: " " + option + " ").map { String(said[$0.upperBound...].prefix { $0 != " " }) }
    }

    private func finished(_ run: Run, failed bad: Set<String>, now: Double) {
        let known = lock.withLock { readings }
        func entry(_ file: String) -> Entry { Entry(file: file, target: run.target) }
        let bad = bad.union(run.files.filter { changed(at: $0).map { $0 > run.begun } ?? false })
        lock.withLock {
            for file in run.files {
                if bad.contains(file) { readings[entry(file)] = Reading(begun: run.begun, ended: now) } else { good[entry(file)] = run.begun }
            }
        }
        guard run.files.contains(where: { bad.contains($0) || known[entry($0)] != nil }) else { return }
        Record.update(app) { record in
            var all = Self.readings(record)
            for file in run.files {
                if bad.contains(file) { all[entry(file)] = Reading(begun: run.begun, ended: now) } else if let last = all[entry(file)], last.begun < run.begun { all[entry(file)]?.good = now }
            }
            var kept: [String: [String: [String: Double]]] = [:] // by file, then by target
            for (entry, one) in all where now - (one.good ?? now) < 86400 {
                kept[entry.file, default: [:]][entry.target] = ["begun": one.begun, "ended": one.ended, "good": one.good].compactMapValues(\.self)
            }
            record["stale"] = kept
        }
    }

    private static func readings(_ record: [String: Any]) -> [Entry: Reading] {
        var all: [Entry: Reading] = [:]
        for (file, targets) in record["stale"] as? [String: [String: [String: Double]]] ?? [:] {
            for (target, one) in targets {
                all[Entry(file: file, target: target)] = one["begun"].map { Reading(begun: $0, ended: one["ended"] ?? $0, good: one["good"]) }
            }
        }
        return all
    }

    /// The files to read again, for all their targets. `changed` says when each file last did, as of `looked`. With `asking` each is
    /// given once for such a reading.
    func due(_ changed: [String: Double], looked: Double = Date().timeIntervalSince1970, asking: Bool = true) -> Set<String> {
        let shared = Self.readings(Record.read(app))
        return lock.withLock {
            for (entry, reading) in shared where reading.begun >= readings[entry]?.begun ?? 0 { readings[entry] = reading }
            var due: Set<String> = []
            for (entry, reading) in readings where asked[entry]?.begun != reading.begun && reading.good ?? .infinity > started && good[entry] ?? 0 <= reading.begun {
                let file = entry.file
                // A reading that was asked for here came after the modules had been built for all that was seen changed.
                let since = max(asked[entry]?.looked ?? 0, reading.begun - Self.modules)
                // One that changed itself since is read again without this.
                guard let own = changed[file], own <= reading.ended,
                      own > reading.begun || changed.contains(where: { $0.key != file && $0.value > since }) else { continue }
                if asking { asked[entry] = (reading.begun, looked) }
                due.insert(file)
            }
            return due
        }
    }
}

/// When a file last changed, in seconds since 1970; nil when it is not there. It is not the date a file bears, which a move
/// or a copy can keep and which can lie in the future, but when the disk last took a change of it.
func changed(at path: String) -> Double? {
    var state = stat()
    return stat(path, &state) == 0 ? changed(state) : nil
}
func changed(_ state: stat) -> Double { seconds(state.st_ctimespec) }
func seconds(_ time: timespec) -> Double { Double(time.tv_sec) + Double(time.tv_nsec) / 1e9 }
