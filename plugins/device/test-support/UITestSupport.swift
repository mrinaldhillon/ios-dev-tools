// UITestSupport: what a UI test needs beside Apple's XCUIAutomation: VoiceOver's reading of a screen
// to its end, and the accessibility audit with the findings that were judged false alarms passed over.
//
// Copy this file into a UI-test target. It needs iOS 27 and the Swift 6 language mode, builds
// with or without default MainActor isolation, and imports XCUIAutomation and Foundation, no
// XCTest: each function returns or throws.
//
//   nonisolated final class HomeTests: XCTestCase {
//       @MainActor func testHomeIsAccessible() throws {
//           let app = XCUIApplication()
//           app.launchArguments = ["-screen", "home"]  // what the app itself understands
//           app.launch()
//           let audit = try UITestSupport.audit(app, judged: try UITestSupport.Verdict.verdicts(from: verdictsFile))
//           XCTAssertTrue(audit.passed, audit.failing.map(\.description).joined(separator: "\n"))
//           let reading = try UITestSupport.voiceOverReading(of: app)
//           XCTAssertTrue(reading.stopped.hasPrefix("end of screen"), reading.stopped)
//       }
//   }
//
// A test class of XCTest, though Xcode 27.3 runs UI tests written with Swift Testing too: there a
// UI test that is not the run's first was cut off after 30 seconds on Xcode 27.3 (27C47), which a
// reading by VoiceOver takes longer than.
//
// A verdicts file is JSON, and the project's own: {"<kind>@<place>": {"verdict": "real" |
// "false alarm", "reason": "..."}}. A failing finding prints the part before the colon. The place
// is the element's place in the tree (`CollectionView/Cell[3]/StaticText`, or `#identifier[n]/...`
// under an identifier the app gave), with `+dark` when the finding was made in the dark. A test
// cannot read the text size or the contrast setting, so a verdict given at the standard size also
// judges the same place at another.
import Foundation
import XCUIAutomation

@MainActor
enum UITestSupport {
    // MARK: VoiceOver

    /// VoiceOver left on (by a test stopped mid-reading) changes what every touch does:
    /// turned off before an app launches. True when it was on.
    static func voiceOverOff() throws -> Bool {
        let voiceOver = XCUIDevice.shared.voiceOverService
        guard voiceOver.isEnabled else { return false }
        do {
            try voiceOver.disable()
        } catch {
            throw Failure.voiceOverDidNotStop("\(error)")
        }
        return true
    }

    /// How long what VoiceOver says on starting is left to finish before a move: a move made
    /// while it is still spoken is answered with it, and the element moved to goes unsaid.
    private nonisolated static let voiceOverQuiet: TimeInterval = 2
    /// The most times running the same words can come and still be told as the screen's end.
    /// The tree holds only the rows a list has made, so in a longer run it can miss neighbours
    /// that say the same, and a stop there does not claim the end.
    private nonisolated static let sameWordsSettled = 5

