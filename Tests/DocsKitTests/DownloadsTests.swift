import AppKit
@testable import DocsKit
import Foundation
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
/// It answers one request at a time, whichever thread asks, and a test touches the rest while none is under way.
private final class Desk: @unchecked Sendable {
    private let fetching = NSLock()
    let home = IndexHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("ios-docs-test-\(UUID().uuidString)"))
    var sdk = "18.2", pages = DocsKitTests.pages, zip: URL?, asked: [String] = []
    init() throws { try FileManager.default.createDirectory(at: home.directory, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: home.directory) }

    var downloads: Downloads {
        Downloads(home: home, run: { [sdk] argv, timeout in
            argv.contains("--show-sdk-version") ? CommandResult(status: 0, stdout: Data(sdk.utf8)) : try SystemCommand.run(argv, timeout: timeout)
        }, fetch: { [unowned self] address, hosts, _, file in try fetching.withLock {
            asked.append(address)
            if let zip, address == "https://docs-assets.developer.apple.com/published/abc123/SpinningAWidget.zip" { return try FileManager.default.copyItem(at: zip, to: file) }
            guard let page = pages[address] else { throw Refusal("it answered 404") }
            try JSONSerialization.data(withJSONObject: page).write(to: file)
        } })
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
