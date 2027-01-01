// ScreenState: a screen's accessibility tree, read in the app's own process by a unit test hosted
// in the app, and compared with the tree recorded beside the test.
//
// Copy this file into a unit-test target hosted in the app (TEST_HOST). It needs iOS 27 and the
// Swift 6 language mode, builds with or without default MainActor isolation, and imports no
// XCTest: a Swift Testing `@Test` calls it. It names nothing Apple has deprecated or scheduled
// for deprecation, so it builds in a project that makes either an error. It writes `any` before
// a protocol used as a type and `unsafe` where the compiler asks for it, so it also builds with
// the ExistentialAny feature and with strict memory safety, each warning an error.
//
//   @MainActor
//   @Suite(.serialized, .enabled(if: ScreenState.isSimulator, "the recorded trees are on the Mac"))
//   struct ScreenStateTests {
//       static let trees = ScreenState.trees()  // Trees/, beside this file
//
//       @Test(arguments: Screen.allCases)
//       func readsAsRecorded(_ screen: Screen) async throws {
//           guard try ScreenState.isSelected(screen.rawValue, among: Screen.allCases.map(\.rawValue))
//           else { return }
//           let reading = try await ScreenState.read(screen.view, named: screen.rawValue)
//           Attachment.record(reading.attachment, named: reading.attachmentName)
//           try ScreenState.compare(reading, in: Self.trees)
//       }
//   }
//
// How a screen is read. The view is hosted in a window of the app's scene at the text size,
// appearance and locale asked for, with animations off. Once it settles, the window grows until
// the screen's list fits in it, since a list makes only the rows its window holds. The walk then
// reads the window: an element is recorded and not looked into; a container gives its children
// from accessibilityElements, the list UIKit gives assistive technologies, where it has any; else
// from automationElements; else from accessibilityElementCount() and accessibilityElement(at:);
// else from its subviews in their own order. Hidden nodes are skipped. So a container's elements
// are in the order of the list it gives assistive technologies, and only where it gives none in
// its automation list's or its subviews'. What VoiceOver speaks, and in what order, is a UI
// test's reading (UITestSupport.voiceOverReading).
//
// The simulator must have application accessibility on
// (AccessibilitySettings.isApplicationAccessibilityEnabled): with it off, SwiftUI makes no
// elements, and the read fails rather than compare an empty tree.
// `ios-device set <simulator> --app-accessibility` switches it on, and it stays on.
//
// A recorded tree, Trees/<name>.json: {"format": 1, "elements": [...]}, the elements in the order
// read, each with only the compared fields (`comparedFields` and any the test adds), a field with
// nothing left out. No place or size is in it. The attachment holds every recorded field and the
// frame.
//
// Environment (xcodebuild passes TEST_RUNNER_<NAME> to the test as <NAME>):
//   SCREEN_STATE_RECORD  1: each tree read is written beside the test instead of compared
//   SCREEN_STATE_ONLY    screen names, comma-separated: only these are read; a name that is no
//                        screen fails
//
// On a phone the layer is off, not failed: the recorded trees are files on the Mac.
import Accessibility
import CoreGraphics
import Foundation
import ObjectiveC
import SwiftUI
import Testing
import UIKit

@MainActor
enum ScreenState {
    // MARK: Fields

    /// The fields a recorded tree holds unless a test names more.
    nonisolated static let comparedFields = ["identifier", "label", "value", "hint", "traits", "actions"]

    /// Every field the reader records. Each is one property of UIKit's informal accessibility
    /// protocol on NSObject (UIAccessibility.h, UIAccessibilityContainer.h,
    /// UIAccessibilityCustomRotor.h) or UIAccessibilityIdentification's identifier, named without
    /// its `accessibility` prefix (`accessibilityCustomActions` is `actions`); `class` is the
    /// element's class.
    nonisolated static let recordedFields = [
        "actions", "activationPoint", "attributedHint", "attributedLabel", "attributedUserInputLabels",
        "attributedValue", "automationElements", "class", "containerType", "customRotors", "directTouchOptions",
        "dragSourceDescriptors", "dropPointDescriptors", "elements", "elementsHidden", "expandedStatus", "frame",
        "hint", "identifier", "isAccessibilityElement", "label", "language", "navigationStyle",
        "nextTextNavigationElement", "path", "previousTextNavigationElement", "respondsToUserInteraction",
        "shouldGroupAccessibilityChildren", "textInputResponder", "textualContext", "traits", "userInputLabels",
        "value", "viewIsModal",
    ]