    /// What VoiceOver says, element by element, within `seconds` of turning it on.
    /// - What it says once on is the first line, and `voiceOverQuiet` passes before any move.
    ///   On a phone that line is the element VoiceOver lands on. On a simulator it is an
    ///   announcement, words no element in the tree begins with, and the element VoiceOver is
    ///   on goes unsaid: one `moveBackward()` says it (at the first element a move back stays
    ///   and says it again, as a move forward past the last does) or the element before it,
    ///   and its answer is the next line (`elementStartedOn`).
    /// - Then one `moveForward()` at a time, at most `most`, until `seconds`, a thrown error
    ///   other than `noSpeech` (moved, and nothing said: read on), or the screen's end
    ///   (`endOfScreen`). On a simulator the first answer is not kept when it repeats the
    ///   announcement.
    /// `stopped` says why the reading ended; it begins "end of screen" only where the end is
    /// told. VoiceOver is left as it was found: one that does not start throws
    /// `voiceOverDidNotStart`; one that does not stop again
    /// throws `voiceOverDidNotStop`.
    static func voiceOverReading(of app: XCUIApplication, most: Int = 200, within seconds: TimeInterval = 60) throws
        -> (lines: [String], stopped: String)
    {
        let voiceOver = XCUIDevice.shared.voiceOverService
        let wasOn = voiceOver.isEnabled
        defer { if !wasOn, voiceOver.isEnabled { try? voiceOver.disable() } }  // a throw below left it on
        do {
            try voiceOver.enable()
        } catch {
            throw Failure.voiceOverDidNotStart("\(error)")
        }
        let deadline = Date().addingTimeInterval(seconds)
        var heard: [String] = []
        // Nothing said yet (noSpeech): read on. A VoiceOver that cannot answer stops at the first move.
        let opening = try? voiceOver.currentSpeech().utterance
        if let opening { heard.append(opening) }
        pause(Self.voiceOverQuiet)
        #if targetEnvironment(simulator)
            let announced = opening.map { words in !innermostLabels(of: app).contains { Self.says(words, $0) } } ?? true
        #else
            let announced = false  // a phone says the element VoiceOver lands on
        #endif
        let first = announced ? heard.count : 0  // the line of the element VoiceOver started on
        if announced, let line = elementStartedOn(voiceOver, opening: opening, by: deadline) {
            heard.append(line)
        }
        var stopped = "limit"
        var answered = false
        var same = 1  // elements side by side in the tree that say what the last lines say
        for _ in 0..<most {
            guard Date() < deadline else {
                stopped = "deadline"
                break
            }
            let said: String
            do {
                said = try voiceOver.moveForward().utterance
            } catch let error as XCUIVoiceOverService.Error where error.code == .noSpeech {
                continue  // moved, and nothing was said: read on
            } catch {
                stopped = "error: \(error)"
                break
            }
            let firstAnswer = !answered
            answered = true
            if firstAnswer, announced, said == opening { continue }  // the announcement, still coming in
            let copies = heard.reversed().prefix { $0 == said }.count
            if copies == 0 { same = 1 }
            if copies >= 2 { same = max(same, Self.streak(of: said, in: innermostLabels(of: app))) }
            if let end = Self.endOfScreen(said, heard: heard, first: first, same: same) {
                heard.removeLast(end.drop)
                stopped = end.why
                break
            }
            heard.append(said)
        }
        if !wasOn {
            do {
                try voiceOver.disable()
            } catch {
                throw Failure.voiceOverDidNotStop("\(error)")
            }
        }
        return (heard, stopped)
    }

    // MARK: Audit

    /// The accessibility audit of the screen as it is, for `kinds` (a project's failing kinds):
    /// every issue the audit reports, each `failing` unless a "false alarm" verdict in `judged`
    /// names it (its kind and its place), or it says it nearly passed (`advisory`). A "real" verdict leaves its issue failing: it is to be fixed. Nothing here
    /// fails the test; `passed` is for it to check. Throws when the audit does not run.
    static func audit(_ app: XCUIApplication, kinds: XCUIAccessibilityAuditType = .all, judged: [Verdict] = [])
        throws -> AuditResult
    {
        // The tree is taken before the audit: the audit's text-size check
        // lays the screen out again.
        let nodes = flattened(try snapshotRoot(of: app))
        let dark = XCUIDevice.shared.appearance == .dark
        var raised: [(kind: String, frame: CGRect?, identifier: String, label: String, summary: String, detail: String)] = []
        do {
            try app.performAccessibilityAudit(for: kinds) { issue in
                let element = (try? issue.element?.snapshot()).flatMap { $0 }
                raised.append(
                    (
                        kind: name(of: issue.auditType), frame: element?.frame, identifier: element?.identifier ?? "",
                        label: element?.label ?? "", summary: issue.compactDescription, detail: issue.detailedDescription
                    ))
                return true  // handled here: the audit records no failure of its own
            }
        } catch {
            throw Failure.auditDidNotRun("\(error)")
        }
        var result = AuditResult()
        for issue in raised {
            let spot = issue.frame.flatMap { place(of: $0, in: nodes) }.map { dark ? $0 + "+dark" : $0 }
            let finding = Finding(
                kind: issue.kind, place: spot, identifier: issue.identifier, label: issue.label,
                summary: issue.summary)
            if let spot, judged.contains(where: { $0.isFalseAlarm && $0.kind == issue.kind && $0.place == spot }) {
                result.judged.append(finding)
            } else if "\(issue.summary)\n\(issue.detail)".contains("nearly passed") {
                result.advisory.append(finding)
            } else {
                result.failing.append(finding)
            }
        }
        return result
    }

