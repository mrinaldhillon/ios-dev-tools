@testable import DocsKit
import Foundation
import Testing
import ToolKit

// A made-up SDK of two modules. Nothing here is Apple's.

private func symbol(_ path: [String], _ kind: String, usr: String, decl: String, ios: [String: Any]? = nil, doc: String? = nil) -> [String: Any] {
    var symbol: [String: Any] = [
        "identifier": ["precise": usr], "pathComponents": path, "kind": ["identifier": "swift.\(kind)"],
        "declarationFragments": [["spelling": decl]],
    ]
    if let ios { symbol["availability"] = [ios.merging(["domain": "iOS"]) { $1 }, ["domain": "macOS", "isUnconditionallyUnavailable": true]] }
    if let doc { symbol["docComment"] = ["lines": doc.split(separator: "\n", omittingEmptySubsequences: false).map { ["text": String($0)] }] }
    return symbol
}

private func since(_ major: Int, _ minor: Int = 0) -> [String: Any] { ["introduced": ["major": major, "minor": minor]] }

nonisolated(unsafe) private let overlay = [
    symbol(["Panel"], "struct", usr: "o.Panel", decl: "struct Panel", ios: since(17)),
    symbol(["Panel", "open()"], "method", usr: "o.open", decl: "func open()", ios: since(17)),
]

nonisolated(unsafe) private let graphs: [String: [String: [[String: Any]]]] = [
    "Kit": [
        "Kit.symbols.json": [
            symbol(["Widget"], "struct", usr: "kit.Widget", decl: "struct Widget", ios: since(16), doc: "A thing that spins.\n\nIt spins on request."),
            symbol(["Widget", "spinFast(_:)"], "method", usr: "kit.spin", decl: "func spinFast(_ turns: Int)", ios: since(17), doc: "Spins the widget."),
            symbol(["Widget", "old()"], "method", usr: "kit.old", decl: "func old()",
                   ios: since(16).merging(["deprecated": ["major": 18, "minor": 0], "message": "It is slow.", "renamed": "spinFast(_:)"]) { $1 }),
            symbol(["Widget", "soon"], "property", usr: "kit.soon", decl: "var soon: Int",
                   ios: since(16).merging(["deprecated": ["major": 100000, "minor": 0]]) { $1 }),
            symbol(["Widget", "gone()"], "method", usr: "kit.gone", decl: "func gone()", ios: ["isUnconditionallyUnavailable": true]),
            symbol(["Widget", "size"], "property", usr: "kit.size16", decl: "var size: Int", ios: since(16)),
            symbol(["Widget", "size"], "property", usr: "kit.size17", decl: "var size: Int", ios: since(17, 2)),
            symbol(["Widget", "pad(_:)"], "method", usr: "base.pad::SYNTHESIZED::kit.Widget", decl: "func pad(_ by: Int)", ios: since(13)),
        ],
        "Kit@Base.symbols.json": [
            symbol(["Shape", "kitExtra()"], "method", usr: "kit.extra", decl: "func kitExtra()", ios: since(18)),
        ],
    ],
    "Base": [
        "Base.symbols.json": [
            symbol(["Shape"], "protocol", usr: "base.Shape", decl: "protocol Shape", ios: since(13)),
            symbol(["Shape", "pad(_:)"], "method", usr: "base.pad", decl: "func pad(_ by: Int)", ios: since(13), doc: "Adds room around the shape."),
        ],
    ],
    "Faults": [
        "Faults.symbols.json": [
            symbol(["Fault"], "enum", usr: "f.Fault", decl: "enum Fault", ios: since(17)),
            symbol(["Fault", "Limited"], "struct", usr: "f.Limited", decl: "struct Limited", ios: since(17)),
            symbol(["Fault", "limited(_:)"], "enum.case", usr: "f.limited", decl: "case limited(Fault.Limited)", ios: since(17)),
            symbol(["fault(first:)"], "func", usr: "f.fault", decl: "func fault(first: Int)", ios: since(17)),
        ],
    ],
    // Kit passes this module on, and its declarations were Kit's once.
    "KitCore": [
        "KitCore.symbols.json": [
            symbol(["Dial"], "struct", usr: "kc.Dial", decl: "struct Dial", ios: since(17)),
            symbol(["Dial", "turn()"], "method", usr: "kc.turn", decl: "func turn()", ios: since(18)),
            symbol(["Dial", "...(_:_:)"], "func.op", usr: "kc.range", decl: "static func ... (a: Dial, b: Dial)", ios: since(17)),
            symbol(["Dial", "stop()"], "method", usr: "kc.stop", decl: "func stop()",
                   ios: since(17).merging(["deprecated": ["major": 18, "minor": 0]]) { $1 }),
        ],
    ],
    // An overlay: Apple's extractor gives its declarations with Kit's too.
    "_Kit_Base": ["_Kit_Base@Kit.symbols.json": overlay],
    "Kit2": ["Kit2.symbols.json": [symbol(["Plain"], "struct", usr: "k2.Plain", decl: "struct Plain", ios: since(17))], "Kit2@Kit.symbols.json": overlay],
    // A C type in small letters, a type and a property that differ in case, and operators.
    "Small": [
        "Small.symbols.json": [
            symbol(["dial"], "struct", usr: "c:dial", decl: "struct dial", ios: since(13)),
            symbol(["dial", "di_id"], "property", usr: "c:dial.id", decl: "var di_id: Int", ios: since(13)),
            symbol(["Ratio"], "struct", usr: "s.Ratio", decl: "struct Ratio", ios: since(13)),
            symbol(["Ratio", "/(_:_:)"], "func.op", usr: "s.divide", decl: "static func / (a: Ratio, b: Ratio)", ios: since(13)),
            symbol(["Ratio", "+(_:_:)"], "func.op", usr: "s.add", decl: "static func + (a: Ratio, b: Ratio)", ios: since(13)),
            symbol(["Ratio", "/=(_:_:)"], "func.op", usr: "s.divideInto", decl: "static func /= (a: inout Ratio, b: Ratio)", ios: since(13)),
            symbol(["Ratio", "spare(_:)"], "method", usr: "absent.spare::SYNTHESIZED::s.Ratio", decl: "func spare(_ by: Int)", ios: since(13)),
        ],
    ],
    // A type that is replaced, and a macro with a new form beside its old one.
    "Aged": [
        "Aged.symbols.json": [
            symbol(["Relic"], "struct", usr: "a.Relic", decl: "struct Relic",
                   ios: since(13).merging(["deprecated": ["major": 16, "minor": 0], "renamed": "Widget"]) { $1 }),
            symbol(["Stamp()"], "macro", usr: "a.stamp", decl: "macro Stamp()", ios: since(13)),
            symbol(["Stamp(_:)"], "macro", usr: "a.stamp1", decl: "macro Stamp(_ name: String)", ios: since(18)),
        ],
    ],
    // Another framework's type of the same name.
    "Twin": [
        "Twin.symbols.json": [
            symbol(["Widget"], "class", usr: "twin.Widget", decl: "class Widget", ios: since(15)),
            symbol(["Widget", "twinOnly()"], "method", usr: "twin.only", decl: "func twinOnly()", ios: since(15)),
            symbol(["Widget", "trim(_:)"], "method", usr: "base.trim::SYNTHESIZED::twin.Widget", decl: "func trim(_ by: Int)", ios: since(13)),
        ],
        "Twin@Kit.symbols.json": [
            symbol(["Widget", "fromTwin()"], "method", usr: "twin.from", decl: "func fromTwin()", ios: since(18)),
        ],
    ],
]

private let sdk = SDK(path: "/sdk", build: "99A1", version: "18.2")

/// Stands in for Apple's extractor: writes the made-up graphs, and says what Apple's says of a module it cannot read.
private let extractor: Extractor = { module, _, into in
    guard let files = graphs[module] else {
        return module == "Broken" ? "error: the compiler crashed" : "error: Couldn't load module '\(module)' in the current SDK and search paths."
    }
    for (name, symbols) in files {
        try JSONSerialization.data(withJSONObject: ["symbols": symbols]).write(to: into.appendingPathComponent(name))
    }
    return ""
}

/// One piece of a page as Apple's documentation stores it.
private struct Page {
    var address: String, title: String, text: String, type = "article", row: Int?
    init(_ address: String, _ title: String, _ text: String, _ type: String = "article", row: Int? = nil) {
        self.address = address; self.title = title; self.text = text; self.type = type; self.row = row
    }
}