    /// The fields of place and size: in the attachment, never in a recorded tree, which reads the
    /// same on any size of phone.
    nonisolated static let placeFields: Set<String> = ["activationPoint", "frame", "path"]

    // MARK: Where it runs

    /// True on a simulator only. The recorded trees are files on the Mac beside the test, so on a
    /// phone the layer is off: `@Suite(.enabled(if: ScreenState.isSimulator))`.
    nonisolated static var isSimulator: Bool {
        #if targetEnvironment(simulator)
            true
        #else
            false
        #endif
    }

    /// True when SCREEN_STATE_RECORD is 1 (or yes, or true): trees are written, not compared.
    nonisolated static var isRecording: Bool {
        let value = ProcessInfo.processInfo.environment["SCREEN_STATE_RECORD"] ?? ""
        return ["1", "yes", "true"].contains(value.lowercased())
    }

    /// Whether `screen` is to be read: true when SCREEN_STATE_ONLY is unset or names it. Throws
    /// when SCREEN_STATE_ONLY names anything that is not in `known`, so that a mistyped name can
    /// never pass a run that compared nothing.
    nonisolated static func isSelected(_ screen: String, among known: [String]) throws -> Bool {
        guard let only = ProcessInfo.processInfo.environment["SCREEN_STATE_ONLY"], !only.isEmpty else { return true }
        let named = only.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let unknown = named.filter { !known.contains($0) }
        guard !named.isEmpty, unknown.isEmpty else { throw Failure.noSuchScreen(unknown, known: known) }
        return named.contains(screen)
    }

    // MARK: Hosting and reading

    /// How a screen is hosted: what a project chooses, as values, never as an edit of this file.
    @MainActor
    struct Options {
        /// The window's size before it grows: an iPhone 18 Pro, in points.
        var size = CGSize(width: 402, height: 874)
        /// The tallest the window grows to hold a list. A longer screen fails.
        var tallest: CGFloat = 12 * 2622
        var textSize: UIContentSizeCategory = .large
        var appearance: UIUserInterfaceStyle = .light
        /// Given to a SwiftUI view's environment. A UIKit controller is hosted as it is.
        var locale = Locale(identifier: "en_US")
        /// How long the screen is left to lay itself out before the window grows.
        var settle: Duration = .milliseconds(600)
        /// The controls read as one element each, their children not walked.
        var controls: [Control] = []
    }

    /// A control class read as one element whose value `value` gives, its own children not
    /// walked: the system draws them, and their number and words are the runtime's. For example
    /// `Control(UIDatePicker.self) { day(of: $0) }` reads a date picker as its day. A nil value
    /// leaves the element's own accessibilityValue.
    @MainActor
    struct Control {
        let kind: AnyClass
        let value: (NSObject) -> String?

        init<Kind: NSObject>(_ kind: Kind.Type, value: @escaping (Kind) -> String?) {
            self.kind = kind
            self.value = { ($0 as? Kind).flatMap(value) }
        }
    }