    /// What one audit found.
    nonisolated struct AuditResult: Sendable {
        /// The issues that fail: no "false alarm" verdict names them.
        var failing: [Finding] = []
        /// The issues a "false alarm" verdict names.
        var judged: [Finding] = []
        /// The issues the audit says nearly passed: to look at, not failing.
        var advisory: [Finding] = []
        var passed: Bool { failing.isEmpty }
    }

    /// One issue the audit reported.
    nonisolated struct Finding: Sendable, Equatable, CustomStringConvertible {
        /// The audit's kind (`element description`, `contrast`, ...).
        let kind: String
        /// The element's place in the tree, as a verdict names it; nil when the audit names no
        /// element, or one that is not in the tree taken before it. No verdict matches it then.
        let place: String?
        let identifier: String
        let label: String
        /// The audit's compact description.
        let summary: String

        /// The id a verdict is given under: `<kind>@<place>`.
        var id: String? { place.map { "\(kind)@\($0)" } }

        var description: String {
            var named: [String] = []
            if !identifier.isEmpty { named.append("identifier '\(identifier)'") }
            if !label.isEmpty { named.append("label '\(label)'") }
            let element = named.isEmpty ? "" : " (\(named.joined(separator: ", ")))"
            return "\(id ?? "\(kind) on no element in the tree")\(element): \(summary)"
        }
    }

    /// One verdict of a verdicts file: its kind and place, which an issue must both have to be
    /// judged by it, whether it is a false alarm, and why.
    nonisolated struct Verdict: Sendable, Equatable {
        let kind: String
        let place: String
        /// "false alarm" judges its issue; "real" leaves it failing.
        let isFalseAlarm: Bool
        let reason: String

        init(kind: String, place: String, isFalseAlarm: Bool, reason: String) {
            self.kind = kind
            self.place = place
            self.isFalseAlarm = isFalseAlarm
            self.reason = reason
        }

        var id: String { "\(kind)@\(place)" }

        /// The verdicts of a verdicts file: a JSON object of {"<kind>@<place>":
        /// {"verdict": "real" | "false alarm", "reason": "..."}}, sorted by id. Anything else throws.
        static func verdicts(from data: Data) throws -> [Verdict] {
            let form = #"each verdict is "<kind>@<place>": {"verdict": "real" | "false alarm", "reason": "..."}"#
            guard let object = try? JSONSerialization.jsonObject(with: data), let entries = object as? [String: Any]
            else { throw Failure.unreadableVerdicts("it is not a JSON object: \(form)") }
            var verdicts: [Verdict] = []
            for (id, entry) in entries {
                guard let at = id.firstIndex(of: "@"), at != id.startIndex, id.index(after: at) != id.endIndex,
                    let fields = entry as? [String: Any], let verdict = fields["verdict"] as? String,
                    ["real", "false alarm"].contains(verdict), let reason = fields["reason"] as? String,
                    !reason.isEmpty
                else { throw Failure.unreadableVerdicts("\(id): \(form)") }
                verdicts.append(
                    Verdict(
                        kind: String(id[..<at]), place: String(id[id.index(after: at)...]),
                        isFalseAlarm: verdict == "false alarm", reason: reason))
            }
            return verdicts.sorted { $0.id < $1.id }
        }
    }

    // MARK: Failures