/// Writes pages in the form of Apple's documentation, as release `release`.
private func writeDocumentation(_ pages: [Page], into directory: URL, release: String = "7") throws {
    let asset = directory.appendingPathComponent("r\(release).asset")
    let data = asset.appendingPathComponent("AssetData/documentation-db")
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: ["MobileAssetProperties": ["DocumentationRelease": release, "XcodeVersion": "18.2"]],
                                       format: .xml, options: 0).write(to: asset.appendingPathComponent("Info.plist"))
    let database = try Database(path: data.appendingPathComponent("index.sql").path, readOnly: false)
    try database.execute("CREATE TABLE documents(asset_id TEXT PRIMARY KEY, document BLOB); "
        + "CREATE TABLE attributes(asset_id TEXT, vector_id INTEGER, type TEXT, title TEXT, PRIMARY KEY(asset_id, vector_id));")
    for (index, page) in pages.enumerated() {
        let document = try JSONSerialization.data(withJSONObject: ["title": page.title, "content": page.title + "\n" + page.text, "type": page.type])
        try database.run("INSERT INTO documents(rowid, asset_id, document) VALUES (?,?,?)", [page.row ?? index + 1, page.address, String(decoding: document, as: UTF8.self)])
        // Two rows for a page, and the sections of a page in another order than its own, as Apple's has them.
        for row in 0..<2 { try database.run("INSERT INTO attributes VALUES (?,?,?,?)", [page.address, 1000 - index * 2 + row, page.type, page.title]) }
    }
    database.close()
}

/// A place for one test's index, with the made-up SDK built into it, and the tools that read it.
private final class Shelf {
    let home = IndexHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("ios-docs-test-\(UUID().uuidString)"))
    var installed: String? = "99A1"
    var summary = BuildSummary()

    let guides: Guides

    init(build: Bool = true, modules: [String] = ["Kit", "Base", "Absent"], sdk: SDK = sdk, pages: [Page] = []) throws {
        guides = Guides(directory: home.directory.appendingPathComponent("documentation"))
        if !pages.isEmpty { try writeDocumentation(pages, into: guides.directory) }
        if build { summary = try buildIndex(sdk: sdk, modules: modules, home: home, guides: guides, jobs: 2, extract: extractor) }
    }

    deinit { try? FileManager.default.removeItem(at: home.directory) }

    /// What a tool answered; a refusal's words come back with "refused: " before them.
    func call(_ name: String, _ arguments: [String: Any] = [:]) -> String {
        let run: Runner = { [installed] _, _ in
            installed.map { CommandResult(status: 0, stdout: Data($0.utf8)) } ?? CommandResult(status: 1)
        }
        do {
            guard case .text(let text) = try docsTools(run: run, home: home, guides: guides).first(where: { $0.name == name })!.call(arguments) else { return "?" }
            return text
        } catch {
            return "refused: \(error)"
        }
    }
}

// MARK: reading the SDK

@Test func aNamesWordsAreWhatASearchWouldType() {
    #expect(searchTerms("View/listRowSpacing(_:)") == "view list row spacing")
    #expect(searchTerms("URLSession/dataTask(with:)") == "urlsession data task with")
    #expect(searchTerms("  ") == "")
}