    /// The scene of the app the test runs in. It connects a moment after launch.
    static func windowScene() async throws -> UIWindowScene {
        for _ in 0..<50 {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            if let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first {
                return scene
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Failure.noScene
    }

    /// Hosts `view` as `options` say and reads it. `name` names its tree and its attachment.
    static func read(_ view: some View, named name: String, options: Options = Options()) async throws -> Reading {
        let host = UIHostingController(
            rootView: view.environment(\.locale, options.locale).transaction { $0.animation = nil })
        return try await read(controller: host, named: name, options: options)
    }

    /// Hosts `controller` as `options` say, all but the locale, and reads it.
    static func read(controller: UIViewController, named name: String, options: Options = Options()) async throws
        -> Reading
    {
        try requireApplicationAccessibility()
        let scene = try await windowScene()
        let window = UIWindow(windowScene: scene)
        var frame = options.size
        window.frame = CGRect(origin: .zero, size: frame)
        window.windowLevel = .alert
        window.traitOverrides.preferredContentSizeCategory = options.textSize
        window.traitOverrides.userInterfaceStyle = options.appearance
        let animated = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        window.rootViewController = controller
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
            UIView.setAnimationsEnabled(animated)
        }
        window.layoutIfNeeded()
        try await Task.sleep(for: options.settle)
        window.layoutIfNeeded()
        try await grow(window, &frame, named: name, upTo: options.tallest)
        return try read(window: window, named: name, controls: options.controls)
    }

    /// Reads a window already hosted and settled, as it stands.
    static func read(window: UIWindow, named name: String, controls: [Control] = []) throws -> Reading {
        try requireApplicationAccessibility()
        var walk = Walk(screen: name, controls: controls)
        try walk.visit(window, depth: 0)
        guard !walk.elements.isEmpty else { throw Failure.emptyTree(name) }
        return try Reading(name: name, elements: walk.elements)
    }

    /// What one screen read: every element in the order read, with every recorded field.
    nonisolated struct Reading: Sendable {
        let name: String
        let elements: [Element]
        /// Every element with every recorded field and its frame, as JSON, for the test to attach.
        /// It is never compared and never committed.
        let attachment: Data
        var attachmentName: String { "\(name).screen-state.json" }

        init(name: String, elements: [Element]) throws {
            self.name = name
            self.elements = elements
            attachment = try ScreenState.encoded(Tree(elements: elements))
        }

        /// The tree that is recorded and compared: each element with only the compared fields.
        func tree(extraFields: [String] = []) throws -> Tree {
            let kept = try ScreenState.fields(adding: extraFields)
            return Tree(elements: elements.map { Element($0.fields.filter { kept.contains($0.key) }) })
        }
    }

    // MARK: Recorded trees

    /// The directory of recorded trees: `folder` beside the file that calls it.
    nonisolated static func trees(beside filePath: String = #filePath, folder: String = "Trees") -> URL {
        URL(filePath: filePath).deletingLastPathComponent().appending(path: folder, directoryHint: .isDirectory)
    }

    /// Compares the reading's tree with `<directory>/<name>.json`; a variant with no tree of its
    /// own is held to `<directory>/<base>.json`. When recording, the tree is written instead, and a
    /// variant that reads as its base keeps no tree of its own. A variant is held to the base's
    /// file as it stands, and tests run in no fixed order: after a base's tree changes, record
    /// twice. A difference, or no recorded tree, is an issue at the call; a tree that cannot be
    /// read or written throws.
    nonisolated static func compare(
        _ reading: Reading, in directory: URL, orElse base: String? = nil, extraFields: [String] = [],
        fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column
    ) throws {
        let location = SourceLocation(fileID: fileID, filePath: filePath, line: line, column: column)
        let tree = try reading.tree(extraFields: extraFields)
        let own = directory.appending(path: "\(reading.name).json")
        let other = base.map { directory.appending(path: "\($0).json") }
        let files = FileManager.default
        if isRecording {
            if let other, files.fileExists(atPath: other.path(percentEncoded: false)), try decoded(at: other) == tree {
                guard files.fileExists(atPath: own.path(percentEncoded: false)) else { return }
                do {
                    try files.removeItem(at: own)
                } catch {
                    throw Failure.notWritten(own.path(percentEncoded: false), String(describing: error))
                }
                return
            }
            try write(try encoded(tree), to: own)
            return
        }
        let falls = other != nil && !files.fileExists(atPath: own.path(percentEncoded: false))
        let golden = falls ? other ?? own : own
        let attached = "The whole read is attached as \(reading.attachmentName)."
        guard files.fileExists(atPath: golden.path(percentEncoded: false)) else {
            Issue.record(
                Comment(
                    rawValue:
                        "There is no recorded tree for \(reading.name) at \(own.path(percentEncoded: false)). \(attached) To record it, run with SCREEN_STATE_RECORD=1 (xcodebuild: TEST_RUNNER_SCREEN_STATE_RECORD=1)."
                ), sourceLocation: location)
            return
        }
        let recorded = try decoded(at: golden)
        guard recorded != tree else { return }
        let held =
            falls
            ? "\(reading.name) has no tree of its own, so it is held to \(base ?? "")'s, and does not read as it."
            : "\(reading.name) differs from its recorded tree."
        Issue.record(
            Comment(
                rawValue:
                    "\(held) \(difference(between: recorded.elements, and: tree.elements)) Recorded: \(golden.path(percentEncoded: false)). \(attached) If the change is meant, record anew with SCREEN_STATE_RECORD=1."
            ), sourceLocation: location)
    }

    // MARK: Values

    /// A recorded tree, or a whole reading: `{"format": 1, "elements": [...]}`.
    nonisolated struct Tree: Codable, Equatable, Sendable {
        var format: Int
        var elements: [Element]

        init(elements: [Element]) {
            format = 1
            self.elements = elements
        }
    }

    /// One element: its fields by name. A field with nothing is absent.
    nonisolated struct Element: Codable, Equatable, Sendable, CustomStringConvertible {
        var fields: [String: Value]

        init(_ fields: [String: Value]) { self.fields = fields }

        init(from decoder: any Decoder) throws {
            fields = try decoder.singleValueContainer().decode([String: Value].self)
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(fields)
        }

        subscript(_ field: String) -> Value? { fields[field] }

        /// Its identifier, else its label in quotes.
        var description: String {
            if case .text(let identifier)? = fields["identifier"] { return identifier }
            if case .text(let label)? = fields["label"] { return "\"\(label)\"" }
            return "(no identifier or label)"
        }
    }

    /// A field's value: text, a list of text, true or false, or numbers (a frame, a point).
    nonisolated enum Value: Codable, Equatable, Sendable, CustomStringConvertible {
        case text(String)
        case texts([String])
        case flag(Bool)
        case numbers([Double])

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let text = try? container.decode(String.self) {
                self = .text(text)
            } else if let flag = try? container.decode(Bool.self) {
                self = .flag(flag)
            } else if let texts = try? container.decode([String].self) {
                self = .texts(texts)
            } else if let numbers = try? container.decode([Double].self) {
                self = .numbers(numbers)
            } else {
                throw DecodingError.dataCorruptedError(
                    in: container, debugDescription: "a field is text, a list of text, true or false, or numbers")
            }
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .text(let text): try container.encode(text)
            case .texts(let texts): try container.encode(texts)
            case .flag(let flag): try container.encode(flag)
            case .numbers(let numbers): try container.encode(numbers)
            }
        }

