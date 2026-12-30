import Foundation
import ToolKit

/// Apple's list of sample projects, as `download-data` keeps it.
struct Samples: Codable {
    struct Sample: Codable { var address: String, title: String, about: String }
    var downloaded: String
    var samples: [Sample]
}

/// What of a sample is kept: code and text. Pictures, sounds and models are most of a project's size.
private let readable = ["swift", "m", "mm", "h", "hh", "hpp", "c", "cc", "cpp", "cxx", "s", "iig", "metal", "js", "html", "css", "py", "sh", "modulemap", "plist", "entitlements", "xcstrings", "strings", "md", "txt", "json", "xcconfig",
                        "pbxproj", "xcscheme", "storyboard", "xib", "intentdefinition"]

extension Downloads {
    func samples() throws -> Samples { try kept(Samples.self, "samples.json", what: "Apple's list of samples is") }

    func getSamples() throws -> String {
        let site = "doc://com.apple.documentation"
        let samples = (try json(Self.pages + "samplecode.json")["references"] as? [String: Any] ?? [:]).compactMap { identifier, reference -> Samples.Sample? in
            guard let reference = reference as? [String: Any], reference["role"] as? String == "sampleCode", identifier.hasPrefix(site + "/documentation/"),
                  let title = reference["title"] as? String else { return nil }
            let about = (reference["abstract"] as? [[String: Any]] ?? []).map { $0["text"] as? String ?? $0["code"] as? String ?? "" }.joined()
            return .init(address: plainLine(String(identifier.dropFirst(site.count))), title: plainLine(title), about: plainLine(about))
        }
        guard !samples.isEmpty else { throw Refusal("Apple's list of samples no longer has the form this version of ios-docs reads") }
        try keep(Samples(downloaded: Self.today, samples: samples.sorted { $0.address < $1.address }), as: "samples.json")
        return "the list of \(samples.count) sample projects"
    }