    nonisolated enum Failure: Error, CustomStringConvertible {
        case noSnapshot(String)
        case voiceOverDidNotStart(String)
        case voiceOverDidNotStop(String)
        case auditDidNotRun(String)
        case unreadableVerdicts(String)

        var description: String {
            switch self {
            case .noSnapshot(let why): "The app gave no element snapshot: \(why)."
            case .voiceOverDidNotStart(let why): "VoiceOver did not start: \(why)"
            case .voiceOverDidNotStop(let why): "VoiceOver did not stop again: \(why)"
            case .auditDidNotRun(let why): "The accessibility audit did not run: \(why)."
            case .unreadableVerdicts(let why): "The verdicts could not be read: \(why)."
            }
        }
    }
}

// MARK: - Inside

extension UITestSupport {
    private static func snapshotRoot(of app: XCUIApplication) throws -> any XCUIElementSnapshot {
        do {
            return try app.snapshot()
        } catch {
            throw Failure.noSnapshot("\(error)")
        }
    }

    /// Waits `seconds` with the run loop turning, as XCTWaiter does (XCTest's, which this file
    /// does not import). The timer keeps the run loop from returning at once for want of a source.
    private static func pause(_ seconds: TimeInterval) {
        guard seconds > 0 else { return }
        let end = Date().addingTimeInterval(seconds)
        let timer = Timer(fire: end, interval: 0, repeats: false) { _ in }
        RunLoop.current.add(timer, forMode: .default)
        defer { timer.invalidate() }
        while Date() < end { _ = RunLoop.current.run(mode: .default, before: end) }
    }

    // MARK: What VoiceOver says

    /// The element a simulator's VoiceOver started on, by one move back (`voiceOverReading`). A
    /// move back answered with the announcement was made while it was still spoken: after
    /// `voiceOverQuiet`, one more. Nil when both are, or on any error, and the reading goes on.
    private static func elementStartedOn(_ voiceOver: XCUIVoiceOverService, opening: String?, by deadline: Date)
        -> String?
    {
        for attempt in 1...2 where Date() < deadline {
            if attempt == 2 { pause(Self.voiceOverQuiet) }
            guard let said = try? voiceOver.moveBackward().utterance else { return nil }
            if said != opening { return said }
        }
        return nil
    }

    /// Whether a reading has come to the screen's end: the word for why, which begins "end of
    /// screen" only where the end is told, and how many kept lines to drop. The move that says
    /// so is not kept.
    /// - Past the last element a move says that element again. So the end is the same words
    ///   `same` + 2 times running, `same` being how many elements side by side in the tree say
    ///   them (`streak`, at least 1, three times for one): each of those keeps its line, and
    ///   the end's own repeats are dropped. Past `sameWordsSettled` times running the words
    ///   cannot tell the end from more elements that say the same, and the word says so.
    /// - A VoiceOver that wraps to the top says the first two elements again, in order. The
    ///   same two words side by side further down say so too, so this stop does not claim the
    ///   end, and its word does not begin "end of screen".
    private nonisolated static func endOfScreen(_ said: String, heard: [String], first: Int, same: Int) -> (
        why: String, drop: Int
    )? {
        let same = max(same, 1)
        let copies = heard.reversed().prefix { $0 == said }.count
        let times = copies + 1
        if times >= 3, times >= same + 2 {
            let why: String
            if times > sameWordsSettled {
                why = "the same words \(times) times running: the screen's end, or more elements that say the same"
            } else if same == 1 {
                why = "end of screen: the last element said three times"
            } else {
                why = "end of screen: the last \(same) elements say the same, said \(times) times running"
            }
            return (why, copies - same)
        }
        let n = heard.count
        if n > first + 2, heard[n - 1] == heard[first], said == heard[first + 1] {
            return ("the first two elements' words again, in order: back at the top, or the same words further down", 1)
        }
        return nil
    }

    /// How many elements side by side the tree has that say `words`: the longest run of labels
    /// the words begin with (`says`). A label the words hold further in is passed over (the
    /// parts of one element read as one, as a cell's title and detail); any other label ends a
    /// run. 0 when no label matches.
    private nonisolated static func streak(of words: String, in labels: [String]) -> Int {
        var longest = 0
        var run = 0
        for label in labels {
            if says(words, label) {
                run += 1
                longest = max(longest, run)
            } else if !words.contains(label) {
                run = 0
            }
        }
        return longest
    }

