import AppKit
@testable import DocsKit
import Foundation
import PDFKit
import Testing
import ToolKit

// Release notes, samples, the Style Guide and SF Symbols, from made-up data. Nothing here is Apple's, and nothing asks the network.

private func heading(_ level: Int, _ text: String) -> [String: Any] { ["type": "heading", "level": level, "text": text] }
private func note(_ words: Any...) -> [String: Any] {
    ["content": [["type": "paragraph", "inlineContent": words.map { $0 is String ? ["type": "text", "text": $0] : $0 }]]]
}
private func page(_ title: String, _ content: [[String: Any]]) -> [String: Any] {
    ["metadata": ["title": title], "primaryContentSections": [["content": content]], "references": ["doc://x/Spinner": ["title": "Spinner"]]]
}

private let site = "https://developer.apple.com/tutorials/data/documentation/"
nonisolated(unsafe) private let pages: [String: [String: Any]] = [
    site + "xcode-release-notes.json": ["references": Dictionary(uniqueKeysWithValues: ["18", "18_2", "18_4", "16", "15"].map {
        ("doc://\($0)", ["url": "/documentation/xcode-release-notes/xcode-\($0)-release-notes"] as [String: Any])
    } + [("doc://bad", ["url": "/documentation/xcode-release-notes/../../secret"])])],
    site + "ios-ipados-release-notes.json": ["references": ["doc://a": ["url": "/documentation/ios-ipados-release-notes/ios-ipados-18_2-release-notes"]]],
    site + "xcode-release-notes/xcode-18-release-notes.json": page("Xcode 18 Release Notes", [
        heading(2, "Overview"), ["type": "paragraph", "inlineContent": [["type": "text", "text": "Not a note."]]],
        heading(3, "Testing"), heading(4, "New Features"), ["type": "unorderedList", "items": [note("Tests can spin a widget.")]],
    ]),
    site + "xcode-release-notes/xcode-18_2-release-notes.json": page("Xcode 18.2 Beta 2 Release Notes", [
        heading(3, "Testing"), heading(4, "Known Issues"), ["type": "unorderedList", "items": [note("A widget stops when ", ["type": "codeVoice", "code": "spin()"], " is called.")]],
    ]),
    site + "xcode-release-notes/xcode-16-release-notes.json": page("Xcode 16 Release Notes", [
        heading(3, "Previews"), heading(4, "Resolved Issues"), ["type": "unorderedList", "items": [note("Fixed: the widget is drawn.")]],
    ]),
    site + "ios-ipados-release-notes/ios-ipados-18_2-release-notes.json": page("iOS & iPadOS 18.2 Release Notes", [
        heading(3, "Widget Models framework"), heading(4, "Deprecations"),
        ["type": "unorderedList", "items": [note("Use ", ["type": "reference", "identifier": "doc://x/Spinner"], " and no wheel.")]],
    ]),
    site + "samplecode.json": ["references": [
        "doc://com.apple.documentation/documentation/Kit/spinning-a-widget": [
            "role": "sampleCode", "title": "Spinning a widget", "abstract": [["type": "text", "text": "Turn\u{1B}\u{202E} a\nwidget with "], ["type": "codeVoice", "code": "Dial"], ["type": "text", "text": "."]]],
        "doc://com.apple.documentation/documentation/Base/shapes/drawing-a-shape's-edge-in-c++": ["role": "sampleCode", "title": "Drawing an edge", "abstract": []],
        "doc://com.apple.documentation/documentation/Base/drawing-shapes": ["role": "sampleCode", "title": "Drawing shapes", "abstract": []],
        "doc://com.apple.documentation/documentation/Base/Shape": ["role": "symbol", "title": "Shape"],
    ]],
    site + "kit/spinning-a-widget.json": ["sampleCodeDownload": ["action": ["identifier": "zip"]], "references": ["zip": ["type": "download", "url": "abc123/SpinningAWidget.zip"]]],
]

