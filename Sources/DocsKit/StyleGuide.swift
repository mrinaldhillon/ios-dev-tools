import AppKit
import Foundation
import PDFKit
import ToolKit

// Apple's Style Guide: how Apple writes. Apple offers it as a PDF, which has no entries, only lines at places on
// pages. What a line is, is read from its font and its place beside the commonest ones; no measure is written here.

struct StyleGuide: Codable {
    /// One entry of the guide, or a headed part of a chapter.
    struct Entry: Codable, Equatable { var part: String, title: String, text: String }
    var downloaded: String, edition: String
    var entries: [Entry]
}

/// PDFKit writes lines of its own to standard error for every page; they are dropped while `work` runs.
private func quietly<Value>(_ work: () throws -> Value) rethrows -> Value {
    let kept = dup(2), nowhere = open("/dev/null", O_WRONLY)
    dup2(nowhere, 2)
    defer { dup2(kept, 2); close(kept); close(nowhere) }
    return try work()
}

extension Downloads {
    func styleGuide() throws -> StyleGuide { try kept(StyleGuide.self, "style-guide.json", what: "Apple's Style Guide is") }

    func getStyleGuide() throws -> String {
        let scratch = try ScratchDirectory()
        defer { scratch.remove() }
        let pdf = scratch.url.appendingPathComponent("guide.pdf")
        try fetch("https://help.apple.com/pdf/applestyleguide/en_US/apple-style-guide.pdf", ["help.apple.com"], 16 << 20, pdf)
        let (document, reader) = try quietly {
            guard let document = PDFDocument(url: pdf) else { throw Refusal("what Apple sent is no PDF") }
            return (document, try StyleGuideReader(document, scratch: scratch.url))
        }
        let entries = reader.entries(), date = document.documentAttributes?[PDFDocumentAttribute.modificationDateAttribute] as? Date
        // Every letter from A to Z has an entry, but for one or two, when the pages were understood.
        let letters = Set(entries.filter { $0.isEntry }.compactMap { $0.entry.title.lowercased().first }.filter { $0.isASCII && $0.isLetter })
        guard entries.count > 300, letters.count >= 24, reader.kept > 0.95 else {
            throw Refusal("the Style Guide no longer has the form this version of ios-docs reads (\(entries.count) entries)")
        }
        let guide = StyleGuide(downloaded: Self.today, edition: date?.formatted(.iso8601.year().month().day()) ?? "?", entries: entries.map(\.entry))
        try keep(guide, as: "style-guide.json")
        return "\(guide.entries.count) entries, edition \(guide.edition)"
    }

    // MARK: search-style-guide

    /// `check box`, `check-box` and `checkbox` are one term.
    private static func key(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// A term's key, and what it can be the plural of.
    private static func singulars(_ key: String) -> Set<String> {
        guard key.count > 3, key.hasSuffix("s") else { return [key] }
        return [key, String(key.dropLast()), key.hasSuffix("es") ? String(key.dropLast(2)) : key, key.hasSuffix("ies") ? key.dropLast(3) + "y" : key]
    }

    /// What an entry goes by: `login (n., adj.), log in (v.)` is `login` and `log in`.
    private static func names(_ title: String) -> Set<String> {
        Set(title.replacing(/\([^)]*\)/, with: "").split(separator: ",").map { key(String($0)) } + [key(title)])
    }

    func searchStyle(_ input: Input) throws -> ToolAnswer {
        guard let words = try input.text("words"), !plainWords(words).isEmpty else { throw Refusal("words: a term or a subject: login, capitalization, units of measure") }
        let entries = try styleGuide().entries, asked = Self.key(words)
        func name(_ entry: StyleGuide.Entry) -> String { "\(entry.title)  (\(entry.part))" }
        let exact = entries.filter { Self.names($0.title).contains(asked) }
        let own = exact.isEmpty ? entries.filter { !Self.singulars(asked).isDisjoint(with: Self.names($0.title).flatMap(Self.singulars)) } : exact
        let (found, every) = try wordSearch(words, in: entries.map { ($0.title, $0.text) })
        let rest = found.map { entries[$0] }.filter { !own.contains($0) }
        guard own.isEmpty else {
            let more = every && !rest.isEmpty ? "\n\nAlso with these words: " + (try listed(rest.map(\.title), input, most: 8, separator: "; ")) : ""
            return .text(own.map { "# \(name($0))\n\n\($0.text)" }.joined(separator: "\n\n") + more)
        }
        guard !rest.isEmpty else { throw Refusal("Apple's Style Guide holds none of these words. What a text says and how it sounds is in the Human Interface Guidelines: read-guide /design/Human-Interface-Guidelines/writing") }
        let rows = rest.map { "\(name($0))\n    \(GuideFinder.line(of: $0.text, title: $0.title, words: Set(plainWords(words))))" }
        return .text((every ? "" : someWords) + (try listed(rows, input, most: 8)) + "\n\nAn entry comes whole when it is asked for by its name.")
    }
}