    /// Whether `words` begin with `label` as whole words: what follows it, if anything, is no
    /// letter or digit (a space, a comma, a line break).
    private nonisolated static func says(_ words: String, _ label: String) -> Bool {
        guard words.hasPrefix(label) else { return false }
        guard let next = words.dropFirst(label.count).first else { return true }
        return !(next.isLetter || next.isNumber)
    }

    /// The labels of the app's innermost labelled elements, in tree order: near enough what
    /// VoiceOver moves through. A container's label is left out when an element inside it has
    /// one. Empty when the tree cannot be read.
    private static func innermostLabels(of app: XCUIApplication) -> [String] {
        guard let root = try? app.snapshot() else { return [] }
        return Self.innermostLabels(root)
    }

    private static func innermostLabels(_ node: any XCUIElementSnapshot) -> [String] {
        let inside = node.children.flatMap { Self.innermostLabels($0) }
        return inside.isEmpty && !node.label.isEmpty ? [node.label] : inside
    }

    // MARK: The snapshot as a list

    /// XCUIElementTypes.h's types by raw value, each named as a hierarchy dump names it.
    private nonisolated static let typeNames = [
        "Any", "Other", "Application", "Group", "Window", "Sheet", "Drawer", "Alert", "Dialog", "Button",
        "RadioButton", "RadioGroup", "CheckBox", "DisclosureTriangle", "PopUpButton", "ComboBox", "MenuButton",
        "ToolbarButton", "Popover", "Keyboard", "Key", "NavigationBar", "TabBar", "TabGroup", "Toolbar", "StatusBar",
        "Table", "TableRow", "TableColumn", "Outline", "OutlineRow", "Browser", "CollectionView", "Slider",
        "PageIndicator", "ProgressIndicator", "ActivityIndicator", "SegmentedControl", "Picker", "PickerWheel",
        "Switch", "Toggle", "Link", "Image", "Icon", "SearchField", "ScrollView", "ScrollBar", "StaticText",
        "TextField", "SecureTextField", "DatePicker", "TextView", "Menu", "MenuItem", "MenuBar", "MenuBarItem", "Map",
        "WebView", "IncrementArrow", "DecrementArrow", "Timeline", "RatingIndicator", "ValueIndicator", "SplitGroup",
        "Splitter", "RelevanceIndicator", "ColorWell", "HelpTag", "Matte", "DockItem", "Ruler", "RulerMarker", "Grid",
        "LevelIndicator", "Cell", "LayoutArea", "LayoutItem", "Handle", "Stepper", "Tab", "TouchBar", "StatusItem",
    ]

    private nonisolated static func name(of type: XCUIElement.ElementType) -> String {
        let raw = Int(type.rawValue)
        return typeNames.indices.contains(raw) ? typeNames[raw] : "Type\(raw)"
    }

    /// An audit kind in words: what a verdict's id begins with.
    private nonisolated static func name(of kind: XCUIAccessibilityAuditType) -> String {
        let names: [(XCUIAccessibilityAuditType, String)] = [
            (.contrast, "contrast"), (.elementDetection, "element detection"), (.hitRegion, "hit region"),
            (.sufficientElementDescription, "element description"), (.dynamicType, "dynamic type"),
            (.textClipped, "text clipped"), (.trait, "trait"),
        ]
        let words = names.filter { kind.contains($0.0) }.map(\.1)
        return words.isEmpty ? "audit" : words.joined(separator: "+")
    }

    /// One element of the snapshot in a list in tree order: `end` is the index past the last
    /// element inside it.
    private nonisolated struct Flat {
        let type: String
        let identifier: String
        let label: String
        let frame: CGRect
        let parent: Int?
        let depth: Int
        var end: Int
    }