        var description: String {
            switch self {
            case .text(let text): "\"\(text)\""
            case .texts(let texts): "[\(texts.map { "\"\($0)\"" }.joined(separator: ", "))]"
            case .flag(let flag): flag ? "true" : "false"
            case .numbers(let numbers): "[\(numbers.map { "\($0)" }.joined(separator: ", "))]"
            }
        }
    }

    nonisolated enum Failure: Error, CustomStringConvertible {
        case accessibilityOff(simulator: String)
        case noScene
        case emptyTree(String)
        case tooLong(String, needs: Int, tallest: Int)
        case didNotFit(String, rounds: Int, needs: Int, window: Int)
        case tooDeep(String, depth: Int)
        case noSuchScreen([String], known: [String])
        case unknownField([String])
        case placeInTree([String])
        case unreadable(String, String)
        case notWritten(String, String)

        var description: String {
            switch self {
            case .accessibilityOff(let simulator):
                "application accessibility is off in this simulator: run  ios-device set \(simulator) --app-accessibility"
                    + " (AccessibilitySettings.isApplicationAccessibilityEnabled is false, so the app makes no accessibility elements and a tree read now would be empty)."
            case .noScene: "The app has no window scene to host the screen in after 5 seconds."
            case .emptyTree(let name):
                "\(name) has no accessibility element: the screen drew nothing, or it was read before it was laid out. An empty tree is never recorded or compared."
            case .tooLong(let name, let needs, let tallest):
                "\(name) is longer than the tallest window it may be read in: its list needs \(needs) points, and the tallest is \(tallest). Its end would not be read. Pass a larger Options.tallest, or read the screen in parts."
            case .didNotFit(let name, let rounds, let needs, let window):
                "\(name)'s list did not settle at a length after \(rounds) rounds of growing the window: it needs \(needs) points, and the window is \(window)."
            case .tooDeep(let name, let depth):
                "\(name)'s accessibility tree is more than \(depth) levels deep; the walk stopped rather than leave out what is below."
            case .noSuchScreen(let names, let known):
                "SCREEN_STATE_ONLY names no screen known as \(names.isEmpty ? "(nothing)" : names.joined(separator: ", ")). The screens: \(known.joined(separator: ", "))."
            case .unknownField(let fields):
                "No field is recorded as \(fields.joined(separator: ", ")). The fields: \(ScreenState.recordedFields.joined(separator: ", "))."
            case .placeInTree(let fields):
                "\(fields.joined(separator: ", ")) are places or sizes: they are in the attachment and never in a recorded tree, which must read the same on any size of phone."
            case .unreadable(let path, let why):
                "The recorded tree at \(path) could not be read: \(why). Record it anew with SCREEN_STATE_RECORD=1, and look at what it writes."
            case .notWritten(let path, let why): "The tree could not be written to \(path): \(why)."
            }
        }
    }
}

