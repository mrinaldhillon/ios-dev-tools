import Foundation
import Testing
@testable import SymbolKit
import ToolKit

/// The declarations of one Swift file, from its text alone.
@Suite("Outline")
struct OutlineTests {
    private static let source = """
        import Foundation

        /// A store.
        @MainActor
        public final class Store<Item>: Sendable {
            static let shared = Store(), other = 1
            var count: Int {
                let local = 1
                return local
            }
            init?(at url: URL, _ retries: Int...) {}
            deinit {}
            subscript(index: Int, in page: Int) -> Int { 0 }
            func fetch<T>(
                user id: String,
                then body: () -> T
            ) {
                func step() {}
                struct Scratch {}
            }
            #if os(iOS)
            func `repeat`() {}
            #endif
        }
        extension Array where Element == Int { static func == (a: Self, b: Self) -> Bool { true } }
        enum State: String { case idle, loaded(user: String, Int); indirect case next }
        protocol Loader { associatedtype Output; typealias Done = Void }
        actor Queue {}
        macro show(_ text: String) = #externalMacro(module: "M", type: "T")
        let (a, b) = (1, 2)
        #Preview("Wide") {
            Text("")
        }
        """

    private func folder(_ files: [String: String]) throws -> URL {
        let top = FixtureBuilder.temporaryRoot.resolvingSymlinksInPath().appendingPathComponent("xcsym-outline-\(UUID().uuidString)")
        for (name, text) in files {
            let file = top.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        return top
    }
    private func outline(_ file: String, in folder: URL) throws -> String {
        guard case .text(let text) = try fileOutlineTool(directory: folder.path).call(["file": file]) else { return "" }
        return text
    }

    @Test("each declaration with its kind, its name as written and its lines, nested as in the source")
    func listsDeclarations() throws {
        let top = try folder(["A.swift": Self.source])
        defer { try? FileManager.default.removeItem(at: top) }
        #expect(try outline("A.swift", in: top) == """
            A.swift, 33 lines
            4-24 class Store
              6 let shared, other
              7-10 var count
              11 init?(at:_:)
              12 deinit
              13 subscript(_:in:)
              14-20 func fetch(user:then:)
                18 func step()
                19 struct Scratch
              22 func repeat()
            25 extension Array where Element == Int
              25 func ==(_:_:)
            26 enum State
              26 case idle, loaded(user:_:)
              26 case next
            27 protocol Loader
              27 associatedtype Output
              27 typealias Done
            28 actor Queue
            29 macro show(_:)
            30 let a, b
            31-33 #Preview("Wide")
            """)
    }

    @Test("a file that does not compile has an outline, which says so")
    func readsBrokenFiles() throws {
        let top = try folder(["B.swift": "struct A {\n    func b( {\n}\nstruct C {}\n", "Empty.swift": "// nothing\n"])
        defer { try? FileManager.default.removeItem(at: top) }
        let text = try outline(top.path + "/B.swift", in: top)
        #expect(text.contains("struct A") && text.contains("func b") && text.contains("does not parse"), "\(text)")
        #expect(try outline("Empty.swift", in: top).contains("no declaration"))
    }

    @Test("the command prints the same, of a file anywhere")
    func answersInATerminal() throws {
        let top = try folder(["A.swift": Self.source, "A.m": ""])
        defer { try? FileManager.default.removeItem(at: top) }
        let (status, output) = try run(builtProgram, ["file_outline", top.path + "/A.swift"])
        #expect(status == 0 && output.contains("\n4-24 class Store\n  6 let shared, other\n"), "\(output)")
        #expect(try run(builtProgram, ["file_outline", top.path + "/A.m"]).status == 1)
    }

    @Test("what is no Swift file, not there or outside the session's project is refused")
    func refuses() throws {
        let top = try folder(["in/A.swift": "", "in/A.m": "", "out/B.swift": ""])
        defer { try? FileManager.default.removeItem(at: top) }
        let here = top.appendingPathComponent("in")
        for (file, why) in [("A.m", "`documentSymbol`"), ("Gone.swift", "no such file"), (top.path + "/out/B.swift", "outside this session's project")] {
            #expect { try outline(file, in: here) } throws: { "\($0)".contains(why) }
        }
    }

    @Test("a definition is answered with the declaration's last line, where the file still has it there")
    func tellsTheLastLineOfADefinition() throws {
        let top = try folder(["A.swift": Self.source, "B.swift": "struct A {\n    func b( {\n}\n"])
        defer { try? FileManager.default.removeItem(at: top) }
        func place(_ name: String, _ line: Int, _ file: String = "A.swift") -> String {
            let symbol = SymbolResult(usr: "u", name: name, kind: "k", language: "swift", definitionPath: "\(top.path)/\(file)", definitionLine: line)
            return Dispatcher.symbolLines([symbol], name: name).first { $0.contains("Defined at") }?.components(separatedBy: "/").last ?? ""
        }
        #expect(place("Store", 5) == "A.swift:5-24")
        #expect(place("fetch(user:then:)", 14) == "A.swift:14-20")
        #expect(place("init(at:_:)", 11) == "A.swift:11")
        // Another name at the line, a file with an error there, and one that is gone: as the index has it.
        #expect(place("Other", 5) == "A.swift:5" && place("A", 1, "B.swift") == "B.swift:1" && place("Store", 5, "Gone.swift") == "Gone.swift:5")
    }
}