/// A home for downloads, with a stand-in for the network and for `xcrun`.
private final class Desk {
    let home = IndexHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("ios-docs-test-\(UUID().uuidString)"))
    var sdk = "18.2", pages = DocsKitTests.pages, zip: URL?, asked: [String] = []
    init() throws { try FileManager.default.createDirectory(at: home.directory, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: home.directory) }

    var downloads: Downloads {
        Downloads(home: home, run: { [sdk] argv, timeout in
            argv.contains("--show-sdk-version") ? CommandResult(status: 0, stdout: Data(sdk.utf8)) : try SystemCommand.run(argv, timeout: timeout)
        }, fetch: { [unowned self] address, hosts, _, file in
            asked.append(address)
            if let zip, address == "https://docs-assets.developer.apple.com/published/abc123/SpinningAWidget.zip" { return try FileManager.default.copyItem(at: zip, to: file) }
            guard let page = pages[address] else { throw Refusal("it answered 404") }
            try JSONSerialization.data(withJSONObject: page).write(to: file)
        })
    }

    func said(_ work: () throws -> ToolAnswer) -> String {
        do { if case .text(let text) = try work() { return text } else { return "?" } } catch { return "refused: \(error)" }
    }
    func notes(_ input: [String: Any]) -> String { said { try downloads.searchNotes(Input(input)) } }
    func samples(_ input: [String: Any]) -> String { said { try downloads.searchSamples(Input(input), guides: Guides(directory: home.directory)) } }
}