    private static func flattened(_ root: any XCUIElementSnapshot) -> [Flat] {
        var nodes: [Flat] = []
        func visit(_ node: any XCUIElementSnapshot, parent: Int?, depth: Int) {
            let index = nodes.count
            nodes.append(
                Flat(
                    type: name(of: node.elementType), identifier: node.identifier, label: node.label,
                    frame: node.frame, parent: parent, depth: depth, end: index + 1))
            for child in node.children { visit(child, parent: index, depth: depth + 1) }
            nodes[index].end = nodes.count
        }
        visit(root, parent: nil, depth: 0)
        return nodes
    }

    // MARK: Where an element is

    /// Identifiers that are not the app's: an Image's is its SF Symbol's name, and a bar's is its
    /// title (NavigationBar) or its role (Toolbar), screen text the app did not choose as an id.
    private nonisolated static let notAppIdentifiers: Set<String> = ["Image", "NavigationBar", "Toolbar", "TabBar"]

    /// Where the element whose frame is `frame` sits in the tree, as a verdict
    /// names it, with no text and no geometry: its types from under the Window
    /// down, `Other` dropped, each indexed among the siblings of its type when there are several,
    /// 1-based (`CollectionView/Cell[2]/StaticText`). Nil when no element's frame is within half a
    /// point of `frame`. Several elements share one frame (a cell, its wrappers, its one label):
    /// the deepest that is not `Other` is it. When the element or one around it has an identifier
    /// the app gave, the place starts there instead: `#task.open[2]/StaticText`, the identifier,
    /// its place among the elements that carry it when there are several, and the types below it.
    private nonisolated static func place(of frame: CGRect, in nodes: [Flat]) -> String? {
        func near(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) <= 0.5 && abs(a.minY - b.minY) <= 0.5 && abs(a.width - b.width) <= 0.5
                && abs(a.height - b.height) <= 0.5
        }
        let all = nodes.indices.filter { near(nodes[$0].frame, frame) }
        let named = all.filter { nodes[$0].type != "Other" }
        let hits = named.isEmpty ? all : named
        guard let target = hits.max(by: { (nodes[$0].depth, $0) < (nodes[$1].depth, $1) }) else { return nil }
        func ancestors(_ index: Int) -> [Int] {
            var out: [Int] = []
            var at = nodes[index].parent
            while let parent = at {
                out.append(parent)
                at = nodes[parent].parent
            }
            return out
        }
        func appNamed(_ index: Int) -> Bool {
            !nodes[index].identifier.isEmpty && !notAppIdentifiers.contains(nodes[index].type)
        }
        // A sibling is an element of the same type under the same nearest ancestor that is not
        // Other, so the wrappers a List or a Form puts around rows do not split one list's cells.
        func shownParent(_ index: Int) -> Int? {
            var at = nodes[index].parent
            while let parent = at, nodes[parent].type == "Other" { at = nodes[parent].parent }
            return at
        }
        var anchor: Int? = target
        while let at = anchor, !appNamed(at) { anchor = nodes[at].parent }
        var head: String?
        if let found = anchor {
            let identifier = nodes[found].identifier
            let outermost = ancestors(found).filter { nodes[$0].identifier == identifier }.min() ?? found
            anchor = outermost
            let same = nodes.indices.filter { index in
                appNamed(index) && nodes[index].identifier == identifier
                    && !ancestors(index).contains { nodes[$0].identifier == identifier }
            }
            let rank = same.firstIndex(of: outermost).map { same.count > 1 ? "[\($0 + 1)]" : "" } ?? ""
            head = "#\(identifier)\(rank)"
        }
        var parts: [String] = []
        var at: Int? = target
        while let index = at, nodes[index].type != "Window", index != anchor {
            let node = nodes[index]
            if node.type != "Other", !(anchor != nil && node.identifier == nodes[anchor!].identifier) {
                let mine = shownParent(index)
                let kin = nodes.indices.filter { nodes[$0].type == node.type && shownParent($0) == mine }
                let rank = kin.count > 1 ? (kin.firstIndex(of: index).map { "[\($0 + 1)]" } ?? "") : ""
                parts.append(node.type + rank)
            }
            at = node.parent
        }
        return ([head].compactMap { $0 } + parts.reversed()).joined(separator: "/")
    }
}