    /// Where a sample's code is put: `samples/Vision/locating-and-displaying-recognized-text`.
    private func folder(of sample: Samples.Sample) throws -> URL {
        let parts = sample.address.lowercased().split(separator: "/").dropFirst()
        guard parts.count > 1, parts.allSatisfy({ $0.wholeMatch(of: /[a-z0-9_][a-z0-9._+'-]*/) != nil }) else { throw Refusal("\(sample.address) is no address of a sample") }
        return file("samples").appendingPathComponent(parts.joined(separator: "/"))
    }

    // MARK: search-samples

    func searchSamples(_ input: Input, guides: Guides) throws -> ToolAnswer {
        let named = try input.text("framework"), framework = named.map(frameworkKey)
        let samples = try samples().samples.filter { framework == nil || frameworkKey(String($0.address.split(separator: "/")[1])) == framework }
        guard !samples.isEmpty else { throw Refusal("framework: Apple's list has no sample of \(named ?? "")") }
        var found = Array(samples.indices), every = true
        if let words = try input.text("words") { (found, every) = try wordSearch(words, in: samples.map { ($0.title, $0.about) }) }
        guard !found.isEmpty else { throw Refusal("no sample's title or description\(named.map { " under \($0)" } ?? "") holds any of these words") }
        let listings = guides.listings()
        let rows = found.map { row in
            let sample = samples[row], inside = listings(sample.address)
            let place = (try? folder(of: sample)).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0.path : nil }
            let code = place.map { "its code is in \($0)" }
                ?? ((inside > 0 ? "its page shows \(inside) piece\(inside == 1 ? "" : "s") of code: read-guide. " : "") + "The project: ios-docs download-sample \(sample.address.contains("'") ? "\"\(sample.address)\"" : sample.address)")
            return { "\(sample.address)  \(sample.title)\n    \(sample.about)\n    \(code)" }()
        }
        return .text((every ? "" : someWords) + (try listed(rows, input, most: 10)))
    }

    // MARK: download-sample

    /// Gets one sample's project, and keeps its code and text to read. Nothing of it is built or run.
    public func getSample(_ typed: String) throws -> String {
        let page = try Guides.address(typed).page
        guard let sample = try samples().samples.first(where: { $0.address.caseInsensitiveCompare(page) == .orderedSame }) else {
            throw Refusal("Apple's list has no sample at \(page): `ios-docs search-samples` finds its address")
        }
        let files = FileManager.default, place = try folder(of: sample)
        let before = "\(place.path)\nIt was downloaded before. To get it again, delete that folder first."
        guard !files.fileExists(atPath: place.path) else { return before }

        let data = try json(Self.pages + sample.address.lowercased().dropFirst("/documentation/".count) + ".json")
        let action = (data["sampleCodeDownload"] as? [String: Any])?["action"] as? [String: Any]
        guard let name = (data["references"] as? [String: Any])?[action?["identifier"] as? String ?? ""] as? [String: Any], let zip = name["url"] as? String,
              zip.wholeMatch(of: /[0-9A-Za-z]+\/[A-Za-z0-9._+-]+\.zip/) != nil else { throw Refusal("the page of \(sample.title) names no project to download") }
        try files.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        let work = file("building-\(UUID().uuidString)")
        defer { try? files.removeItem(at: work) }
        let archive = work.appendingPathComponent("sample.zip"), code = work.appendingPathComponent("code")
        try files.createDirectory(at: code, withIntermediateDirectories: true)
        try fetch("https://docs-assets.developer.apple.com/published/" + zip.replacing("+", with: "%2B"), ["docs-assets.developer.apple.com"], 1 << 30, archive)

        // Apple's own tar reads a zip. It writes nothing outside the folder it is given, and follows no link out of it.
        let wanted = (readable.map { "*.\($0)" } + ["*LICENSE*", "*README*"]).flatMap { ["--include", $0] }
        let listed = try run(["/usr/bin/bsdtar", "-t", "-v", "-f", archive.path, "--exclude", "__MACOSX"] + wanted, 60)
        let size = listed.stdout.split(separator: UInt8(ascii: "\n")).reduce(0) { $0 + (Int(String(decoding: $1, as: UTF8.self).split(separator: " ", maxSplits: 5).dropFirst(4).first ?? "") ?? 0) }
        guard size < 256 << 20 else { throw Refusal("the project says it holds \(size >> 20) MB of code and text, which is over the 256 MB that are unpacked") }
        let done = try run(["/usr/bin/bsdtar", "-x", "-f", archive.path, "-C", code.path, "--no-same-owner", "--no-same-permissions", "--exclude", "__MACOSX"] + wanted, 300)
        // It fails when the project has no file of one of the kinds asked for, and says so on a line for each.
        let faults = done.stderr.split(separator: "\n").filter { !$0.hasSuffix("Not found in archive") && !$0.contains("Error exit delayed") }
        if done.status != 0, let fault = faults.first ?? (done.stderr.isEmpty ? "no reason given" : nil) { throw Refusal("the project could not be unpacked: \(fault)") }
        var kept = 0, large: [String] = []
        for case let file as URL in files.enumerator(at: code, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) ?? .init() {
            let about = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            if about.isSymbolicLink == true { try files.removeItem(at: file); continue }
            if about.isRegularFile == true, about.fileSize ?? 0 > 2 << 20 {
                large.append(file.lastPathComponent)
                try files.removeItem(at: file)
                continue
            }
            guard about.isRegularFile == true else { continue }
            try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
            kept += 1
        }
        guard kept > 0 else { throw Refusal("the project holds no code or text") }
        // Another download of the same sample can have ended first.
        do { try files.moveItem(at: code, to: place) } catch where files.fileExists(atPath: place.path) { return before }
        let over = large.isEmpty ? "" : " Left out because they are over 2 MB: \(large.prefix(10).map(plainLine).joined(separator: ", "))\(large.count > 10 ? " and \(large.count - 10) more" : "")."
        return "\(place.path)\n\(sample.title): \(kept) files of code and text, to read. Files of other kinds, such as pictures, are left out, so it does not build." + over
    }
}

extension Guides {
    /// For a page's address, how many pieces of code Apple's documentation on this Mac shows on it.
    func listings() -> (String) -> Int {
        guard let (database, _, _) = try? open() else { return { _ in 0 } }
        return { page in
            let rows = try? database.rows("SELECT document FROM documents WHERE asset_id = ? OR (asset_id > ? AND asset_id < ?)", [page, page + "#", page + "$"])
            return (rows ?? []).reduce(0) { $0 + (($1["document"] as? String ?? "").components(separatedBy: "```").count - 1) / 2 }
        }
    }
}