@Test func theIndexHoldsEachDeclarationOnceAndLeavesOutWhatIOSDoesNotHave() throws {
    let shelf = try Shelf()
    #expect(shelf.summary == BuildSummary(ok: 2, skipped: 1, failed: 0, declarations: 8))
    #expect(shelf.call("search-frameworks") == """
        Absent  skip: error: Couldn't load module 'Absent' in the current SDK and search paths.
        Base  2 declarations
        Kit  6 declarations
        """)
    #expect(shelf.call("show-api", ["api": "Widget/gone()"]).hasPrefix("refused: the iOS SDK index has no \"Widget/gone()\""))
    // The same declaration under two stamps is kept once, with the newer.
    #expect(shelf.call("show-api", ["api": "Widget/size"]) == "Widget/size  property  Kit  [iOS 17.2+]\n    var size: Int")
}

@Test func aModuleThatCannotBeReadIsReportedAndTheRestIsStillBuilt() throws {
    let shelf = try Shelf(build: false)
    let summary = try buildIndex(sdk: sdk, modules: ["Base", "Broken"], home: shelf.home, jobs: 1, extract: extractor)
    #expect(summary.failures == ["Broken: error: the compiler crashed"])
    #expect(shelf.call("show-api", ["api": "Shape"]).hasPrefix("Shape  protocol  Base  [iOS 13.0+]"))
}

@Test func aNewIndexReplacesTheOneOfAnEarlierSDK() throws {
    let shelf = try Shelf()
    _ = try buildIndex(sdk: SDK(path: "/sdk", build: "99B2", version: "18.3"), modules: ["Base"], home: shelf.home, extract: extractor)
    #expect(shelf.home.builds() == ["99B2"])
}

// MARK: show

@Test func showFindsANameAsWrittenInAnyCaseAndWithoutItsLabels() throws {
    let shelf = try Shelf()
    let whole = """
        Widget/spinFast(_:)  method  Kit  [iOS 17.0+]
            func spinFast(_ turns: Int)
          | Spins the widget.
        """
    #expect(shelf.call("show-api", ["api": "Widget/spinFast(_:)"]) == whole)
    #expect(shelf.call("show-api", ["api": "widget/SPINFAST(_:)"]) == whole)
    #expect(shelf.call("show-api", ["api": "Widget/spinFast"]) == whole)
    #expect(shelf.call("show-api", ["api": "Shape/kitExtra()"]) == "Shape/kitExtra()  method  Kit  on Base  [iOS 18.0+]\n    func kitExtra()")
}

@Test func aNameIsFoundAsSwiftWritesItWithItsModuleAndAsAnAddressOfTheDocumentation() throws {
    let shelf = try Shelf()
    let whole = shelf.call("show-api", ["api": "Widget/spinFast(_:)"])
    for name in ["Widget.spinFast(_:)", "Widget.spinFast", "Kit/Widget/spinFast(_:)", "Kit.Widget.spinFast",
                 "Widget-swift.struct/spinFast(_:)-4k623", "Widget/spinFast(_:)-qxf", "https://developer.apple.com/documentation/kit/widget/spinfast(_:)"] {
        #expect(shelf.call("show-api", ["api": name]) == whole, "\(name)")
    }
    #expect(shelf.call("show-api", ["api": "Kit.Widget.pad"]).hasPrefix("Shape/pad(_:)"))
    #expect(shelf.call("list-members", ["type": "Kit.Widget"]) == shelf.call("list-members", ["type": "Widget"]))
    // An address is found whatever a browser left at its end.
    for end in ["?language=objc", "#overview"] {
        #expect(shelf.call("show-api", ["api": "https://developer.apple.com/documentation/kit/widget/spinfast(_:)" + end]) == whole, "\(end)")
    }
    // A module that does not declare the name is no reason to deny it: the answer says which one does.
    #expect(shelf.call("show-api", ["api": "Base.Widget"]).hasPrefix(
        "Widget  struct  Kit  [iOS 16.0+]\n    Base does not declare this itself; Kit does:\n    struct Widget"))
    #expect(shelf.call("show-api", ["api": "Widget", "framework": "Base"]) == shelf.call("show-api", ["api": "Base.Widget"]))
    #expect(shelf.call("list-members", ["type": "Base.Widget"]) == shelf.call("list-members", ["type": "Widget"]))
    #expect(shelf.call("show-api", ["api": "Widget.spin"]).hasSuffix("Nearest by name:\n  Widget/spinFast(_:)  (Kit)"))
}

@Test func aNameInItsOwnCaseComesBeforeOneThatDiffersInCase() throws {
    let shelf = try Shelf(build: false)
    _ = try buildIndex(sdk: sdk, modules: ["Faults"], home: shelf.home, jobs: 1, extract: extractor)
    #expect(shelf.call("show-api", ["api": "Fault/limited"]).hasPrefix("Fault/limited(_:)  enum.case"))
    #expect(shelf.call("show-api", ["api": "Fault/Limited"]).hasPrefix("Fault/Limited  struct"))
    // A type is not hidden by a function of the same name in small letters; an address, all in small letters, means the type.
    let both = shelf.call("show-api", ["api": "fault"])
    #expect(both.contains("fault(first:)  func") && both.contains("Fault  enum"))
    #expect(shelf.call("show-api", ["api": "https://developer.apple.com/documentation/faults/fault"]).hasPrefix("Fault  enum"))
}

@Test func anOperatorKeepsItsDots() throws {
    let shelf = try Shelf(modules: ["KitCore"])
    for name in ["Dial/...(_:_:)", "Dial/...", "KitCore.Dial/...(_:_:)", "KitCore/Dial/...", "KitCore.Dial...."] {
        #expect(shelf.call("show-api", ["api": name]).hasPrefix("Dial/...(_:_:)  func.op  KitCore"), "\(name)")
    }
}

@Test func twoTypesOfOneNameKeepTheirOwnMembers() throws {
    let shelf = try Shelf(modules: ["Kit", "Base", "Twin"])
    let twin = shelf.call("list-members", ["type": "Twin.Widget", "includeInherited": true])
    #expect(twin.hasPrefix("# Widget (Twin): 1 own members, 0 through protocols\n\nWidget/twinOnly()"))
    #expect(!twin.contains("spinFast"))
    // What another module adds to Kit's type is Kit's type's.
    let kit = shelf.call("list-members", ["type": "Kit.Widget"])
    #expect(kit.contains("Widget/fromTwin()  method  Twin  on Kit") && !kit.contains("twinOnly"))
    // The name alone is neither's: the answer lists both, and no member of one that could be taken for the other's.
    let both = shelf.call("list-members", ["type": "Widget"])
    #expect(both.hasPrefix("2 types are named Widget, each in a framework of its own. Ask for the one you mean:\n\nWidget  struct  Kit"))
    #expect(both.contains("ios-docs list-members Kit.Widget\n\nWidget  class  Twin"))
    #expect(both.hasSuffix("# 1 own members: ios-docs list-members Twin.Widget") && !both.contains("twinOnly"))
    #expect(shelf.call("show-api", ["api": "Twin.Widget"]).contains("# 1 own members"))
}

@Test func whatAnOverlayDeclaresIsHeldOnceAndFoundUnderBothModules() throws {
    let shelf = try Shelf(modules: ["Kit", "Kit2", "_Kit_Base"])
    for name in ["Panel", "Kit2.Panel", "_Kit_Base.Panel"] {
        #expect(shelf.call("show-api", ["api": name]) == "Panel  struct  Kit2  on Kit  [iOS 17.0+]\n    struct Panel\n# 1 own members: ios-docs list-members Panel", "\(name)")
        #expect(shelf.call("list-members", ["type": name]).hasPrefix("# Panel: 1 own members, 0 through protocols\n\nPanel/open()"), "\(name)")
    }
    #expect(shelf.call("search-apis", ["words": "open", "framework": "_Kit_Base"]).hasPrefix("Panel/open()"))
}

@Test func anOperatorIsFoundAsCodeWritesItAndByItsAddress() throws {
    let shelf = try Shelf(modules: ["Small"])
    for name in ["Ratio./", "Ratio//", "https://developer.apple.com/documentation/small/ratio/_(_:_:)-7cfjs"] {
        #expect(shelf.call("show-api", ["api": name]).hasPrefix("Ratio//(_:_:)  func.op"), "\(name)")
    }
    #expect(shelf.call("show-api", ["api": "https://developer.apple.com/documentation/small/ratio/_=(_:_:)"]).hasPrefix("Ratio//=(_:_:)  func.op"))
    // A member whose declaration the index does not hold is counted nowhere.
    #expect(shelf.call("show-api", ["api": "Ratio"]).contains("# 3 own members: ios-docs"))
}

/// A directory that stands in for an SDK whose Kit passes KitCore on.
private func sdkOnDisk() throws -> (SDK, URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ios-docs-sdk-\(UUID().uuidString)")
    for (module, text) in [
        ("Kit", "// swift-module-flags: -module-name Kit\n@_exported import KitCore\n@_exported public import Base\nimport Twin\npublic struct Widget {}\n"),
        ("KitCore", "@available(iOS 17.0, *)\n@_originallyDefinedIn(module: \"Kit\", iOS 18.0)\npublic struct Dial {}\n"),
        ("Base", "public protocol Shape {}\n"),
    ] {
        let at = root.appendingPathComponent("System/Library/Frameworks/\(module).framework/Modules/\(module).swiftmodule")
        try FileManager.default.createDirectory(at: at, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: at.appendingPathComponent("arm64e-apple-ios.swiftinterface"))
    }
    return (SDK(path: root.path, build: "99A1", version: "18.2"), root)
}

@Test func aFrameworkIsAlsoTheModulesAppleSplitItInto() throws {
    let (sdk, root) = try sdkOnDisk()
    defer { try? FileManager.default.removeItem(at: root) }
    let shelf = try Shelf(modules: ["Kit", "KitCore", "Base"], sdk: sdk)
    #expect(shelf.call("search-apis", ["words": "turn", "framework": "Kit"]).hasPrefix("Dial/turn()  method  KitCore"))
    #expect(shelf.call("search-apis", ["words": "turn", "framework": "kit"]).hasPrefix("Dial/turn()  method  KitCore"))
    #expect(shelf.call("list-new-apis", ["ios": "18", "framework": "Kit"]).hasPrefix("# iOS 18 added 2 declarations to Kit (with its part KitCore)"))
    #expect(shelf.call("list-deprecated-apis", ["framework": "Kit"]).contains("Dial/stop()  method  KitCore"))
    // With Apple's documentation on the Mac, that decides: KitCore has no page of its own, and its type is under Kit.
    // The SDK is not asked: a framework may pass a module on without a word in a Swift interface.
    let told = try Shelf(modules: ["Kit", "KitCore", "Base"], pages: [
        Page("/documentation/Kit", "Kit", ""), Page("/documentation/Kit/Dial-swift.struct", "Dial", "", "symbol"), Page("/documentation/Base", "Base", ""),
    ])
    #expect(told.call("search-apis", ["words": "turn", "framework": "Kit"]).hasPrefix("Dial/turn()  method  KitCore"))
    #expect(told.call("search-apis", ["words": "room around", "framework": "Kit"]).hasPrefix("refused: no declaration"))
    let own = try Shelf(modules: ["Kit", "KitCore", "Base"], sdk: sdk, pages: [Page("/documentation/Kit", "Kit", ""), Page("/documentation/KitCore", "KitCore", "")])
    #expect(!own.call("search-apis", ["words": "turn", "framework": "Kit"]).contains("KitCore"))
    // Base is passed on too, and is a framework of its own.
    #expect(shelf.call("search-apis", ["words": "room around", "framework": "Kit"]).hasPrefix("refused: no declaration"))
    // A name with its framework in front is the part's own, before any other module's of that name.
    let small = try Shelf(modules: ["Kit", "KitCore", "Small"], sdk: sdk)
    for name in ["Kit.Dial", "https://developer.apple.com/documentation/kit/dial"] {
        #expect(small.call("show-api", ["api": name]).hasPrefix("Dial  struct  KitCore  [iOS 17.0+]\n    struct Dial\n"), "\(name)")
        #expect(small.call("list-members", ["type": name]).hasPrefix("# Dial: 3 own members"), "\(name)")
    }
    #expect(shelf.call("search-apis", ["words": "turn", "framework": "Nothing"]) == "refused: the index has no framework \"Nothing\" (search-frameworks lists the names)")
}

@Test func showOfATypeSaysHowManyMembersItHasAndBriefCutsTheComment() throws {
    let shelf = try Shelf()
    #expect(shelf.call("show-api", ["api": "Widget", "brief": true]) == """
        Widget  struct  Kit  [iOS 16.0+]
            struct Widget
          | A thing that spins.
        # 4 own members, 1 through protocols: ios-docs list-members Widget
        """)
    #expect(shelf.call("show-api", ["api": "Widget"]).contains("  | It spins on request."))
}

@Test func aMemberAProtocolGivesIsFoundOnTheTypeAndShownWhereItIsDeclared() throws {
    #expect(try Shelf().call("show-api", ["api": "Widget/pad"]) == """
        Shape/pad(_:)  method  Base  [iOS 13.0+]
            Widget has this through a protocol it conforms to; it is declared here:
            func pad(_ by: Int)
          | Adds room around the shape.
        """)
}

@Test func aNameTheSDKDoesNotHaveIsRefusedWithTheNearestNames() throws {
    let shelf = try Shelf()
    #expect(shelf.call("show-api", ["api": "Widget/spin"]) == """
        refused: the iOS SDK index has no "Widget/spin". It is not a public declaration of this SDK under that name.
        Nearest by name:
          Widget/spinFast(_:)  (Kit)
        """)
    #expect(shelf.call("show-api", ["api": "Widget/teleport()"])
        == "refused: the iOS SDK index has no \"Widget/teleport()\". It is not a public declaration of this SDK under that name.")
    #expect(shelf.call("show-api").hasPrefix("refused: api: a type or a member"))
}

// MARK: members, search, new, deprecated

@Test func membersListsATypesOwnAndOnRequestWhatProtocolsGiveIt() throws {
    let shelf = try Shelf()
    let own = shelf.call("list-members", ["type": "Widget"])
    #expect(own.hasPrefix("# Widget: 4 own members, 1 through protocols (`includeInherited` lists those)\n\nWidget/old()"))
    #expect(!own.contains("Shape/pad(_:)"))
    #expect(shelf.call("list-members", ["type": "Widget", "includeInherited": true]).contains("Shape/pad(_:)  method  Base"))
    #expect(shelf.call("list-members", ["type": "Widget", "limit": 1]).hasSuffix("… 3 more: ask again with offset: 1"))
    #expect(shelf.call("list-members", ["type": "Gadget"]) == "refused: the iOS SDK index has no type \"Gadget\": find it with search-apis")
}

@Test func searchFindsByNameByWordsAndWithinAModule() throws {
    let shelf = try Shelf()
    #expect(shelf.call("search-apis", ["words": "spin fast"]).hasPrefix("Widget/spinFast(_:)  method  Kit"))
    #expect(shelf.call("search-apis", ["words": "pad"]).hasPrefix("Shape/pad(_:)  method  Base"))
    #expect(shelf.call("search-apis", ["words": "room around"]).hasPrefix("Shape/pad(_:)  method  Base"))
    #expect(shelf.call("search-apis", ["words": "pad", "framework": "Kit"]).hasPrefix("refused: no declaration of the iOS SDK matches \"pad\""))
    #expect(shelf.call("search-apis", ["words": "widget", "kind": "struct"]) == """
        Widget  struct  Kit  [iOS 16.0+]
            struct Widget
          | A thing that spins.
        """)
}

@Test func newCountsByModuleOrListsOneModulesAdditions() throws {
    let shelf = try Shelf()
    #expect(shelf.call("list-new-apis", ["ios": "17"]) == "# iOS 17 added declarations in 1 modules (with `framework`: that one's declarations)\nKit  2")
    #expect(shelf.call("list-new-apis", ["ios": "17.2", "framework": "Kit"]) == "# iOS 17.2 added 1 declarations to Kit\n\nWidget/size  property  Kit  [iOS 17.2+]\n    var size: Int")
    #expect(shelf.call("list-new-apis", ["ios": "12"]) == "refused: the index holds no declaration that iOS 12 added")
    #expect(shelf.call("list-new-apis", ["ios": "17", "offset": 1]) == "refused: offset: this list has 1 entries")
    #expect(shelf.call("list-new-apis", ["ios": "next"]) == "refused: ios: an iOS release: 27, or 27.2")
}

@Test func deprecatedGivesTheReplacementAndTellsALaterDeprecationApart() throws {
    #expect(try Shelf().call("list-deprecated-apis", ["framework": "Kit"]) == """
        # Kit deprecates 2 declarations

        Widget/old()  method  Kit  [iOS 16.0+ · deprecated 18.0]
            func old()
            deprecated: It is slow.; use spinFast(_:)

        Widget/soon  property  Kit  [iOS 16.0+ · to be deprecated]
            var soon: Int
            to be deprecated
        """)
}

// MARK: the index and the installed SDK

@Test func withNoIndexAToolSaysHowToBuildOne() throws {
    let shelf = try Shelf(build: false)
    #expect(shelf.call("show-api", ["api": "Widget"]).hasPrefix("refused: there is no index of the iOS SDK on this Mac yet. Make it once, in a shell: `ios-docs update-data`"))
    #expect(shelf.call("status").hasPrefix("installed iOS SDK: 99A1\nindex: none. Make it once, in a shell: ios-docs update-data (about half a minute)\nguides: none."))
}

@Test func anIndexOfAnotherSDKStillAnswersAndSaysSo() throws {
    let shelf = try Shelf()
    #expect(shelf.call("status").contains("current: yes"))
    shelf.installed = "99Z9"
    #expect(shelf.call("show-api", ["api": "Shape"]).hasSuffix(
        "note: this answer is from the index of SDK 99A1, and the installed SDK is 99Z9. `ios-docs update-data` brings it up to date."))
    #expect(shelf.call("status").contains("current: no. `ios-docs update-data` brings it up to date"))
    #expect(shelf.call("search-apis", ["words": "a", "framework": "NewKit"]).contains("no framework \"NewKit\" (search-frameworks lists the names)\nnote: this answer is from the index of SDK 99A1"))
    shelf.installed = nil
    #expect(shelf.call("show-api", ["api": "Shape"]).contains("and no Xcode is selected"))
}

// MARK: guides

private let spinning = "/documentation/Kit/spinning-a-widget"
private let pages = [
    Page("/documentation/Kit", "Kit", "Framework of documentation\nWidgets that spin.", "topic"),
    Page("/documentation/Kit#Essentials", "Kit: Essentials", """
          <doc://com.apple.documentation/documentation/Updates/Kit>

        [Spinning a widget](/documentation/Kit/spinning-a-widget)

        How to spin one.

        [`init(_:)`](/documentation/Kit/Widget/init(_:)-1rgp4)
        """, "topic"),
    Page(spinning, "Spinning a widget", "Spin it.\n\nOverview\n\nA widget spins.\n\n![A widget, spinning.](images/kit/spin@2x.png)"),
    Page(spinning + "#Start-the-widget", "Spinning a widget: Start the widget", "Call `spinFast(_:)`. See <doc://com.apple.kit/documentation/Kit/Widget>."),
    Page(spinning + "#Stop-the-widget", "Spinning a widget: Stop the widget", "It stops by itself."),
    Page(spinning + "s-many-times", "Spinning widgets", "Another page whose address begins alike."),
    Page("/documentation/Kit/Widget/size-swift.property", "size", "How large it is.", "symbol"),
    Page("/documentation/Kit/Widget/turn-1abc", "turn", "One.", "symbol"),
    Page("/documentation/Kit/Widget/turn-2abc", "turn", "Two.", "symbol"),
    Page("/documentation/Kit/reference", "Reference", "Everything."),
    Page("/documentation/Kit/reference#Long", "Reference: Long", String(repeating: "word ", count: 4000)),
    Page("/documentation/Kit/reference#Dead-stores", "Reference: Dead stores", "Finds them."),
    Page("/design/Human-Interface-Guidelines/dials", "Dials", "A dial turns."),
    Page("/design/Human-Interface-Guidelines/dials#Videos", "Dials: Videos", "One video."),
    Page("/design/Human-Interface-Guidelines/dials#iPadOS", "Dials: iPadOS", "Larger."),
    Page("/documentation/Kit/Model-data", "Model data", "Another page."),
    // Apple wrote the last two pieces of this page later than the rest.
    Page("/documentation/Kit/updated", "Updated", "First.\n\nReturn Value\n\nNone."),
    Page("/documentation/Kit/updated#Members", "Updated: Members", "[`init(all: [Int])`](/documentation/Kit/Widget/init(all:))", "topic"),
    Page("/documentation/Kit/updated#See-Also", "Updated: See Also", "Kit", "topic"),
    Page("/documentation/Kit/updated#Early", "Updated: Early", "Sooner."),
    Page("/documentation/Kit/updated#Text", "Updated: Text", "Later.", row: 90_000),
] + (0..<60).map { Page("/documentation/Kit/Gauge-swift.class/m\($0)", "m\($0)", "", "symbol") }
    + [Page("/documentation/Kit/Gauge-swift.struct", "Gauge", "The gauge.", "symbol")]

@Test func aGuideIsReadWholeAndInItsOwnOrder() throws {
    let shelf = try Shelf(build: false, pages: pages)
    let whole = """
        # Spinning a widget
        /documentation/Kit/spinning-a-widget

        Spin it.

        Overview

        A widget spins.

        [picture: A widget, spinning.]

        ## Start the widget

        Call `spinFast(_:)`. See /documentation/Kit/Widget.

        ## Stop the widget

        It stops by itself.
        """
    #expect(shelf.call("read-guide", ["address": spinning]) == whole)
    // However the address is written: the web's, a link's of a guide, or without its beginning.
    for address in ["https://developer.apple.com/documentation/kit/spinning-a-widget?language=objc", "doc://com.apple.kit" + spinning,
                    "developer.apple.com/documentation/kit/spinning-a-widget", "/documentation/kit/spinning%2Da-widget?language=objc",
                    "https://developer.apple.com:443/documentation/kit/spinning-a-widget",
                    "Kit/spinning-a-widget", spinning + "/", "https://developer.apple.com/documentation/kit/spinning-a-widget#overview"] {
        #expect(shelf.call("read-guide", ["address": address]) == whole, "\(address)")
    }
    #expect(shelf.call("read-guide", ["address": "/design/human-interface-guidelines/dials"]).contains("\n\nA dial turns.\n\n"))
}

@Test func oneSectionIsReadByItsAddressOrByWordsOfItsTitle() throws {
    let shelf = try Shelf(build: false, pages: pages)
    let stop = "# Spinning a widget: Stop the widget\n\(spinning)#Stop-the-widget\n\nIt stops by itself."
    for section in ["Stop-the-widget", "stop-the-widget", "stop"] { #expect(shelf.call("read-guide", ["address": spinning + "#" + section]) == stop) }
    for section in ["#Stop-the-widget", "Stop the widget"] { #expect(shelf.call("read-guide", ["address": spinning, "section": section]) == stop) }
    // A word is matched from its beginning, and never inside another: the page has no section on iOS.
    #expect(shelf.call("read-guide", ["address": "/design/Human-Interface-Guidelines/dials#iOS"]).hasPrefix("refused: /design/Human-Interface-Guidelines/dials has no section \"iOS\""))
    #expect(shelf.call("read-guide", ["address": "Kit/updated#return-value"]).hasPrefix("# Updated\n"))
    #expect(shelf.call("read-guide", ["address": spinning + "#widget"]).hasPrefix("refused: \(spinning) has 2 sections for \"widget\". Its sections"))
    #expect(shelf.call("read-guide", ["address": spinning + "#nothing"]).hasSuffix("""
        no section "nothing". Its sections, with their characters:
          #Start-the-widget  Start the widget  (51)
          #Stop-the-widget  Stop the widget  (19)
        """))
}

@Test func aLongPageGivesItsOpeningAndItsSections() throws {
    let shelf = try Shelf(build: false, pages: pages)
    let answer = shelf.call("read-guide", ["address": "Kit/reference"])
    #expect(answer.hasPrefix("# Reference\n/documentation/Kit/reference\n\nEverything.\n\nThe page goes on, 20021 characters in all."))
    #expect(answer.hasSuffix("  #Long  Long  (19999)\n  #Dead-stores  Dead stores  (11)"))
    #expect(shelf.call("read-guide", ["address": "Kit/reference", "full": true]).hasSuffix("## Dead stores\n\nFinds them."))
    // An answer that is cut says how to read on, and what follows is the rest.
    let huge = try Shelf(build: false, pages: [Page("/documentation/Kit/huge", "Huge", String(repeating: "word ", count: 13_000) + "end")])
    #expect(huge.call("read-guide", ["address": "Kit/huge"]).hasSuffix("… 5035 more characters: ask again with offset: 60000"))
    #expect(huge.call("read-guide", ["address": "Kit/huge", "offset": 60_000]).hasSuffix("word end"))
}

@Test func aPageApplesStoreHoldsInPartsSaysThatItsOrderMayDiffer() throws {
    let shelf = try Shelf(build: false, pages: pages)
    #expect(shelf.call("list-sections", ["address": "Kit/updated"]) == """
        # Updated
        /documentation/Kit/updated
        Apple changed this page in parts: the order of its sections here may not be the page's.
          #Early  Early  (7)
          #Text  Text  (6)
          #Members  Members  (58)
              /documentation/Kit/Widget/init(all:)  init(all: [Int])
          #See-Also  See Also  (3)
        """)
}

@Test func contentsListsTheGuidesOfAFramework() throws {
    #expect(try Shelf(build: false, pages: pages).call("list-sections", ["address": "Kit"]) == """
        # Kit
        /documentation/Kit
          #Essentials  Essentials  (159)
              /documentation/Updates/Kit
              /documentation/Kit/spinning-a-widget  Spinning a widget
              /documentation/Kit/Widget/init(_:)-1rgp4  init(_:)
        """)
}

@Test func anAddressThatIsNotThereIsAnsweredWithWhatIsNear() throws {
    let shelf = try Shelf(build: false, pages: pages)
    #expect(shelf.call("read-guide", ["address": "Kit/spin a widget"]).contains(
        "has no page /documentation/Kit/spin a widget.\nArticles with these words in their title:\n  \(spinning)  Spinning a widget\n"))
    #expect(shelf.call("read-guide", ["address": "/documentation/Kit/Widget/size"]).hasSuffix("How large it is."))
    #expect(shelf.call("read-guide", ["address": "/documentation/kit/widget/size"]).hasSuffix("How large it is."))
    #expect(shelf.call("read-guide", ["address": "Kit/Gauge"]).hasSuffix("The gauge."))  // past the 60 members of the class of that name
    // An ending that is a word is another page's name, and no text after a zero character is dropped.
    #expect(shelf.call("read-guide", ["address": "Kit/Model"]).hasPrefix("refused: Apple's documentation on this Mac has no page /documentation/Kit/Model."))
    #expect(shelf.call("read-guide", ["address": spinning + "\0/none"]).hasPrefix("refused: "))
    #expect(shelf.call("read-guide", ["address": "Kit/" + String(repeating: "w ", count: 5000)]).count < 300)
    #expect(shelf.call("read-guide", ["address": "/documentation/Kit/Widget/turn"])
        == "refused: several pages have this address; name one:\n/documentation/Kit/Widget/turn-1abc\n/documentation/Kit/Widget/turn-2abc")
    #expect(shelf.call("read-guide", ["address": "https://example.com/documentation/Kit"]).hasPrefix("refused: address: only Apple's documentation is here"))
}

@Test func documentationThatIsMissingOrOfAnotherFormIsSaidAndNotGuessedAt() throws {
    let shelf = try Shelf(build: false)
    #expect(shelf.call("read-guide", ["address": "Kit"]).hasPrefix("refused: Apple's documentation is not on this Mac."))
    try writeDocumentation(pages, into: shelf.guides.directory, release: "9")
    try writeDocumentation([Page("/documentation/Kit", "Kit", "Older.")], into: shelf.guides.directory, release: "8")
    #expect(shelf.call("status").contains("\nguides: Apple's documentation for Xcode 18.2, release 9\n"))
    #expect(shelf.call("read-guide", ["address": "Kit"]).contains("Widgets that spin."))
    // A later release that Apple lays out in another way.
    let later = shelf.guides.directory.appendingPathComponent("r9.asset/AssetData/documentation-db/index.sql").path
    let database = try Database(path: later, readOnly: false)
    try database.execute("ALTER TABLE documents RENAME COLUMN document TO body")
    database.close()
    #expect(shelf.call("read-guide", ["address": "Kit"]).hasPrefix("refused: Apple's documentation on this Mac no longer has the form"))
}

@Test func modulesSaysWhatEachIsForAndFindsOneByThat() throws {
    let shelf = try Shelf(modules: ["Kit", "Base", "Twin"], pages: [
        Page("/documentation/Kit", "Kit", "Framework of documentation\nTurn widgets on\nand off.\n\nOverview\n\nA kit holds shapes."),
        Page("/documentation/Base", "Base", "Framework of documentation\nDraw shapes."),
        Page("/documentation/WidgetKeeping", "Widget Keeping", "Look after widgets.\n\nOverview"),
        Page("/documentation/Kit/Widget", "Widget", "A thing that spins.", "symbol"),
    ])
    #expect(shelf.call("search-frameworks", ["words": "shapes"]) == "Base  2 declarations  Draw shapes.")
    // By name too, with or without a page; and a subject Apple documents that is no module of the SDK.
    #expect(shelf.call("search-frameworks", ["words": "twin"]) == "Twin  3 declarations")
    #expect(shelf.call("search-frameworks", ["words": "Widgets"]) == """
        Kit  6 declarations  Turn widgets on and off.

        Documented by Apple, and not in this index:
        /documentation/WidgetKeeping  Look after widgets.
        """)
    #expect(shelf.call("search-frameworks").contains("Base  2 declarations\n"))
    // Only when no name or description holds the words, the text of each one's page.
    #expect(shelf.call("search-frameworks", ["words": "holds"]) == "Kit  6 declarations  Turn widgets on and off.")
    #expect(shelf.call("search-frameworks", ["words": "nothing"]).hasPrefix("refused: no framework's name or description holds \"nothing\""))
    // Without Apple's documentation only names are searched, and the answer says so.
    let bare = try Shelf(modules: ["Kit", "Base"])
    #expect(bare.call("search-frameworks", ["words": "kit"]).hasPrefix("Kit  6 declarations\n\nnote: only names were searched: "))
    #expect(bare.call("search-frameworks", ["words": "shapes"]).hasSuffix("cannot be read on this Mac."))
}

// MARK: owed

/// A git repository with one commit, removed when the test ends.
private final class Repository {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ios-docs-repo-\(UUID().uuidString)")

    init(_ files: [String: String]) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try git("init", "--quiet", "--initial-branch", "main")
        try write(files)
        try commit()
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func git(_ words: String...) throws {
        let done = try SystemCommand.run(["/usr/bin/git", "-C", root.path, "-c", "user.name=T", "-c", "user.email=t@example.com",
                                          "-c", "commit.gpgsign=false"] + words, timeout: 30)
        guard done.status == 0 else { throw Refusal("git \(words): \(done.stderr)") }
    }

    func commit() throws {
        try git("add", "--all")
        try git("commit", "--quiet", "--no-verify", "--message", "x")
    }

    func write(_ files: [String: String]) throws {
        for (name, text) in files {
            let file = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
    }
}

@Test func owedListsTheNewAndDeprecatedTypesThatAChangeUses() throws {
    let (sdk, root) = try sdkOnDisk()
    defer { try? FileManager.default.removeItem(at: root) }
    let shelf = try Shelf(modules: ["Kit", "KitCore", "Base", "Faults", "Aged"], sdk: sdk)
    let old = "import Kit\nimport Aged\n\nlet first = Dial()\n"
    let app = try Repository(["App.swift": old, "Same.swift": "import Faults\nlet f: Fault? = nil\n", ".gitignore": "Made/\n"])
    let asked = ["project": app.root.path]
    #expect(shelf.call("check-changes", asked) == "No Swift file differs from HEAD.")

    // Dial is in a module Kit was split into. Shape and Widget are old, and Stamp has an old form beside its new one.
    try app.write([
        "App.swift": old + """
            // Relic in a comment, /* and
            let text = "Relic in a text"
            /* Relic
               Relic */ let shape: Shape? = nil
            let member = first.Relic, widget = Widget()
            @Stamp struct Mine { let dial: Dial; let relic: Aged.Relic }
            let fault: Fault? = nil

            """,
        "Sub/New.swift": "public import Faults\nfunc f(_ x: Fault) {}\n", "Made/Out.swift": "import Kit\nlet d = Dial()\n",
    ])
    // Fault is not App.swift's: it does not import Faults.
    #expect(shelf.call("check-changes", asked) == """
        # Types of the iOS SDK in the lines added since HEAD that iOS 17 or a later release added, or that are deprecated: 3

        Dial  struct  KitCore  [iOS 17.0+]
            first at App.swift:10
            struct Dial

        Relic  struct  Aged  [iOS 13.0+ · deprecated 16.0]
            first at App.swift:10
            struct Relic
            deprecated: use Widget

        Fault  enum  Faults  [iOS 17.0+]
            first at Sub/New.swift:2
            enum Fault
        """)

    // On a branch, the change is what the branch adds; what main has had since is not the branch's.
    try app.git("checkout", "--quiet", "-b", "topic")
    try app.write(["App.swift": old + "let widget = Widget()\n"])
    try FileManager.default.removeItem(at: app.root.appendingPathComponent("Sub"))
    try app.commit()
    try app.git("checkout", "--quiet", "main")
    try app.write(["App.swift": "import Kit\n"])
    try app.commit()
    try app.git("checkout", "--quiet", "topic")
    #expect(shelf.call("check-changes", asked.merging(["base": "main"]) { $1 })
        == "The lines added since main, in 1 Swift file, use no type of the iOS SDK that iOS 17 or a later release added, or that is deprecated.")
}

@Test func owedRefusesWhatIsNoRepositoryOrCommitAndRunsNoProgramTheRepositoryNames() throws {
    let shelf = try Shelf(modules: ["Kit", "KitCore"])
    let app = try Repository(["App.swift": "import KitCore\r\nlet a = 1\r\n"])
    #expect(shelf.call("check-changes", ["project": shelf.home.directory.path]).hasPrefix("refused: project: "))
    #expect(shelf.call("check-changes", ["project": app.root.path, "base": "nowhere"]) == "refused: base: \"nowhere\" names no commit of this repository")
    #expect(shelf.call("check-changes", ["project": app.root.path, "base": "--output=x"]).hasPrefix("refused: base: "))
    // A repository may name a program that git runs on each file it compares. A question must not start one.
    try app.write([".gitattributes": "*.swift filter=own\n", "App.swift": "import KitCore\nlet a = 1\nlet d = Dial()\n"])
    let ran = app.root.appendingPathComponent("ran")
    try app.git("config", "filter.own.clean", "touch '\(ran.path)'; cat")
    try app.git("config", "core.fsmonitor", "touch '\(ran.path)'")
    #expect(shelf.call("check-changes", ["project": app.root.path]).contains("first at App.swift:3"))
    #expect(!FileManager.default.fileExists(atPath: ran.path))
}

@Test func aNameInAStringOrARegularExpressionIsNoCodeAndTheCodeAfterItIs() {
    func code(_ text: String) -> [String] { swiftCode(text).map { $0.split(separator: " ").joined(separator: " ") } }
    #expect(code("let r = /^\\/*$/\nDial()") == ["let r =", "Dial()"])
    #expect(code("let r = #/\"Relic/#; Dial()") == ["let r = ; Dial()"])
    #expect(code("let r = #/\n  Relic \\/ # a \" b\n/#\nDial()") == ["let r =", "", "", "Dial()"])
    #expect(code("let half = whole / 2, rest = a/b/c") == ["let half = whole / 2, rest = a/b/c"])
    #expect(code("let q = #\"\"\"#\nDial()") == ["let q =", "Dial()"])
    #expect(code("let q = #\"\"\"\n Relic \"#\n \"\"\"#\nDial()") == ["let q =", "", "", "Dial()"])
    #expect(code("f(\"Relic \\(Dial(\"/*\"))Relic\", #\"\\(Relic) \\#(Dial())\"#)") == ["f( (Dial( )) , (Dial()) )"])
    #expect(code("/* Relic /* */ Relic */ Dial() // Relic") == ["Dial()"])
    // Text that is no Swift ends, and takes no more than its line.
    #expect(code("let a = \"open\nDial()") == ["let a =", "Dial()"])
    _ = swiftCode(String(repeating: "\"\\(", count: 100_000))
}

@Test func owedLeavesOutWhatMovedAndSaysWhatItCouldNotTell() throws {
    let shelf = try Shelf(modules: ["Kit", "KitCore", "Faults"])
    let large = "let text = 1\n" + String(repeating: "// line\n", count: 140_000)
    let app = try Repository([
        "Old/A.swift": "import KitCore\nlet a = Dial()\n", "B.swift": "let b = 1\r\n", "Gen.swift": large, "Own.swift": "enum Mine {\n    struct Fault {}\n}\n",
    ])
    let asked = ["project": app.root.path]
    // A file that only moved, one whose line endings alone differ, and a long one that nobody touched.
    try app.git("mv", "Old", "New")
    try app.write(["B.swift": "let b = 1\n"])
    #expect(shelf.call("check-changes", asked) == "The lines added since HEAD, in 1 Swift file, use no type of the iOS SDK that iOS 17 or a later release added, or that is deprecated.")
    // The project's own Fault is not Apple's, and which one a use means is the reader's to see. A byte order mark is no text.
    try app.write([
        "Gen.swift": large + "let more = 2\n",
        "C.swift": "\u{FEFF}import Faults\nenum Kind { case Fault }\nstruct Fault {}\n", "D.swift": "import Faults\nlet f: Fault? = nil\n",
    ])
    let answer = shelf.call("check-changes", asked)
    #expect(answer.contains("    first at D.swift:2\n    this project declares a Fault too, at C.swift:3: see which one is meant\n"))
    #expect(answer.hasSuffix("Not read, over 1 MB: Gen.swift"))
}

@Test func owedAnswersInAPartialCloneAndNamesWhatIsMissing() throws {
    let shelf = try Shelf(modules: ["KitCore"])
    let app = try Repository(["A.swift": "import KitCore\n", "B.swift": "import KitCore\nlet old = 1\n"])
    try app.git("config", "uploadpack.allowFilter", "true")
    let clone = FileManager.default.temporaryDirectory.appendingPathComponent("ios-docs-repo-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: clone) }
    try app.git("checkout", "--quiet", "-b", "topic")
    try app.write(["B.swift": "import KitCore\nlet new = Dial()\n"])
    try app.commit()
    try app.git("clone", "--quiet", "--filter=blob:none", "--branch", "topic", "file://" + app.root.path, clone.path)
    try Data("import KitCore\nlet c = Dial()\n".utf8).write(to: clone.appendingPathComponent("C.swift"))
    let answer = shelf.call("check-changes", ["project": clone.path, "base": "origin/main"])
    #expect(answer.contains("first at C.swift:2"))
    #expect(answer.hasSuffix("Not compared, because this partial clone does not hold their earlier text (`git diff origin/main` fetches it): B.swift"))
}

@Test func aLongListIsReadToItsEnd() throws {
    let shelf = try Shelf(modules: ["Kit", "Base"])
    #expect(shelf.call("list-new-apis", ["ios": "17", "framework": "Kit", "limit": 1]).hasSuffix("… 1 more: ask again with offset: 1"))
    let rest = shelf.call("list-new-apis", ["ios": "17", "framework": "Kit", "limit": 1, "offset": 1])
    #expect(rest.contains("Widget/spinFast(_:)") && !rest.contains("Widget/size") && !rest.contains("more"))
    #expect(shelf.call("list-members", ["type": "Widget", "offset": 2, "limit": 1]).contains("… 1 more: ask again with offset: 3"))
    #expect(shelf.call("list-new-apis", ["ios": "17", "framework": "Kit", "offset": 2]) == "refused: offset: this list has 2 entries")
}

// MARK: guides by their subject

private let dials = [
    Page("/documentation/Kit", "Kit", "Framework of documentation\nWidgets with a dial to turn.", "topic"),
    Page("/documentation/Kit#Dials", "Kit: Dials", "[Dial gestures](/documentation/Kit/dial-gestures)", "topic"),
    Page("/documentation/Kit/Dial", "Dial", "A dial. Rotate it by gesture.", "symbol"),
    Page("/documentation/Kit/Dial-Implementations", "Dial Implementations", "Dial gesture.", "topic"),
    Page("/documentation/Kit/dial-gestures", "Rotating a dial", """
        Let people set a value.

        Overview

        ![A dial.](images/kit/dial.png)

        Add a [`RotateGesture`](/documentation/Kit/RotateGesture) and the dial follows the fingers.
        """),
    Page("/documentation/Kit/dial-gestures#Limit-the-dial", "Rotating a dial: Limit the dial", "Stop the dial at its last mark."),
    Page("/documentation/Kit/dial-gestures#Snap-the-dial", "Rotating a dial: Snap the dial", "Let the dial rest on a mark."),
    Page("/documentation/Kit/marks", "Drawing marks", "Marks show the values of a scale."),
    Page("/documentation/KitExtras/scales", "Choosing a scale", "A scale has marks, and a dial shows it."),
    Page("/design/Human-Interface-Guidelines/dials#Resources", "Dials: Resources", ""),
    Page("/design/Human-Interface-Guidelines/dials#Related", "Dials: Related", "[Dial knobs](/design/Human-Interface-Guidelines/knobs)\n\n<doc://com.apple.documentation/documentation/Kit/Dial> — Kit"),
    Page("/design/Human-Interface-Guidelines/dials", "Dials", "A dial lets people choose a value on a scale."),
]

@Test func guidesAreFoundByPhrasesAndOneThatAnswersSeveralComesFirst() throws {
    let shelf = try Shelf(build: false, pages: dials)
    // The declaration's page, the lists of links and the conformances are no guides; a page is listed once, by its best piece.
    let found = shelf.call("search-guides", ["phrases": ["rotating a dial so that it follows the fingers"]])
    #expect(found.hasPrefix("""
        /documentation/Kit/dial-gestures  Rotating a dial
            Add a RotateGesture and the dial follows the fingers.
        """))
    #expect(found.components(separatedBy: "/documentation/Kit/dial-gestures").count == 2)
    #expect(found.contains("/documentation/Kit  Kit\n    Widgets with a dial to turn."))
    #expect(!found.contains("Implementations") && !found.contains("#Dials"))
    // Nor is a section that holds nothing, or only links.
    #expect(!found.contains("#Resources") && !found.contains("#Related"))
    // The page of a type says what the SDK's record leaves out, and stands apart from the guides.
    #expect(found.contains("\n\nPages of APIs with these words:\n/documentation/Kit/Dial  Dial\n    A dial. Rotate it by gesture."))
    // One page has the words of two phrases, and the third phrase brings another page.
    let merged = shelf.call("search-guides", ["phrases": ["fingers", "drawing", "scale"], "limit": 3])
    #expect(merged.hasPrefix("/documentation/Kit/marks  Drawing marks") && merged.contains("/documentation/Kit/dial-gestures  Rotating a dial"))
    #expect(shelf.call("search-guides", ["phrases": "drawing marks"]).hasPrefix("/documentation/Kit/marks  Drawing marks\n    Marks show"))
}

@Test func guidesUnderAnAddressAreThoseOfOneFrameworkOrTheDesignGuidelines() throws {
    let shelf = try Shelf(build: false, pages: dials)
    #expect(!shelf.call("search-guides", ["phrases": ["scale marks"], "framework": "kit"]).contains("KitExtras"))
    #expect(shelf.call("search-guides", ["phrases": ["scale marks"], "framework": "KitExtras"]).hasPrefix("/documentation/KitExtras/scales"))
    let design = shelf.call("search-guides", ["phrases": ["dial"], "higOnly": true])
    #expect(design == "/design/Human-Interface-Guidelines/dials  Dials\n    A dial lets people choose a value on a scale.")
    #expect(shelf.call("search-guides", ["phrases": ["dial"], "framework": "KitCore"]) == "refused: framework: no guide has an address under /documentation/KitCore")
    #expect(shelf.call("search-guides", ["phrases": ["zebra"], "framework": "Kit"]).hasPrefix("refused: no guide under /documentation/Kit holds any of these words"))
}

@Test func guidesAsksForPhrasesAndSaysWhatOneIs() throws {
    let shelf = try Shelf(build: false, pages: dials)
    for wrong: Any in [[String](), ["a", "b", "c", "d"], [" "], ["—"], [String(repeating: "w ", count: 400)], 3] {
        #expect(shelf.call("search-guides", ["phrases": wrong]).hasPrefix("refused: phrases: "))
    }
    #expect(shelf.call("search-guides", ["phrases": ["dial"], "limit": 51]).hasPrefix("refused: limit: a whole number from 1 to 50"))
    // What SQLite's own search language would read as an instruction is only words here.
    #expect(shelf.call("search-guides", ["phrases": ["dial\" OR title:* NEAR(", "NOT dial"]]).contains("/documentation/Kit/dial-gestures"))
}

@Test func theWordsOfTheGuidesAreIndexedOnceForEachReleaseAndAnswerWhereNothingCanBeWritten() throws {
    let shelf = try Shelf(build: false, pages: dials)
    func kept() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: shelf.home.directory.path).filter { $0.hasSuffix(".sqlite") } }
    _ = shelf.call("search-guides", ["phrases": ["dial"]])
    let first = try kept()
    #expect(first.count == 1)
    try writeDocumentation([Page("/documentation/Kit/zebras", "Zebras", "Striped.")], into: shelf.guides.directory, release: "8")
    #expect(shelf.call("search-guides", ["phrases": ["zebras"]]).hasPrefix("/documentation/Kit/zebras  Zebras"))
    #expect(try kept().count == 1 && kept() != first)

    try writeDocumentation(dials, into: shelf.guides.directory, release: "9")
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: shelf.home.directory.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shelf.home.directory.path) }
    #expect(shelf.call("search-guides", ["phrases": ["rotating a dial"]]).hasPrefix("/documentation/Kit/dial-gestures"))
    #expect(try kept().count == 1)
}

@Test func aDamagedIndexOfTheGuidesIsMadeAgain() throws {
    let shelf = try Shelf(build: false, pages: dials)
    let good = shelf.call("search-guides", ["phrases": ["dial"]])
    let file = try #require(try FileManager.default.contentsOfDirectory(at: shelf.home.directory, includingPropertiesForKeys: nil).first { $0.pathExtension == "sqlite" })
    try Data().write(to: file)
    #expect(shelf.call("search-guides", ["phrases": ["dial"]]) == good)
}

@Test func severalFirstUsesAtOnceAllAnswer() throws {
    let shelf = try Shelf(build: false, pages: dials)
    let finder = GuideFinder(guides: shelf.guides, home: shelf.home)
    let lock = NSLock()
    nonisolated(unsafe) var answers: [String] = []
    DispatchQueue.concurrentPerform(iterations: 8) { _ in
        let answer = (try? finder.guides(Input(["phrases": ["rotating a dial"]]))).map { "\($0)" } ?? "failed"
        lock.withLock { answers.append(answer) }
    }
    #expect(Set(answers).count == 1 && answers.first?.contains("/documentation/Kit/dial-gestures") == true)
}

@Test func anAPIAskedForAsAGuideIsAnsweredWithItsRecord() throws {
    let shelf = try Shelf(pages: pages)
    let record = shelf.call("read-guide", ["address": "/documentation/Kit/Widget/spinFast(_:)"])
    #expect(record.hasPrefix("Apple's documentation on this Mac has no page /documentation/Kit/Widget/spinFast(_:). "
        + "The iOS SDK declares it, and this is its record:\n\nWidget/spinFast(_:)  method  Kit  [iOS 17.0+]"))
    // Another framework's type of that name is no answer.
    #expect(shelf.call("read-guide", ["address": "/documentation/Kit/shape"]).hasPrefix("refused: Apple's documentation on this Mac has no page /documentation/Kit/shape."))
    // An article's address is no name, though a name may be read out of it.
    #expect(shelf.call("read-guide", ["address": "/documentation/Kit/Widget-care"]).hasPrefix("refused: "))
}

// MARK: one question through every look-up

nonisolated(unsafe) private let questionPages = [
    Page("/documentation/Kit/turning", "Turning a widget", "How a widget turns."),
    Page("/documentation/Kit/turning#Turn-it-back", "Turning a widget: Turn it back", "Call spinFast with a negative number to turn it back."),
    Page("/documentation/Kit/turning#Everything-else", "Turning a widget: Everything else", String(repeating: "Something else. ", count: 1500)),
    Page("/documentation/Kit/resting", "Resting", "A widget that rests turns back by itself."),
    Page("/documentation/Kit/Widget", "Widget", "The type that turns.", "symbol"),
]

@Test func aQuestionGetsTheRecordsOfItsNamesThePageThatFitsAndTheNextOnes() throws {
    let shelf = try Shelf(pages: questionPages)
    let answer = shelf.call("look-up", ["question": "how does Widget.spinFast turn a widget back on iPhone"])
    #expect(answer.hasPrefix("The iOS SDK on what the question names:\n\nWidget/spinFast(_:)  method  Kit  [iOS 17.0+]"))
    #expect(answer.contains("The page that fits best:\n\n# Turning a widget\n/documentation/Kit/turning\n\nHow a widget turns.\n\n## Turn it back\n\nCall spinFast with a negative number"))
    #expect(answer.contains("Not shown of this page, with their characters:\n  #Everything-else"))
    #expect(!answer.contains("Something else. Something else."))
    #expect(answer.contains("the next ones, best first; `read-guide` reads one. When none does, give `search-guides` three guesses at Apple's wording:\n\n/documentation/Kit/resting  Resting"))
    // A member is found by its bare name too, and a word that is no API is no fault.
    #expect(shelf.call("look-up", ["question": "spinFast"]).hasPrefix("The iOS SDK on what the question names:\n\nWidget/spinFast(_:)"))
    #expect(shelf.call("look-up", ["question": "zebra crossings"]).hasPrefix("refused: nothing in the SDK or in Apple's guides"))
    #expect(shelf.call("look-up", ["question": ["a"]]) == "refused: question: a text")
    #expect(shelf.call("look-up", ["question": "turn", "framework": "Nonsense"]).hasPrefix("refused: framework: neither the SDK nor Apple's documentation has"))
    // A type of one word is a name in backticks only, and a product's spelling is none.
    #expect(LookUp.names(in: "does `List` scroll on iPad, List or .padding(_:), Tool.name") == ["List", "padding(_:)", "Tool.name"])
    // A type that is named gives the SDK's whole comment on it, and its own page comes next to the best one.
    let named = shelf.call("look-up", ["question": "what turns a widget back, a `Widget` that rests", "framework": "Kit"])
    #expect(named.contains("  | A thing that spins.\n  | \n  | It spins on request."))
    let next = try #require(named.components(separatedBy: "guesses at Apple's wording:\n\n").last?.components(separatedBy: "\n"))
    #expect(next.first == "/documentation/Kit/Widget  Widget")
    // Also when none of the question's words are on that page.
    let far = try Shelf(pages: questionPages.map { $0.address == "/documentation/Kit/Widget" ? Page($0.address, "Widget", "A long story.", "symbol") : $0 }
        + ["Widgets", "Widgeted", "Widgeting"].map { Page("/documentation/Kit/\($0)", $0, "Widget, widget, back.", "symbol") })
        .call("look-up", ["question": "what turns a widget back, a `Widget` that rests"])
    #expect(far.contains("guesses at Apple's wording:\n\n/documentation/Kit/Widget  Widget\n") && far.contains("The page that fits best:\n\n# Resting"))
    // An index that is not there is said, and the guides still answer.
    let bare = LookUp(run: { _, _ in CommandResult(status: 0, stdout: Data("99A1".utf8)) }, home: IndexHome(directory: shelf.home.directory.appending(path: "none")), guides: shelf.guides)
    let unasked = try bare.answer("does spinFast turn back", frameworks: [])
    #expect(unasked.contains("The SDK was not asked: ") && unasked.contains("/documentation/Kit/turning"))
}

@Test func theAnswerOfXcodesSearchIsReplacedByAShorterOneOrLeftAlone() throws {
    let shelf = try Shelf(pages: questionPages)
    let look = LookUp(run: { _, _ in CommandResult(status: 0, stdout: Data("99A1".utf8)) }, home: shelf.home, guides: shelf.guides)
    func refined(_ response: Any, query: Any = "turning back") throws -> String? {
        let call: [String: Any] = ["tool_input": ["query": query], "tool_response": response]
        guard let out = look.refined(try JSONSerialization.data(withJSONObject: call)) else { return nil }
        let hook = (try JSONSerialization.jsonObject(with: out) as? [String: Any])?["hookSpecificOutput"] as? [String: Any]
        #expect(hook?["hookEventName"] as? String == "PostToolUse")
        return (hook?["updatedToolOutput"] as? [[String: Any]])?.first?["text"] as? String
    }
    let passages = ["documents": [
        ["uri": "/documentation/Kit/resting", "title": "Resting", "kind": "article", "score": 0.8, "contents": "Resting\nA widget that rests turns back by itself."],
        ["uri": "/documentation/Other/far", "title": "Far", "kind": "article", "score": 0.7, "contents": "Far\n" + String(repeating: "A long passage. ", count: 400)],
    ]]
    let json = String(decoding: try JSONSerialization.data(withJSONObject: passages), as: UTF8.self)
    let answer = try #require(try refined(json))
    // Both searches have the first page, so it is read; the page that only Xcode found stays in the list.
    #expect(answer.contains("The page that fits best:\n\n# Resting\n/documentation/Kit/resting"))
    #expect(answer.contains("/documentation/Other/far  Far\n    A long passage."))
    #expect(try refined([["type": "text", "text": json]]) == answer)
    #expect(try refined(passages) == answer)
    // A page that cannot be read is not said to be, and its passage is cut.
    let far = try #require(try refined(["documents": [["uri": "/documentation/Other/far", "title": "Far", "contents": String(repeating: "zebra ", count: 5000)]]], query: "zebra"))
    #expect(far.contains("The passage that fits best:\n\n# Far") && far.count < 17_000)
    // What it does not know, and what it would not shorten, stays as Xcode gave it.
    for response in ["no JSON", "{\"documents\":[]}", "{\"pages\":[1]}", 7, "{\"documents\":[{\"uri\":\"/documentation/Kit/resting\"}]}"] as [Any] { #expect(try refined(response) == nil) }
    #expect(try refined(json, query: 7) == nil)
    #expect(look.refined(Data("not JSON".utf8)) == nil)
}