// MARK: - Inside

extension ScreenState {
    private static let growingRounds = 10

    private static func requireApplicationAccessibility() throws {
        // `unsafe`: the SDK marks AccessibilitySettings an unsafe type; this reads one Bool of it.
        guard unsafe AccessibilitySettings.isApplicationAccessibilityEnabled else {
            throw Failure.accessibilityOff(simulator: simulatorName)
        }
    }

    /// The simulator's name as a shell word, from the environment simctl gives the app.
    private nonisolated static var simulatorName: String {
        guard let name = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"], !name.isEmpty else {
            return "<name>"
        }
        let plain = name.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0)
        }
        return plain ? name : "'\(name.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    /// A list makes only the rows its window holds, so it learns its length as the window grows.
    /// The window grows until the list fits, its top in view; a list longer than `most` fails.
    private static func grow(_ window: UIWindow, _ frame: inout CGSize, named name: String, upTo most: CGFloat)
        async throws
    {
        var needs: CGFloat = 0
        for _ in 0..<growingRounds {
            guard let list = list(in: window) else { return }
            let inset = list.adjustedContentInset
            let around = frame.height - list.convert(list.bounds, to: window).height
            needs = (list.contentSize.height + inset.top + inset.bottom + around).rounded(.up)
            if needs <= frame.height {
                let top = -inset.top
                if abs(list.contentOffset.y - top) < 0.5 { return }
                list.setContentOffset(CGPoint(x: list.contentOffset.x, y: top), animated: false)
                try await settle(window)
                continue
            }
            guard frame.height < most else { throw Failure.tooLong(name, needs: Int(needs), tallest: Int(most)) }
            frame.height = min(needs, most)
            window.frame = CGRect(origin: .zero, size: frame)
            try await settle(window)
        }
        throw Failure.didNotFit(name, rounds: growingRounds, needs: Int(needs), window: Int(frame.height))
    }

    private static func settle(_ window: UIWindow) async throws {
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        window.layoutIfNeeded()
    }

    /// The screen's list: the first view that scrolls and is about as wide as the window, looking
    /// level by level. A picker's wheels scroll too, and are narrower.
    /// The first list as wide as the window that hides rows below, or else the first. One that only moves sideways hides none.
    private static func list(in window: UIWindow) -> UIScrollView? {
        var level: [UIView] = [window]
        var first: UIScrollView?
        while !level.isEmpty {
            for case let list as UIScrollView in level where list.bounds.width >= window.bounds.width * 0.9 {
                let inset = list.adjustedContentInset
                if list.contentSize.height + inset.top + inset.bottom > list.bounds.height + 0.5 { return list }
                if list.contentSize.width <= list.bounds.width + 0.5 { first = first ?? list }
            }
            level = level.flatMap(\.subviews)
        }
        return first
    }

    /// The compared fields and `extra`, which must be recorded fields and no place or size.
    private nonisolated static func fields(adding extra: [String]) throws -> Set<String> {
        let unknown = extra.filter { !recordedFields.contains($0) }
        guard unknown.isEmpty else { throw Failure.unknownField(unknown) }
        let places = extra.filter { placeFields.contains($0) }
        guard places.isEmpty else { throw Failure.placeInTree(places) }
        return Set(comparedFields + extra)
    }

    private nonisolated static func encoded(_ tree: Tree) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(tree) + Data("\n".utf8)
    }

    private nonisolated static func decoded(at url: URL) throws -> Tree {
        let tree: Tree
        do {
            tree = try JSONDecoder().decode(Tree.self, from: try Data(contentsOf: url))
        } catch {
            throw Failure.unreadable(url.path(percentEncoded: false), String(describing: error))
        }
        guard tree.format == 1 else {
            throw Failure.unreadable(url.path(percentEncoded: false), "it is format \(tree.format), and this file reads format 1")
        }
        return tree
    }

    private nonisolated static func write(_ data: Data, to url: URL) throws {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            throw Failure.notWritten(url.path(percentEncoded: false), String(describing: error))
        }
    }

    /// The first element that differs, by its place, its name and each field that differs, and
    /// every identifier missing or new, so that a failure reads without opening the files.
    private nonisolated static func difference(between recorded: [Element], and now: [Element]) -> String {
        var said: [String] = []
        if let index = (0..<min(recorded.count, now.count)).first(where: { recorded[$0] != now[$0] }) {
            let was = recorded[index]
            let isNow = now[index]
            let fields = Set(was.fields.keys).union(isNow.fields.keys).sorted().filter { was[$0] != isNow[$0] }
            let changes = fields.map { field in
                "its \(field) was \(was[field]?.description ?? "absent"), and is now \(isNow[field]?.description ?? "absent")"
            }
            said.append("Element \(index) (\(was)): \(changes.joined(separator: "; ")).")
        } else if recorded.count != now.count {
            let index = min(recorded.count, now.count)
            said.append(
                recorded.count > now.count
                    ? "Element \(index) and those after it are gone; the first was \(recorded[index])."
                    : "Element \(index) and those after it are new; the first is \(now[index]).")
        }
        said.append("Elements: \(recorded.count) recorded, \(now.count) now.")
        func counted(_ elements: [Element]) -> [String: Int] {
            elements.reduce(into: [:]) { counts, element in
                if case .text(let identifier)? = element["identifier"] { counts[identifier, default: 0] += 1 }
            }
        }
        let before = counted(recorded)
        let after = counted(now)
        func more(in one: [String: Int], than other: [String: Int]) -> [String] {
            one.compactMap { id, count in count > other[id, default: 0] ? "\(id) ×\(count - other[id, default: 0])" : nil }
                .sorted()
        }
        let missing = more(in: before, than: after)
        let new = more(in: after, than: before)
        if !missing.isEmpty { said.append("Identifiers missing: \(missing.joined(separator: ", ")).") }
        if !new.isEmpty { said.append("Identifiers new: \(new.joined(separator: ", ")).") }
        return said.joined(separator: " ")
    }

    // MARK: The walk

    /// One walk of a window: an element is recorded and not looked into; a container gives its
    /// children from accessibilityElements where it has any, else from automationElements, else
    /// from accessibilityElementCount() and accessibilityElement(at:), else from its subviews in
    /// their own order.
    @MainActor
    private struct Walk {
        static let deepest = 200

        let screen: String
        let controls: [Control]
        private(set) var elements: [Element] = []
        private var seen: Set<ObjectIdentifier> = []
        /// Each object visited, held for the walk, so that no address is reused within it.
        private var held: [NSObject] = []

        init(screen: String, controls: [Control]) {
            self.screen = screen
            self.controls = controls
        }

        mutating func visit(_ object: Any, depth: Int) throws {
            guard let node = object as? NSObject, !node.accessibilityElementsHidden else { return }
            if let view = node as? UIView, view.isHidden || view.alpha < 0.01 { return }
            guard depth < Self.deepest else { throw Failure.tooDeep(screen, depth: Self.deepest) }
            guard seen.insert(ObjectIdentifier(node)).inserted else { return }
            held.append(node)
            let control = controls.first { node.isKind(of: $0.kind) }
            if node.isAccessibilityElement || control != nil {
                elements.append(Record.element(node, control: control))
                return
            }
            if let children = node.accessibilityElements, !children.isEmpty {
                for child in children { try visit(child, depth: depth + 1) }
                return
            }
            if let children = node.automationElements, !children.isEmpty {
                for child in children { try visit(child, depth: depth + 1) }
                return
            }
            let count = node.accessibilityElementCount()
            if count > 0, count != NSNotFound {
                for index in 0..<count {
                    if let child = node.accessibilityElement(at: index) { try visit(child, depth: depth + 1) }
                }
                return
            }
            guard let view = node as? UIView else { return }
            for subview in view.subviews { try visit(subview, depth: depth + 1) }
        }
    }

    /// One element's fields, from every accessibility property UIKit gives NSObject.
    @MainActor
    private enum Record {
        /// The public traits (UIAccessibilityConstants.h), by name; any other bit is `bitN`.
        static let traitNames: [(UIAccessibilityTraits, String)] = [
            (.button, "button"), (.link, "link"), (.header, "header"), (.searchField, "searchField"),
            (.image, "image"), (.selected, "selected"), (.playsSound, "playsSound"), (.keyboardKey, "keyboardKey"),
            (.staticText, "staticText"), (.summaryElement, "summaryElement"), (.notEnabled, "notEnabled"),
            (.updatesFrequently, "updatesFrequently"), (.startsMediaSession, "startsMediaSession"),
            (.adjustable, "adjustable"), (.allowsDirectInteraction, "allowsDirectInteraction"),
            (.causesPageTurn, "causesPageTurn"), (.tabBar, "tabBar"), (.toggleButton, "toggleButton"),
            (.supportsZoom, "supportsZoom"),
        ]

        static func element(_ node: NSObject, control: Control?) -> Element {
            var fields: [String: Value] = [:]
            func text(_ field: String, _ text: String?) {
                if let text, !text.isEmpty { fields[field] = .text(text) }
            }
            func texts(_ field: String, _ texts: [String]) {
                let kept = texts.filter { !$0.isEmpty }
                if !kept.isEmpty { fields[field] = .texts(kept) }
            }
            fields["class"] = .text(NSStringFromClass(type(of: node)))
            text("identifier", identifier(of: node))
            text("label", node.accessibilityLabel)
            texts("attributedLabel", attributes(of: [node.accessibilityAttributedLabel]))
            text("hint", node.accessibilityHint)
            texts("attributedHint", attributes(of: [node.accessibilityAttributedHint]))
            text("value", control?.value(node) ?? node.accessibilityValue)
            texts("attributedValue", attributes(of: [node.accessibilityAttributedValue]))
            texts("traits", names(of: node.accessibilityTraits))
            fields["frame"] = numbers(node.accessibilityFrame)
            if let path = node.accessibilityPath { fields["path"] = numbers(path.bounds) }
            fields["activationPoint"] = numbers(node.accessibilityActivationPoint)
            text("language", node.accessibilityLanguage)
            fields["isAccessibilityElement"] = .flag(node.isAccessibilityElement)
            fields["elementsHidden"] = .flag(node.accessibilityElementsHidden)
            fields["viewIsModal"] = .flag(node.accessibilityViewIsModal)
            fields["shouldGroupAccessibilityChildren"] = .flag(node.shouldGroupAccessibilityChildren)
            fields["navigationStyle"] = .text(name(of: node.accessibilityNavigationStyle))
            fields["respondsToUserInteraction"] = .flag(node.accessibilityRespondsToUserInteraction)
            texts("userInputLabels", node.accessibilityUserInputLabels ?? [])
            texts("attributedUserInputLabels", attributes(of: node.accessibilityAttributedUserInputLabels ?? []))
            text("textualContext", node.accessibilityTextualContext?.rawValue)
            texts("directTouchOptions", names(of: node.accessibilityDirectTouchOptions))
            fields["expandedStatus"] = .text(name(of: node.accessibilityExpandedStatus))
            texts("actions", (node.accessibilityCustomActions ?? []).map(\.name))
            texts(
                "customRotors",
                (node.accessibilityCustomRotors ?? []).map {
                    $0.name.isEmpty ? "system\($0.systemRotorType.rawValue)" : $0.name
                })
            texts("dragSourceDescriptors", (node.accessibilityDragSourceDescriptors ?? []).map(\.name))
            texts("dropPointDescriptors", (node.accessibilityDropPointDescriptors ?? []).map(\.name))
            text("previousTextNavigationElement", node.accessibilityPreviousTextNavigationElement.map(brief))
            text("nextTextNavigationElement", node.accessibilityNextTextNavigationElement.map(brief))
            text(
                "textInputResponder",
                node.accessibilityTextInputResponder.map { NSStringFromClass(type(of: $0 as AnyObject)) })
            texts("elements", (node.accessibilityElements ?? []).map(brief))
            texts("automationElements", (node.automationElements ?? []).map(brief))
            fields["containerType"] = .text(name(of: node.accessibilityContainerType))
            return Element(fields)
        }

        /// The identifier by protocol, else by name: SwiftUI's elements answer for it without
        /// saying they conform to UIAccessibilityIdentification.
        static func identifier(of node: NSObject) -> String? {
            if let named = node as? any UIAccessibilityIdentification { return named.accessibilityIdentifier }
            guard node.responds(to: NSSelectorFromString("accessibilityIdentifier")) else { return nil }
            return node.value(forKey: "accessibilityIdentifier") as? String
        }

        /// Another element, as a word: its identifier, else its label, else its class.
        static func brief(_ object: Any) -> String {
            guard let node = object as? NSObject else { return String(describing: type(of: object)) }
            if let identifier = identifier(of: node), !identifier.isEmpty { return identifier }
            if let label = node.accessibilityLabel, !label.isEmpty { return label }
            return NSStringFromClass(type(of: node))
        }

        /// The names of the attributes the strings carry; their text is the plain property's.
        static func attributes(of strings: [NSAttributedString?]) -> [String] {
            var names: Set<String> = []
            for case let string? in strings {
                // `unsafe`: the block is handed a pointer to stop the walk, which this never touches.
                unsafe string.enumerateAttributes(in: NSRange(location: 0, length: string.length)) { attributes, _, _ in
                    names.formUnion(attributes.keys.map(\.rawValue))
                }
            }
            return names.sorted()
        }

        static func names(of traits: UIAccessibilityTraits) -> [String] {
            var rest = traits.rawValue
            var names: [String] = []
            for (trait, name) in traitNames where traits.contains(trait) {
                names.append(name)
                rest &= ~trait.rawValue
            }
            for bit in 0..<64 where rest & (UInt64(1) << UInt64(bit)) != 0 {
                names.append("bit\(bit)")
            }
            return names.sorted()
        }

        static let touchNames: [(UIAccessibility.DirectTouchOptions, String)] = [
            (.silentOnTouch, "silentOnTouch"), (.requiresActivation, "requiresActivation"),
        ]

        static func names(of options: UIAccessibility.DirectTouchOptions) -> [String] {
            var rest = options.rawValue
            var names: [String] = []
            for (option, name) in touchNames where options.contains(option) {
                names.append(name)
                rest &= ~option.rawValue
            }
            for bit in 0..<UInt.bitWidth where rest & (UInt(1) << UInt(bit)) != 0 {
                names.append("bit\(bit)")
            }
            return names
        }

        static func name(of style: UIAccessibilityNavigationStyle) -> String {
            switch style {
            case .automatic: "automatic"
            case .separate: "separate"
            case .combined: "combined"
            @unknown default: "raw\(style.rawValue)"
            }
        }

        static func name(of status: UIAccessibility.ExpandedStatus) -> String {
            switch status {
            case .unsupported: "unsupported"
            case .expanded: "expanded"
            case .collapsed: "collapsed"
            @unknown default: "raw\(status.rawValue)"
            }
        }

        static func name(of type: UIAccessibilityContainerType) -> String {
            switch type {
            case .none: "none"
            case .dataTable: "dataTable"
            case .list: "list"
            case .landmark: "landmark"
            case .semanticGroup: "semanticGroup"
            @unknown default: "raw\(type.rawValue)"
            }
        }

        /// A rectangle as x, y, width and height, to a hundredth of a point; absent when not finite.
        static func numbers(_ rect: CGRect) -> Value? {
            rounded([rect.origin.x, rect.origin.y, rect.size.width, rect.size.height])
        }

        static func numbers(_ point: CGPoint) -> Value? { rounded([point.x, point.y]) }

        private static func rounded(_ numbers: [CGFloat]) -> Value? {
            let numbers = numbers.map(Double.init)
            guard numbers.allSatisfy(\.isFinite) else { return nil }
            return .numbers(numbers.map { ($0 * 100).rounded() / 100 })
        }
    }
}
