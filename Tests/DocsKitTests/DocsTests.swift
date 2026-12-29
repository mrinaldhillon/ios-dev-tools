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

/// A place for one test's index, with the made-up SDK built into it, and the tools that read it.
private final class Shelf {
    let home = IndexHome(directory: FileManager.default.temporaryDirectory.appendingPathComponent("ios-docs-test-\(UUID().uuidString)"))
    var installed: String? = "99A1"
    var summary = BuildSummary()

    init(build: Bool = true) throws {
        if build { summary = try buildIndex(sdk: sdk, modules: ["Kit", "Base", "Absent"], home: home, jobs: 2, extract: extractor) }
    }

    deinit { try? FileManager.default.removeItem(at: home.directory) }

    /// What a tool answered; a refusal's words come back with "refused: " before them.
    func call(_ name: String, _ arguments: [String: Any] = [:]) -> String {
        let run: Runner = { [installed] _, _ in
            installed.map { CommandResult(status: 0, stdout: Data($0.utf8)) } ?? CommandResult(status: 1)
        }
        do {
            guard case .text(let text) = try docsTools(run: run, home: home).first(where: { $0.name == name })!.call(arguments) else { return "?" }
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
    #expect(shelf.call("modules") == """
        Absent  skip: error: Couldn't load module 'Absent' in the current SDK and search paths.
        Base  2 declarations
        Kit  6 declarations
        """)
    #expect(shelf.call("show", ["name": "Widget/gone()"]).hasPrefix("refused: the iOS SDK index has no \"Widget/gone()\""))
    // The same declaration under two stamps is kept once, with the newer.
    #expect(shelf.call("show", ["name": "Widget/size"]) == "Widget/size  property  Kit  [iOS 17.2+]\n    var size: Int")
}

@Test func aModuleThatCannotBeReadIsReportedAndTheRestIsStillBuilt() throws {
    let shelf = try Shelf(build: false)
    let summary = try buildIndex(sdk: sdk, modules: ["Base", "Broken"], home: shelf.home, jobs: 1, extract: extractor)
    #expect(summary.failures == ["Broken: error: the compiler crashed"])
    #expect(shelf.call("show", ["name": "Shape"]).hasPrefix("Shape  protocol  Base  [iOS 13.0+]"))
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
    #expect(shelf.call("show", ["name": "Widget/spinFast(_:)"]) == whole)
    #expect(shelf.call("show", ["name": "widget/SPINFAST(_:)"]) == whole)
    #expect(shelf.call("show", ["name": "Widget/spinFast"]) == whole)
    #expect(shelf.call("show", ["name": "Shape/kitExtra()"]) == "Shape/kitExtra()  method  Kit  on Base  [iOS 18.0+]\n    func kitExtra()")
}

@Test func aNameIsFoundAsSwiftWritesItWithItsModuleAndAsAnAddressOfTheDocumentation() throws {
    let shelf = try Shelf()
    let whole = shelf.call("show", ["name": "Widget/spinFast(_:)"])
    for name in ["Widget.spinFast(_:)", "Widget.spinFast", "Kit/Widget/spinFast(_:)", "Kit.Widget.spinFast",
                 "Widget-swift.struct/spinFast(_:)-4k623", "https://developer.apple.com/documentation/kit/widget/spinfast(_:)"] {
        #expect(shelf.call("show", ["name": name]) == whole, "\(name)")
    }
    #expect(shelf.call("show", ["name": "Kit.Widget.pad"]).hasPrefix("Shape/pad(_:)"))
    #expect(shelf.call("members", ["type": "Kit.Widget"]) == shelf.call("members", ["type": "Widget"]))
    // The module that is named is the one that is looked in.
    #expect(shelf.call("show", ["name": "Base.Widget"]).hasPrefix("refused: the iOS SDK index has no \"Base.Widget\""))
    #expect(shelf.call("show", ["name": "Widget.spin"]).hasSuffix("Nearest by name:\n  Widget/spinFast(_:)  (Kit)"))
}

@Test func aNameInItsOwnCaseComesBeforeOneThatDiffersInCase() throws {
    let shelf = try Shelf(build: false)
    _ = try buildIndex(sdk: sdk, modules: ["Faults"], home: shelf.home, jobs: 1, extract: extractor)
    #expect(shelf.call("show", ["name": "Fault/limited"]).hasPrefix("Fault/limited(_:)  enum.case"))
    #expect(shelf.call("show", ["name": "Fault/Limited"]).hasPrefix("Fault/Limited  struct"))
}

@Test func showOfATypeSaysHowManyMembersItHasAndBriefCutsTheComment() throws {
    let shelf = try Shelf()
    #expect(shelf.call("show", ["name": "Widget", "brief": true]) == """
        Widget  struct  Kit  [iOS 16.0+]
            struct Widget
          | A thing that spins.
        # 4 own members, 1 through protocols: ios-docs members Widget
        """)
    #expect(shelf.call("show", ["name": "Widget"]).contains("  | It spins on request."))
}

@Test func aMemberAProtocolGivesIsFoundOnTheTypeAndShownWhereItIsDeclared() throws {
    #expect(try Shelf().call("show", ["name": "Widget/pad"]) == """
        Shape/pad(_:)  method  Base  [iOS 13.0+]
            Widget has this through a protocol it conforms to; it is declared here:
            func pad(_ by: Int)
          | Adds room around the shape.
        """)
}

@Test func aNameTheSDKDoesNotHaveIsRefusedWithTheNearestNames() throws {
    let shelf = try Shelf()
    #expect(shelf.call("show", ["name": "Widget/spin"]) == """
        refused: the iOS SDK index has no "Widget/spin". It is not a public declaration of this SDK under that name.
        Nearest by name:
          Widget/spinFast(_:)  (Kit)
        """)
    #expect(shelf.call("show", ["name": "Widget/teleport()"])
        == "refused: the iOS SDK index has no \"Widget/teleport()\". It is not a public declaration of this SDK under that name.")
    #expect(shelf.call("show").hasPrefix("refused: name: a type or a member"))
}

// MARK: members, search, new, deprecated

@Test func membersListsATypesOwnAndOnRequestWhatProtocolsGiveIt() throws {
    let shelf = try Shelf()
    let own = shelf.call("members", ["type": "Widget"])
    #expect(own.hasPrefix("# Widget: 4 own members, 1 through protocols (inherited: true lists those)\n\nWidget/old()"))
    #expect(!own.contains("Shape/pad(_:)"))
    #expect(shelf.call("members", ["type": "Widget", "inherited": true]).contains("Shape/pad(_:)  method  Base"))
    #expect(shelf.call("members", ["type": "Widget", "limit": 1]).hasSuffix("… 3 more (raise limit; show reads one in full)"))
    #expect(shelf.call("members", ["type": "Gadget"]) == "refused: the iOS SDK index has no type \"Gadget\": find it with search")
}

@Test func searchFindsByNameByWordsAndWithinAModule() throws {
    let shelf = try Shelf()
    #expect(shelf.call("search", ["words": "spin fast"]).hasPrefix("Widget/spinFast(_:)  method  Kit"))
    #expect(shelf.call("search", ["words": "pad"]).hasPrefix("Shape/pad(_:)  method  Base"))
    #expect(shelf.call("search", ["words": "room around"]).hasPrefix("Shape/pad(_:)  method  Base"))
    #expect(shelf.call("search", ["words": "pad", "module": "Kit"]).hasPrefix("refused: no declaration of the iOS SDK matches \"pad\""))
    #expect(shelf.call("search", ["words": "widget", "kind": "struct"]) == """
        Widget  struct  Kit  [iOS 16.0+]
            struct Widget
          | A thing that spins.
        """)
}

@Test func newCountsByModuleOrListsOneModulesAdditions() throws {
    let shelf = try Shelf()
    #expect(shelf.call("new", ["release": "17"]) == "# iOS 17 added declarations in 1 modules (module: reads one)\nKit  2")
    #expect(shelf.call("new", ["release": "17.2", "module": "Kit"]) == "# iOS 17.2 added 1 declarations to Kit\n\nWidget/size  property  Kit  [iOS 17.2+]\n    var size: Int")
    #expect(shelf.call("new", ["release": "12"]) == "refused: the index holds no declaration that iOS 12 added")
    #expect(shelf.call("new", ["release": "next"]) == "refused: release: an iOS release: 27, or 27.2")
}

@Test func deprecatedGivesTheReplacementAndTellsALaterDeprecationApart() throws {
    #expect(try Shelf().call("deprecated", ["module": "Kit"]) == """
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
    #expect(shelf.call("show", ["name": "Widget"]).hasPrefix("refused: there is no index of the iOS SDK on this Mac yet. Build it once, in a shell: `ios-docs build`"))
    #expect(shelf.call("status") == "installed iOS SDK: 99A1\nindex: none. Build it once, in a shell: ios-docs build (a few minutes)")
}

@Test func anIndexOfAnotherSDKStillAnswersAndSaysSo() throws {
    let shelf = try Shelf()
    #expect(shelf.call("status").contains("current: yes"))
    shelf.installed = "99Z9"
    #expect(shelf.call("show", ["name": "Shape"]).hasSuffix(
        "note: this answer is from the index of SDK 99A1, and the installed SDK is 99Z9. `ios-docs build` brings it up to date."))
    #expect(shelf.call("status").contains("current: no. `ios-docs build` brings it up to date"))
    shelf.installed = nil
    #expect(shelf.call("show", ["name": "Shape"]).contains("and no Xcode is selected"))
}