@Test func theReleaseNotesOfTheInstalledMajorAndTheOneBeforeAreKeptAndSearched() throws {
    let desk = try Desk()
    #expect(desk.notes([:]).hasPrefix("refused: Apple's release notes are not on this Mac yet. Download them once, in a shell: ios-docs download-data"))
    var said: [String] = []
    try desk.downloads.update(["release-notes"]) { said.append($0) }
    #expect(said == ["release-notes: 4 notes on 4 pages, of Xcode and iOS up to 18.2"]) // not 18.4, which is newer, nor 15
    #expect(!desk.asked.contains { $0.contains("secret") })

    // The newest release first, and what a page's title calls it.
    #expect(desk.notes(["words": "widgets"]) == """
        iOS 18.2  deprecated  Widget Models framework
            Use Spinner and no wheel.
        Xcode 18.2 Beta 2  known  Testing
            A widget stops when `spin()` is called.
        Xcode 18  new  Testing
            Tests can spin a widget.
        Xcode 16  resolved  Previews
            Fixed: the widget is drawn.
        """)
    #expect(desk.notes(["words": "widget", "kind": "known"]).hasPrefix("Xcode 18.2 Beta 2  known"))
    #expect(desk.notes(["framework": "WidgetModels"]).hasPrefix("iOS 18.2  deprecated  Widget Models framework"))
    #expect(desk.notes(["framework": "Widget Models", "kind": "known"]) == "refused: there is no release note under Widget Models of kind known; of other kinds there is 1")
    #expect(desk.notes(["framework": "Previews", "words": "wheel"]) == "refused: no release note under Previews holds any of these words")
    #expect(desk.notes(["framework": ["Previews"]]) == "refused: framework: a text")
    #expect(desk.notes(["kind": "resolved"]).hasPrefix("Xcode 16  resolved"))
    #expect(desk.notes([:]).hasSuffix("Previews  1 resolved\nTesting  1 new, 1 known\nWidget Models framework  1 deprecated"))
    #expect(desk.notes(["words": "widget teleports"]).hasPrefix("Nothing holds all of these words; these hold some:"))
    #expect(desk.notes(["words": "teleports"]) == "refused: no release note holds any of these words")
    desk.sdk = "18.4"
    #expect(desk.notes([:]).hasSuffix("ios-docs download-data gets the newer ones."))
    #expect(desk.notes(["words": "wheel"]).hasSuffix("the installed SDK is 18.4: ios-docs download-data gets the newer ones."))
}

@Test func aDownloadThatFailsLeavesWhatWasThereAndTheOthersGoOn() throws {
    let desk = try Desk()
    try desk.downloads.update(["release-notes", "samples"]) { _ in }
    desk.pages[site + "xcode-release-notes/xcode-16-release-notes.json"] = nil
    var said: [String] = []
    #expect(throws: Refusal("release-notes: it answered 404. What was there before is unchanged")) { try desk.downloads.update(["release-notes", "samples"]) { said.append($0) } }
    #expect(said == ["samples: the list of 3 sample projects"])
    #expect(desk.notes(["words": "drawn"]).hasPrefix("Xcode 16  resolved"))
}

@Test func samplesAreFoundByWordsAndByFramework() throws {
    let desk = try Desk()
    try desk.downloads.update(["samples"]) { _ in }
    let widget = """
        /documentation/Kit/spinning-a-widget  Spinning a widget
            Turn a widget with Dial.
            The project: ios-docs download-sample /documentation/Kit/spinning-a-widget
        """
    #expect(desk.samples(["words": "widgets dial"]) == widget)
    #expect(desk.samples(["framework": "kit"]) == widget)
    #expect(desk.samples(["framework": "Nowhere"]) == "refused: framework: Apple's list has no sample of Nowhere")
    #expect(desk.samples(["words": "edge"]).hasSuffix("download-sample \"/documentation/Base/shapes/drawing-a-shape's-edge-in-c++\""))
    #expect(throws: Refusal("it answered 404")) { try desk.downloads.getSample("/documentation/Base/shapes/drawing-a-shape's-edge-in-c++") } // asked for, and not refused as no address
}

@Test func aSamplesCodeIsKeptToReadAndNothingElseOfIt() throws {
    let desk = try Desk(), files = FileManager.default
    try desk.downloads.update(["samples"]) { _ in }
    let project = desk.home.directory.appendingPathComponent("project/Spin")
    try files.createDirectory(at: project, withIntermediateDirectories: true)
    for (name, text) in [("App.swift", "let spin = 1"), ("README.md", "Read me"), ("photo.png", "picture"), ("Driver.iig", "class Driver;"), ("long.txt", String(repeating: "a", count: 3 << 20))] {
        try Data(text.utf8).write(to: project.appendingPathComponent(name))
    }
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: project.appendingPathComponent("App.swift").path)
    try files.createSymbolicLink(atPath: project.appendingPathComponent("link.swift").path, withDestinationPath: "/etc/hosts")
    let zip = desk.home.directory.appendingPathComponent("made.zip")
    #expect(try SystemCommand.run(["/usr/bin/ditto", "-c", "-k", "--keepParent", project.path, zip.path], timeout: 30).status == 0)
    desk.zip = zip

    let said = try desk.downloads.getSample("https://developer.apple.com/documentation/kit/spinning-a-widget")
    let place = desk.home.directory.appendingPathComponent("samples/kit/spinning-a-widget")
    #expect(said.hasPrefix("\(place.path)\nSpinning a widget: 3 files of code and text"))
    #expect(said.hasSuffix("Left out because they are over 2 MB: long.txt."))
    #expect(try files.contentsOfDirectory(atPath: place.appendingPathComponent("Spin").path).sorted() == ["App.swift", "Driver.iig", "README.md"])
    #expect(!files.isExecutableFile(atPath: place.appendingPathComponent("Spin/App.swift").path))
    #expect(desk.samples(["words": "spinning"]).hasSuffix("its code is in \(place.path)"))
    #expect(throws: Refusal.self) { try desk.downloads.getSample("/documentation/Kit/nowhere") }
    #expect(try files.contentsOfDirectory(atPath: desk.home.directory.path).filter { $0.hasPrefix("building-") } == [])
}

@Test func onlyHttpsFromTheNamedHostIsAskedFor() {
    let hosts: Set = ["developer.apple.com"]
    #expect(Web.allowed(URL(string: "https://developer.apple.com/x"), hosts))
    for address in ["http://developer.apple.com/x", "https://developer.apple.com.example.org/x", "https://developer.apple.com:8443/x", "https://me@developer.apple.com/x", "file:///etc/hosts"] {
        #expect(!Web.allowed(URL(string: address), hosts))
    }
}

// MARK: the Style Guide

/// Draws a guide of three pages: a cover, a page of entries, and one of a chapter with a table.
private func drawnGuide(at file: URL) throws -> PDFDocument {
    // A line's runs are marked as in what is read: `**bold**`, and `*italic*`.
    typealias Words = (x: Double, y: Double, font: String, size: Double, text: String)
    let plain = "ArialMT", bold = "Arial-BoldMT", italic = "Arial-ItalicMT"
    let drawn: [[Words]] = [
        [(60, 700, bold, 30, "A Guide")],
        [(60, 720, bold, 20, "A"),
         (60, 690, plain, 10, "**allow list** Use this for what is let in, and write it as two words in every place where"),
         (60, 677, plain, 10, "it stands."),
         (90, 655, plain, 10, "*Correct:* Add it to the allow list."),
         (60, 630, plain, 10, "**app** Write it small. Never call it a program, and say what the app is for whenever it"),
         (60, 617, plain, 10, "is not plain."),
         (74, 595, plain, 10, "Say it once."), (74, 575, plain, 10, "Say it well."), (60, 595, plain, 10, "•"), (60, 575, plain, 10, "•")],
        [(60, 720, bold, 20, "Units"), (60, 690, plain, 10, "Write the unit after the number, with a space between the two of them, always."),
         (60, 660, bold, 8, "Unit"), (200, 660, bold, 8, "Symbol"), (60, 635, plain, 8, "meter"), (200, 635, plain, 8, "m"), (60, 610, plain, 8, "gram"), (200, 610, plain, 8, "g")],
    ]
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let context = try #require(CGContext(file as CFURL, mediaBox: &box, nil))
    for page in drawn {
        context.beginPDFPage(nil)
        for words in page {
            context.textPosition = CGPoint(x: words.x, y: words.y)
            let line = NSMutableAttributedString()
            for (index, piece) in words.text.split(separator: "*", omittingEmptySubsequences: true).enumerated() {
                let font = index == 0 && words.text.hasPrefix("**") ? bold : index == 0 && words.text.hasPrefix("*") ? italic : words.font
                line.append(NSAttributedString(string: String(piece), attributes: [.font: try #require(NSFont(name: font, size: words.size))]))
            }
            CTLineDraw(CTLineCreateWithAttributedString(line), context)
        }
        context.endPDFPage()
    }
    context.closePDF()
    let guide = try #require(PDFDocument(url: file)), root = PDFOutline()
    func item(_ title: String, _ page: Int) -> PDFOutline {
        let item = PDFOutline()
        item.label = title
        item.destination = guide.page(at: page).map { PDFDestination(page: $0, at: CGPoint(x: 0, y: 792)) }
        return item
    }
    let letters = item("Words", 1)
    for (index, letter) in "ABCDEFGHIJKLMNOPQRSTUVWXYZ".enumerated() { letters.insertChild(item(String(letter), 1), at: index) }
    root.insertChild(letters, at: 0)
    root.insertChild(item("Units", 2), at: 1)
    guide.outlineRoot = root
    return guide
}

@Test func theStyleGuidesEntriesAreReadFromTheLookOfItsLines() throws {
    let desk = try Desk()
    let entries = try StyleGuideReader(drawnGuide(at: desk.home.directory.appendingPathComponent("guide.pdf")), scratch: desk.home.directory).entries().map(\.entry)
    #expect(entries.first { $0.title == "allow list" }?.text == """
        Use this for what is let in, and write it as two words in every place where it stands.

        > *Correct:* Add it to the allow list.
        """)
    #expect(entries.first { $0.title == "app" }?.text == """
        Write it small. Never call it a program, and say what the app is for whenever it is not plain.

        - Say it once.
        - Say it well.
        """)
    #expect(entries.first { $0.title == "Units" }?.text == """
        Write the unit after the number, with a space between the two of them, always.

        | **Unit** | **Symbol** |
        |---|---|
        | meter | m |
        | gram | g |
        """)
}

@Test func aTermGivesItsEntryAndOtherWordsTheEntriesThatHoldThem() throws {
    let desk = try Desk()
    func ask(_ words: String) -> String { desk.said { try desk.downloads.searchStyle(Input(["words": words])) } }
    #expect(ask("login").hasPrefix("refused: Apple's Style Guide is not on this Mac yet."))
    let entries = [("checkbox", "Select it."), ("login (n., adj.), log in (v.)", "Use *log in to*. See checkbox."), ("commas", "Use a serial comma before *and*.")]
    try desk.downloads.keep(StyleGuide(downloaded: "2026-01-02", edition: "2026-01-01", entries: entries.map { .init(part: "A–Z", title: $0.0, text: $0.1) }), as: "style-guide.json")
    #expect(ask("log in") == "# login (n., adj.), log in (v.)  (A–Z)\n\nUse *log in to*. See checkbox.")
    #expect(ask("check boxes") == "# checkbox  (A–Z)\n\nSelect it.")
    #expect(ask("checkbox").hasSuffix("Also with these words: login (n., adj.), log in (v.)"))
    #expect(ask("serial comma").hasPrefix("commas  (A–Z)\n    Use a serial comma"))
    #expect(ask("teleport").hasPrefix("refused: Apple's Style Guide holds none of these words."))
    let many = (1...12).map { StyleGuide.Entry(part: "A–Z", title: "app \($0)", text: "An app.") } + [.init(part: "A–Z", title: "app", text: "Small.")]
    try desk.downloads.keep(StyleGuide(downloaded: "2026-01-02", edition: "2026-01-01", entries: many), as: "style-guide.json")
    #expect(ask("app").hasSuffix("… 4 more: ask again with offset: 8"))
}

// MARK: SF Symbols

/// A simulator's list of SF Symbols, as Apple keeps it, and the answer of `simctl` that leads to it.
private func symbols(in home: URL) throws -> Runner {
    let runtime = home.appendingPathComponent("runtime"), glyphs = runtime.appendingPathComponent("System/Library/CoreServices/CoreGlyphs.bundle")
    try FileManager.default.createDirectory(at: glyphs, withIntermediateDirectories: true)
    let years = ["2019": ["iOS": "13.0"], "2024": ["iOS": "18.0"]]
    let lists: [String: Any] = [
        "name_availability.plist": ["symbols": ["gear": "2019", "gear.fill": "2024", "gear.ar": "2024", "cog": "2019", "brandphone": "2019"], "year_to_release": years],
        "symbol_search.plist": ["gear": ["settings", "wheel"], "brandphone": ["call"]], "symbol_restrictions.strings": ["brandphone": "Only for the phone itself."],
        "name_aliases.strings": ["cog": "gear", "toothed.wheel": "gear"], "nofill_to_fill.strings": ["gear": "gear.fill"],
    ]
    for (name, list) in lists { try PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0).write(to: glyphs.appendingPathComponent(name)) }
    let runtimes = ["runtimes": [["platform": "iOS", "isAvailable": true, "version": "9.0", "runtimeRoot": "/nowhere"],
                                 ["platform": "iOS", "isAvailable": true, "version": "18.2", "name": "iOS 18.2", "buildversion": "99A1", "runtimeRoot": runtime.path]]]
    let listed = try JSONSerialization.data(withJSONObject: runtimes)
    return { _, _ in CommandResult(status: 0, stdout: listed) }
}

@Test func aSymbolIsFoundByItsNameAndByWhatItShows() throws {
    let desk = try Desk(), run = try symbols(in: desk.home.directory)
    func ask(_ words: String) -> String { desk.said { try SFSymbols(run: run).search(Input(["words": words])) } }

    #expect(ask("gear") == "gear  [iOS 13.0+]\n    filled: gear.fill\n    shows: settings, wheel\n\nFrom iOS 18.2 (99A1).")
    #expect(ask("cog").contains("an old name of gear, which is the one to use"))
    // Apple lists some old names nowhere but beside the new one.
    #expect(ask("toothed.wheel").hasPrefix("toothed.wheel\n    an old name of gear, which is the one to use"))
    #expect(ask("settings") == "gear  [iOS 13.0+]\n\nFrom iOS 18.2 (99A1).")
    #expect(ask("call").hasPrefix("brandphone  [iOS 13.0+]  restricted"))
    #expect(ask("gear.ar").hasPrefix("gear.ar  [iOS 18.0+]"))
    #expect(ask(String(repeating: "a.", count: 400) + "b").hasPrefix("refused: words:"))
    #expect(ask("gears.fill").hasPrefix("refused: there is no SF Symbol named gears.fill. The nearest names:\ngear.fill  [iOS 18.0+]"))
}

@Test func theSymbolsThatAProjectNamesAreHeldToApplesList() throws {
    let desk = try Desk(), run = try symbols(in: desk.home.directory), app = try Repository([
        "App/Good.swift": """
            let a = Image(systemName: "gear")  // systemName: "no.comment"
            let b = Label("x.y", systemImage: kind == "gears" ? "gear" : "brandphone")
            if #available(iOS 18.0, *) { Image(systemName: "gear.fill") }
            """,
        "App.xcodeproj/project.pbxproj": "IPHONEOS_DEPLOYMENT_TARGET = 17.0; IPHONEOS_DEPLOYMENT_TARGET = 17.4; RECOMMENDED_IPHONEOS_DEPLOYMENT_TARGET = 15.0;",
    ])
    func check(_ more: [String: Any] = [:]) -> String {
        desk.said { try SFSymbols(run: run).check(Input(["project": app.root.path].merging(more) { $1 })) }
    }
    #expect(check() == """
        3 SF Symbols are named in 1 Swift file. Each is in iOS 18.2 (99A1), by the name it has there, and in iOS 17.0, the oldest the project is built for.

        To look at:
        App/Good.swift:2: brandphone is restricted: Only for the phone itself.
        App/Good.swift:3: gear.fill came with iOS 18.0: nothing is drawn on an older iOS, unless the `#available` in this file keeps it from there
        """)
    try app.write(["App/Bad.swift": """
        Image(systemName: "gears")
        Image(systemName: isOn ? "gear.fill" : "cog")
        Image(systemName: "gear.\\(name)")
        var symbol: String { "gear.fil" }
        let side = Image(systemName: "gear." + kind)
        let other = ["com.example.app", "gear.fill", "person.name"]
        """])
    #expect(check() == """
        refused: 4 faults in the SF Symbols that 2 Swift files name, held to iOS 18.2 (99A1) and to iOS 17.0, the oldest the project is built for:
        App/Bad.swift:1: there is no SF Symbol gears. The nearest: gear, gear.fill
        App/Bad.swift:2: gear.fill came with iOS 18.0: nothing is drawn on an older iOS
        App/Bad.swift:2: cog is an old name of gear
        App/Bad.swift:6: gear.fill came with iOS 18.0: nothing is drawn on an older iOS

        To look at:
        App/Bad.swift:3: "gear.\\(name)" is put together at run time: pass what it can become as `names`
        App/Bad.swift:4: there is no SF Symbol gear.fil. The nearest: gear.fill, if this text is meant as one
        App/Bad.swift:5: "gear." is put together at run time: pass what it can become as `names`
        App/Good.swift:2: brandphone is restricted: Only for the phone itself.
        App/Good.swift:3: gear.fill came with iOS 18.0: nothing is drawn on an older iOS, unless the `#available` in this file keeps it from there
        """)
    #expect(check(["ios": "18.0", "names": ["gear.1"]]).hasPrefix("refused: 3 faults"))
    #expect(check(["ios": "18.0", "names": ["gear.1"]]).contains("\nnames: there is no SF Symbol gear.1. The nearest: gear, gear.fill"))
    // The new name of an old one draws nothing on an iOS that does not have it yet.
    #expect(check(["ios": "12.0"]).contains("cog is an old name of gear, which came with iOS 13.0: the old one is right for as long as the app runs on an older iOS"))
    // What is commented out in a file of settings is none.
    try app.write(["Old.xcconfig": "// IPHONEOS_DEPLOYMENT_TARGET = 12.0\n"])
    #expect(check().contains("and to iOS 17.0, the oldest"))
    #expect(check(["ios": "new"]) == "refused: ios: the oldest iOS the app runs on: 26 or 26.4")
}