/// The PDF's lines, and the entries they make.
struct StyleGuideReader {
    private enum Style { case plain, italic, bold, code, raised }
    private struct Run { var text: String, style: Style }
    private struct Line {
        var page: Int, x: Double, bottom: Double, top: Double, width: Double, size: Double
        var runs: [Run], heavy: Bool, breaks: [(at: Int, x: Double)] = [], bullet = false
        var text: String { runs.map(\.text).joined() }
        var trimmed: String { text.replacing("\u{FFFC}", with: "").trimmingCharacters(in: .whitespaces) }
    }
    private enum Kind { case body, bullet, inBullet, example }
    struct Read { var entry: StyleGuide.Entry, isEntry: Bool }

    private var pages: [[Line]] = []
    private var chapters: [(part: String, title: String, page: Int)] = []
    private var letters = "", parts = Set<String>()
    private var body = 0.0, column = 0.0, bulletColumn = 0.0, exampleColumn = 0.0, full = 0.0
    /// How much of the text read is in the entries, from 0 to 1.
    private(set) var kept = 0.0
    private var made: [Read] = []

    init(_ document: PDFDocument, scratch: URL) throws {
        Self.registerFonts(of: document, scratch: scratch)
        for number in 0..<document.pageCount { pages.append(document.page(at: number).map { Self.lines(of: $0, number) } ?? []) }
        measure()
        for index in 0..<(document.outlineRoot?.numberOfChildren ?? 0) {
            guard let part = document.outlineRoot?.child(at: index), let title = part.label else { continue }
            func page(_ item: PDFOutline?) -> Int { item?.destination?.page.map { document.index(for: $0) } ?? 0 }
            let children = (0..<part.numberOfChildren).compactMap { part.child(at: $0) }
            if children.isEmpty { chapters.append((title, title, page(part))) } else { parts.insert(Self.same(title)) }
            chapters += children.map { (title, $0.label ?? "", page($0)) }
            if Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init)).isSubset(of: children.compactMap(\.label)) { letters = title }
        }
        guard body > 0, !chapters.isEmpty, !letters.isEmpty else { throw Refusal("the Style Guide's PDF has no text, or no chapters from A to Z") }
        read()
    }

    func entries() -> [Read] { made }

    // MARK: lines

    /// PDFKit names a font only when the Mac has it, and the guide is set in ones the Mac has not. They are in the PDF:
    /// they are made known to this process alone. One that cannot be is passed over, and its text reads as plain.
    private static func registerFonts(of document: PDFDocument, scratch: URL) {
        final class Seen { var names = Set<String>(), folder: URL; init(_ folder: URL) { self.folder = folder } }
        let seen = Seen(scratch)
        for number in 0..<document.pageCount {
            var resources: CGPDFDictionaryRef?, fonts: CGPDFDictionaryRef?
            guard let page = document.page(at: number)?.pageRef?.dictionary, CGPDFDictionaryGetDictionary(page, "Resources", &resources), let resources,
                  CGPDFDictionaryGetDictionary(resources, "Font", &fonts), let fonts else { continue }
            CGPDFDictionaryApplyBlock(fonts, { _, value, context in
                let seen = Unmanaged<Seen>.fromOpaque(context!).takeUnretainedValue()
                var font: CGPDFDictionaryRef?, name: UnsafePointer<CChar>?, kids: CGPDFArrayRef?, kid: CGPDFDictionaryRef?
                var about: CGPDFDictionaryRef?, stream: CGPDFStreamRef?, format = CGPDFDataFormat.raw
                guard CGPDFObjectGetValue(value, .dictionary, &font), let font, CGPDFDictionaryGetName(font, "BaseFont", &name), let name,
                      seen.names.insert(String(cString: name)).inserted else { return true }
                var holder = font
                if CGPDFDictionaryGetArray(font, "DescendantFonts", &kids), let kids, CGPDFArrayGetDictionary(kids, 0, &kid), let kid { holder = kid }
                guard CGPDFDictionaryGetDictionary(holder, "FontDescriptor", &about), let about, CGPDFDictionaryGetStream(about, "FontFile3", &stream), let stream,
                      let data = CGPDFStreamCopyData(stream, &format) else { return true }
                let file = seen.folder.appendingPathComponent("\(seen.names.count).otf")
                if (try? withoutTag(data as Data).write(to: file)) != nil { CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil) }
                return true
            }, Unmanaged.passUnretained(seen).toOpaque())
        }
    }

    /// A PDF names a font it holds a part of `ABCDEF+Name`. This gives the font its own name again: in the CFF form, where
    /// offsets count from the first byte, the header grows by the seven bytes that the name loses.
    private static func withoutTag(_ data: Data) -> Data {
        let b = [UInt8](data)
        guard b.count > 4, b[0] == 1 else { return data }
        let index = Int(b[2])
        guard b.count > index + 3, b[index] == 0, b[index + 1] == 1, (1...4).contains(b[index + 2]) else { return data }
        let size = Int(b[index + 2]), last = index + 3 + size, name = last + size
        guard b.count > name + 7, b[name + 6] == UInt8(ascii: "+"), b[2] <= 248 else { return data }
        let end = b[last..<name].reduce(0) { $0 << 8 | Int($1) }
        guard end > 8, name + end - 1 <= b.count else { return data }
        var out = Data(b[..<index])
        out[2] += 7
        out += Data(count: 7) + b[index..<last]
        out += (0..<size).reversed().map { UInt8(truncatingIfNeeded: (end - 7) >> (8 * $0)) }
        return out + b[(name + 7)...]
    }

    private static func lines(of page: PDFPage, _ number: Int) -> [Line] {
        guard let all = page.selection(for: page.bounds(for: .mediaBox)) else { return [] }
        return all.selectionsByLine().compactMap { selection in
            guard let string = selection.attributedString else { return nil }
            let text = string.string as NSString, box = selection.bounds(for: page)
            var runs: [(text: String, font: String, size: Double)] = [], sizes: [Double: Int] = [:]
            string.enumerateAttribute(.font, in: NSRange(location: 0, length: string.length)) { value, range, _ in
                let font = value as? NSFont, size = ((font?.pointSize ?? 0) * 100).rounded() / 100, words = text.substring(with: range)
                runs.append((words, font?.fontName.lowercased() ?? "", size))
                sizes[size, default: 0] += words.trimmingCharacters(in: .whitespacesAndNewlines).count
            }
            let size = sizes.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? 0
            func style(_ run: (text: String, font: String, size: Double)) -> Style {
                if run.size < size * 0.7 { return .raised }
                if run.font.contains("mono") { return .code }
                // Helvetica stands for a font that could not be made known, and those are italics.
                if ["italic", "oblique"].contains(where: run.font.contains) || run.font.hasPrefix("helvetica") { return .italic }
                return run.font.contains("bold") ? .bold : .plain
            }
            let heavy = runs.allSatisfy { ($0.font.contains("bold") && !$0.font.contains("semibold")) || $0.text.allSatisfy(\.isWhitespace) }
            // U+FFFC stands for a picture in the line; its place is kept until the columns of a table are cut.
            return Line(page: number, x: box.minX, bottom: box.minY, top: box.maxY, width: box.width, size: size,
                        runs: runs.map { Run(text: $0.text.replacing("\n", with: " ").replacing("\r", with: " "), style: style($0)) },
                        heavy: heavy, breaks: breaks(in: selection, text, on: page))
        }
    }

    /// Where a line jumps to a table's next column, which PDFKit gives as one line: the place in its text, and on the page.
    private static func breaks(in line: PDFSelection, _ text: NSString, on page: PDFPage) -> [(at: Int, x: Double)] {
        guard line.numberOfTextRanges(on: page) == 1 else { return [] }
        let range = line.range(at: 0, on: page)
        guard range.location != NSNotFound, (0...1).contains(range.length - text.length) else { return [] }
        var found: [(Int, Double)] = [], right: Double?, at = 0
        while at < text.length {
            let start = text.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, range: NSRange(location: at, length: text.length - at)).location
            guard start != NSNotFound else { break }
            let space = text.rangeOfCharacter(from: .whitespacesAndNewlines, range: NSRange(location: start, length: text.length - start)).location
            at = space == NSNotFound ? text.length : space
            guard let box = page.selection(for: NSRange(location: range.location + start, length: at - start))?.bounds(for: page), !box.isEmpty else { continue }
            if let right, box.minX - right > 6 { found.append((start, box.minX)) }
            right = box.maxX
        }
        return found
    }

    // MARK: measures

    private static func size(_ text: String) -> Int { text.count { $0.isLetter || $0.isNumber } }
    private static func same(_ text: String) -> String { text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ").replacing("’", with: "'") }
    private static func commonest<Key: Hashable & Comparable>(_ counts: [Key: Int]) -> Key? { counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key }

    /// The size of the body's text and the columns it stands in are the commonest ones, counted by characters.
    private mutating func measure() {
        var sizes: [Double: Int] = [:], small: [Int: Int] = [:], columns: [Int: Int] = [:], bullets: [Int: Int] = [:]
        for line in pages.joined() { sizes[line.size, default: 0] += Self.size(line.text) }
        body = Self.commonest(sizes) ?? 0
        // The running head and the page's number: small, and at one height on most pages.
        for page in pages { for height in Set(page.filter { $0.size > 0 && $0.size < body * 0.8 }.map { Int($0.bottom.rounded()) }) { small[height, default: 0] += 1 } }
        let running = Set(small.filter { $0.value >= max(2, pages.count / 2) }.keys)
        pages = pages.map { $0.filter { !running.contains(Int($0.bottom.rounded())) } }
        for page in pages {
            for line in page where line.size == body && line.trimmed != "•" { columns[Int(line.x.rounded()), default: 0] += Self.size(line.text) }
            for (mark, line) in zip(page, page.dropFirst()) where mark.trimmed == "•" && abs(mark.bottom - line.bottom) < 2 && line.x > mark.x {
                bullets[Int(line.x.rounded()), default: 0] += 1
            }
        }
        column = Double(Self.commonest(columns) ?? 0)
        bulletColumn = Self.commonest(bullets).map(Double.init) ?? column + 14
        exampleColumn = Self.commonest(columns.filter { Double($0.key) > bulletColumn + 8 }).map(Double.init) ?? bulletColumn + 28
        let widths = pages.joined().filter { $0.size == body && abs($0.x - column) <= 3 }.map(\.width).sorted()
        full = widths.isEmpty ? 0 : widths[min(widths.count - 1, widths.count * 95 / 100)]
        pages = pages.map { Self.joined($0).filter { !$0.trimmed.isEmpty } }
    }

    /// The pieces PDFKit gives of one line, a bullet and its text or the text on both sides of a picture, as one.
    private static func joined(_ page: [Line]) -> [Line] {
        var lines: [Line] = []
        for line in page {
            guard var last = lines.last, abs(line.bottom - last.bottom) < 2, line.x > last.x, last.breaks.isEmpty, line.breaks.isEmpty else { lines.append(line); continue }
            if last.trimmed == "•", !last.bullet {
                last = line
                last.bullet = true
            } else if line.x - (last.x + last.width) < last.size * 0.7 {
                if !last.text.hasSuffix(" "), !line.text.hasPrefix(" ") { last.runs.append(Run(text: " ", style: .plain)) }
                last.runs += line.runs
                last.width = line.x + line.width - last.x
            } else { lines.append(line); continue }
            last.top = max(last.top, line.top)
            lines[lines.count - 1] = last
        }
        return lines
    }

    // MARK: text

    /// Runs as Markdown: italics, bold and code marked, and a raised figure after `^`.
    private static func markdown(_ runs: [Run]) -> String {
        var joined: [Run] = []
        for run in runs where !run.text.isEmpty {
            let run = Run(text: run.text.replacing("\u{FFFC}", with: ""), style: run.text.allSatisfy(\.isWhitespace) ? .plain : run.style)
            if joined.last?.style == run.style { joined[joined.count - 1].text += run.text; continue }
            // A space between two italic runs belongs to them.
            if joined.count > 1, run.style != .plain, joined[joined.count - 1].text.allSatisfy(\.isWhitespace), joined[joined.count - 2].style == run.style {
                let space = joined.removeLast()
                joined[joined.count - 1].text += space.text + run.text
                continue
            }
            joined.append(run)
        }
        return joined.map { run in
            let mark = switch run.style { case .plain, .raised: ""; case .italic: "*"; case .bold: "**"; case .code: "`" }
            let words = run.text.trimmingCharacters(in: .whitespaces)
            if run.style == .plain || words.isEmpty { return run.text }
            return (run.text.first == " " ? " " : "") + (run.style == .raised && words.wholeMatch(of: /[\w–−+-]+/) != nil ? "^" : "") + mark + words + mark + (run.text.last == " " ? " " : "")
        }.joined().replacing(/[ \t]+/, with: " ").trimmingCharacters(in: .whitespaces)
    }

    /// A line after another of one paragraph: with a space between, but after a hyphen or a dash.
    private static func following(_ runs: [Run], _ more: [Run]) -> [Run] {
        guard var last = runs.last else { return more }
        last.text = String(last.text.reversed().drop(while: \.isWhitespace).reversed())
        if let end = last.text.last, "-—/".contains(end) { return runs.dropLast() + [last] + more }
        return runs + [Run(text: " ", style: .plain)] + more
    }

    /// A table's line cut at its columns.
    private static func cells(_ line: Line, _ columns: [Double]) -> [Int: String] {
        let cuts = [0] + line.breaks.map(\.at) + [Int.max], places = [line.x] + line.breaks.map(\.x)
        var found: [Int: String] = [:]
        for (number, place) in places.enumerated() {
            var at = 0, piece: [Run] = []
            for run in line.runs {
                let text = Array(run.text.utf16), low = max(cuts[number], at), high = min(cuts[number + 1], at + text.count)
                if low < high { piece.append(Run(text: String(decoding: text[(low - at)..<(high - at)], as: UTF16.self), style: run.style)) }
                at += text.count
            }
            let cell = columns.lastIndex { place >= $0 - 3 } ?? 0
            found[cell] = [found[cell], markdown(piece).replacing("|", with: "\\|")].compactMap { $0 }.joined(separator: " ")
        }
        return found
    }

    // MARK: entries

    private mutating func read() {
        // Where each chapter begins: at its title on its page or the next, or else with its page.
        var starts: [[Int]: (chapter: Int, titled: Bool)] = [:], from = [0, 0]
        for (number, chapter) in chapters.enumerated() {
            var found: [Int]?
            search: for page in max(chapter.page, from[0])..<max(min(chapter.page + 2, pages.count), max(chapter.page, from[0])) {
                for (index, line) in pages[page].enumerated() where !([page, index].lexicographicallyPrecedes(from)) && line.size >= body + 2.5 && Self.same(line.text) == Self.same(chapter.title) {
                    found = [page, index]
                    break search
                }
            }
            let place = found ?? [chapter.page, 0]
            guard found != nil || from.lexicographicallyPrecedes(place) else { continue }
            starts[place] = (number, found != nil)
            from = place
        }

        var chapter: (part: String, title: String, page: Int)?, all = 0, held = 0
        // The entry being written: its paragraphs, the open one last.
        var title = "", isEntry = false, blocks: [(kind: Kind?, runs: [Run], text: String)] = []
        var table: (columns: [Double], header: String, rows: [[String]], bottoms: [Int: Double])?
        var last: Line?, open = false, heading: Double?, top = 0.0

        func closeTable() {
            guard let done = table else { return }
            table = nil
            let rows = done.rows.filter { !$0.allSatisfy(\.isEmpty) }.map { "| " + $0.joined(separator: " | ") + " |" }
            guard let first = rows.first else { return }
            blocks.append((nil, [], ([first, "|" + String(repeating: "---|", count: done.columns.count)] + rows.dropFirst()).joined(separator: "\n")))
        }
        func closeEntry() {
            closeTable()
            var text = "", before: Kind?
            for block in blocks {
                let words = block.kind == nil ? block.text : Self.markdown(block.runs)
                guard !words.isEmpty else { continue }
                let mark = switch block.kind { case .bullet: "- "; case .inBullet: "  "; case .example: "> "; default: "" }
                text += (text.isEmpty ? "" : block.kind == .bullet && before == .bullet ? "\n" : "\n\n") + mark + words
                before = block.kind
            }
            if let chapter, !text.isEmpty || isEntry {
                made.append(Read(entry: .init(part: chapter.part == chapter.title || chapter.part == letters ? chapter.part : "\(chapter.part): \(chapter.title)",
                                              title: title, text: text), isEntry: isEntry))
                held += Self.size(text) + (heading == nil && !isEntry ? 0 : Self.size(title))
            }
            (blocks, open, isEntry, heading) = ([], false, false, nil)
        }

        for (page, lines) in pages.enumerated() {
            for (index, line) in lines.enumerated() {
                if let start = starts[[page, index]] {
                    closeEntry()
                    chapter = chapters[start.chapter]
                    (title, last, top) = (chapter!.title, nil, 0)
                    if start.titled { continue }
                }
                guard let chapter else { continue }
                if line.size >= body + 2.5, parts.contains(Self.same(line.text)) { continue }
                all += Self.size(line.text)

                // A table: a header row, bold and smaller than the body, then rows as small.
                if line.size < body, line.heavy {
                    if table?.header == Self.same(line.text) { (last, table!.bottoms) = (line, [:]); continue } // repeated on the next page
                    closeTable()
                    let columns = [line.x] + line.breaks.map(\.x), cells = Self.cells(line, columns)
                    table = (columns, Self.same(line.text), [columns.indices.map { cells[$0] ?? "" }], [:])
                    (last, open) = (line, false)
                    continue
                }
                if var now = table, line.size < body - 0.5, !line.bullet {
                    // A row begins with a piece in the first column that stands well below the last one there.
                    if (now.columns.lastIndex { line.x >= $0 - 3 } ?? 0) == 0, now.bottoms[0].map({ $0 - line.top > line.size * 0.85 }) ?? true {
                        now.rows.append(now.columns.map { _ in "" })
                        now.bottoms = [:]
                    }
                    for (cell, text) in Self.cells(line, now.columns) where !text.isEmpty {
                        let row = now.rows.count - 1, had = now.rows[row][cell]
                        if had.isEmpty { now.rows[row][cell] = text }
                        else if let bottom = now.bottoms[cell], bottom - line.top > 3 { now.rows[row][cell] = "\(had)<br>\(text)" }
                        else if let end = had.last, "-—/".contains(end) { now.rows[row][cell] = had + text }
                        else if had.hasSuffix("*"), !had.hasSuffix("**"), text.hasPrefix("*"), !text.hasPrefix("**") { now.rows[row][cell] = had.dropLast() + " " + text.dropFirst() }
                        else { now.rows[row][cell] = "\(had) \(text)" }
                        now.bottoms[cell] = line.bottom
                    }
                    (table, last) = (now, line)
                    continue
                }
                closeTable()

                if line.size >= body + 2.5 {
                    // The largest headings of a chapter begin an entry of their own; the smaller stand in the text.
                    if heading == line.size, blocks.isEmpty, let last, last.page == page, last.bottom - line.top < line.size * 0.5 {
                        title += " " + line.trimmed
                    } else if line.size >= top {
                        closeEntry()
                        (title, heading, top) = (line.trimmed, line.size, line.size)
                    } else {
                        blocks.append((nil, [], "### " + Self.markdown(line.runs)))
                    }
                    (last, open) = (line, false)
                    continue
                }
                let kind: Kind = line.bullet ? .bullet : line.x > exampleColumn - 6 ? .example : line.x > bulletColumn - 4 ? .inBullet : .body
                if chapter.part == letters, kind == .body, line.runs.first?.style == .bold {
                    closeEntry()
                    let name = line.runs.prefix { $0.style == .bold || $0.text.allSatisfy(\.isWhitespace) }
                    (title, isEntry) = (name.map(\.text).joined().split(whereSeparator: \.isWhitespace).joined(separator: " "), true)
                    blocks = [(.body, Array(line.runs.dropFirst(name.count)), "")]
                    (last, open) = (line, true)
                    continue
                }
                // A line goes on with the paragraph when it is close under it, or on a new page when the last line was full.
                let goesOn = open && !line.bullet && (blocks.last?.kind == kind || (kind == .inBullet && blocks.last?.kind == .bullet))
                    && last.map { $0.page == page ? $0.bottom - line.top < body * 0.4 : $0.width >= full * 0.85 } ?? false
                if goesOn { blocks[blocks.count - 1].runs = Self.following(blocks[blocks.count - 1].runs, line.runs) } else { blocks.append((kind, line.runs, "")) }
                (last, open) = (line, true)
            }
        }
        closeEntry()
        for index in made.indices {
            made[index].entry.title = plainLine(made[index].entry.title)
            made[index].entry.text = made[index].entry.text.split(separator: "\n", omittingEmptySubsequences: false).map { ($0.hasPrefix("  ") ? "  " : "") + plainLine(String($0)) }.joined(separator: "\n")
        }
        kept = all == 0 ? 0 : Double(held) / Double(all)
    }
}
