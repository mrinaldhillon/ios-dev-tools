// The device plugin's hands on a device: one UI test that listens on a socket and does what the Mac
// asks. `ios-device` builds it with xcodebuild, starts it, and speaks to it (docs/device.md).
//
// One connection carries one request, a line of JSON, and gets one line of JSON back. A request
// without the session's token gets no action. The test ends on `end`, or after `IDT_IDLE` seconds
// with no request.
import Synchronization
import XCTest

@MainActor
final class Runner: XCTestCase {
    /// What a command could not do, as a word the Mac turns into a sentence.
    private struct Failure: Error, @unchecked Sendable {
        var reply: [String: Any]
        init(_ error: String, _ more: [String: Any] = [:]) { reply = more.merging(["ok": false, "error": error]) { $1 } }
    }

    private nonisolated let issues = Mutex<[String]>([])
    /// The app the last command was about.
    private var last: String?
    /// The app this command needs in front: none for the Home Screen, which is always there.
    private var front: XCUIApplication?
    private var client: Int32 = -1

    /// XCUIAutomation reports a failed action as a test issue. It is kept for the answer and not
    /// recorded, so that the test goes on.
    nonisolated override func record(_ issue: XCTIssue) {
        issues.withLock { $0.append(issue.compactDescription) }
    }

    func testServe() {
        continueAfterFailure = true
        let environment = ProcessInfo.processInfo.environment
        guard let token = environment["IDT_TOKEN"], token.utf8.count >= 32,
              let port = environment["IDT_PORT"].flatMap({ UInt16($0) })
        else { return print("IDT stopped: no token or no port was given") }
        let host = environment["IDT_HOST"] ?? "::1"
        let idle = environment["IDT_IDLE"].flatMap { TimeInterval($0) } ?? 600

        let listener = socket(AF_INET6, SOCK_STREAM, 0)
        defer { close(listener) }
        var on: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in6()
        address.sin6_family = sa_family_t(AF_INET6)
        address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        address.sin6_port = port.bigEndian
        guard inet_pton(AF_INET6, host, &address.sin6_addr) == 1 else { return print("IDT stopped: \(host) is not an IPv6 address") }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
        }
        guard bound == 0, listen(listener, 4) == 0 else {
            return print("IDT stopped: cannot listen on port \(port): \(String(cString: strerror(errno)))")
        }
        print("IDT listening")

        var last = Date()
        var ended = false
        while !ended, Date().timeIntervalSince(last) < idle {
            var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            guard poll(&ready, 1, 200) > 0 else { continue }
            client = accept(listener, nil, nil)
            guard client >= 0 else { continue }
            defer { close(client) }
            // A peer that has gone must cost an error, and not a signal that ends the test.
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            var patience = timeval(tv_sec: 10, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
            patience.tv_sec = 1
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
            guard let request = read(from: client) else { continue }
            guard request["token"] as? String == token else {
                send(["ok": false, "error": "token"], to: client)
                continue
            }
            ended = request["command"] as? String == "end"
            send(ended ? ["ok": true] : answer(request), to: client)
            last = Date()
        }
        print("IDT ended")
    }

    private func read(from client: Int32) -> [String: Any]? {
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        // The Mac sends its line at once. A peer that sends slowly, or nothing, holds the one
        // connection for three seconds and no longer.
        let deadline = Date().addingTimeInterval(3)
        while bytes.count < 1 << 20, !bytes.contains(10), Date() < deadline {
            let count = Darwin.read(client, &buffer, buffer.count)
            if count < 0, errno == EAGAIN || errno == EINTR { continue }
            guard count > 0 else { break }
            bytes.append(contentsOf: buffer.prefix(count))
        }
        return (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any]
    }

    private func send(_ reply: [String: Any], to client: Int32) {
        guard var bytes = try? JSONSerialization.data(withJSONObject: reply) else { return }
        bytes.append(10)
        bytes.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let count = write(client, raw.baseAddress! + sent, raw.count - sent)
                guard count > 0 else { break }
                sent += count
            }
        }
    }

    /// One command's answer. What XCUIAutomation reported while it ran is the error, cut to its
    /// first line: the rest is the whole element tree.
    private func answer(_ request: [String: Any]) -> [String: Any] {
        issues.withLock { $0 = [] }
        var reply: [String: Any]
        do { reply = try perform(request) } catch let failure as Failure {
            // An element that was not found because the query itself failed is not "no such element".
            if failure.reply["error"] as? String == "no-match", let said = reported() { return ["ok": false, "error": "failed", "said": said] }
            return UIAccessibility.isVoiceOverRunning ? failure.reply.merging(["voiceOver": true]) { $1 } : failure.reply
        } catch {
            return ["ok": false, "error": "failed", "said": String("\(error)".prefix(300))]
        }
        if let said = reported() { reply = ["ok": false, "error": "failed", "said": said] }
        // A step can end the app, or send it to the back: whoever asked has to hear of it.
        if let front, front.state != .runningForeground { reply["state"] = front.state.rawValue }
        if UIAccessibility.isVoiceOverRunning { reply["voiceOver"] = true }
        return reply
    }

    private func reported() -> String? {
        guard let first = issues.withLock({ $0 }).first else { return nil }
        return String((first.split(separator: "\n").first.map(String.init) ?? first).prefix(300))
    }

    private func perform(_ request: [String: Any]) throws -> [String: Any] {
        let command = request["command"] as? String ?? ""
        front = nil
        if command == "ping" { return ["ok": true] }
        if command == "front" { return inFront(awaiting: request["awaiting"] as? String) }
        if command == "hinge" {
            guard let hinge = XCUIDevice.shared.hinge else { throw Failure("no-hinge") }
            hinge.angle = (request["angle"] as? Double ?? 180) * .pi / 180  // Apple's are radians
            return ["ok": true, "angle": Double(hinge.angle) * 180 / .pi]
        }
        if command == "press" { return try press(request["button"] as? String ?? "") }

        let bundle = request["app"] as? String ?? "com.apple.springboard"
        let app = XCUIApplication(bundleIdentifier: bundle)
        if command == "state" { return ["ok": true, "state": app.state.rawValue] }
        if bundle != "com.apple.springboard" { last = bundle }
        // The Home Screen is always there. Another app must be in front: it is never started from here.
        if bundle != "com.apple.springboard", !app.wait(for: .runningForeground, timeout: 3) {
            throw Failure("not-front", ["state": app.state.rawValue])
        }
        if bundle != "com.apple.springboard" { front = app }
        switch command {
        case "elements":
            if request["atRest"] as? Bool == true { settle(app) }
            do {
                var list = flat(try tree(app))
                // Which field has the keyboard, no snapshot says (`hasFocus` is the focus of a hardware keyboard): one question more, when there is one.
                if list.contains(where: { $0["type"] as? Int == Int(XCUIElement.ElementType.keyboard.rawValue) }), let holder = try? holder(app).snapshot(),
                   let at = list.lastIndex(where: { $0["type"] as? Int == Int(holder.elementType.rawValue) && $0["frame"] as? [Double] == rounded(holder.frame) }) {
                    list[at]["focused"] = true
                }
                return ["ok": true, "elements": list]
            } catch { throw Failure("failed", ["said": String("\(error)".prefix(300))]) }
        case "tap":
            let hold = request["hold"] as? Double ?? 0
            let twice = request["double"] as? Bool ?? false
            if let x = request["x"] as? Double, let y = request["y"] as? Double {
                // A touch on a screen that still moves is dropped, or lands on what slides by.
                let under = settle(app).flatMap { named(at: CGPoint(x: x, y: y), $0, app) }
                let point = point(app, x, y)
                if hold > 0 { point.press(forDuration: hold) } else if twice { point.doubleTap() } else { point.tap() }
                settle(app)
                return under.map { ["ok": true, "under": $0] } ?? ["ok": true]
            }
            let (element, record) = try locate(app, request, enabled: true, orRow: true)
            if !element.isHittable {
                let middle = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                if hold > 0 { middle.press(forDuration: hold) } else if twice { middle.doubleTap() } else { middle.tap() }
            } else if hold > 0 { element.press(forDuration: hold) } else if twice { element.doubleTap() } else if let (before, now) = flip(app, element) {
                guard let now else { return ["ok": true, "element": record, "gone": true] }
                return ["ok": true, "element": record, "flipped": now != before, "now": now]
            } else { element.tap() }
            var reply: [String: Any] = ["ok": true, "element": record]
            if let after = settle(app) { reply["after"] = successor(of: record, in: after) ?? [:] }
            return reply
        case "adjust":
            return try adjust(app, request)
        case "scroll":
            return try scroll(app, request)
        case "audit":
            settle(app)
            var found: [[String: Any]] = []
            do {
                try app.performAccessibilityAudit { issue in
                    let element = (try? issue.element?.snapshot()).flatMap { $0 }
                    found.append(["kind": self.name(of: issue.auditType), "said": issue.compactDescription].merging(element.map { ["element": self.record($0, depth: 0)] } ?? [:]) { $1 })
                    return true  // taken note of: the audit is not to fail the test
                }
            } catch { throw Failure("failed", ["said": String("the audit did not run: \(error)".prefix(300))]) }
            return ["ok": true, "issues": found]
        case "wait":
            return try wait(app, request)
        case "pinch":
            var reply: [String: Any] = ["ok": true]
            var target: XCUIElement = app
            if names(request) { (target, reply["element"]) = try locate(app, request) }
            let scale = request["scale"] as? Double ?? 1
            target.pinch(withScale: scale, velocity: scale < 1 ? -1 : 1)
            settle(app)
            return reply
        case "type":
            var reply: [String: Any] = ["ok": true]
            var field: XCUIElement = app
            if names(request) || request["type"] != nil {
                (field, reply["element"]) = try focus(app, request)
                if request["replace"] as? Bool == true { try clear(app, field) }
            }
            field.typeText(request["text"] as? String ?? "")
            settle(app)
            return reply
        case "swipe":
            if let from = request["from"] as? [Double], let to = request["to"] as? [Double], from.count == 2, to.count == 2 {
                settle(app)
                point(app, from[0], from[1]).press(forDuration: request["holdFirst"] as? Double ?? 0.05, thenDragTo: point(app, to[0], to[1]),
                                                   withVelocity: speed(hypot(to[0] - from[0], to[1] - from[1])),
                                                   thenHoldForDuration: request["hold"] as? Double ?? 0)
                settle(app)
                return ["ok": true]
            }
            var reply: [String: Any] = ["ok": true]
            var target: XCUIElement = app
            if names(request) {
                let (element, record) = try locate(app, request, orRow: true)
                target = element
                reply["element"] = record
                let ends: [String: (CGVector, CGVector)] = [
                    "up": (CGVector(dx: 0.5, dy: 0.8), CGVector(dx: 0.5, dy: 0.2)), "down": (CGVector(dx: 0.5, dy: 0.2), CGVector(dx: 0.5, dy: 0.8)),
                    "left": (CGVector(dx: 0.8, dy: 0.5), CGVector(dx: 0.2, dy: 0.5)), "right": (CGVector(dx: 0.2, dy: 0.5), CGVector(dx: 0.8, dy: 0.5)),
                ]
                if !element.isHittable, let (from, to) = ends[request["direction"] as? String ?? ""] {
                    element.coordinate(withNormalizedOffset: from).press(forDuration: 0.05, thenDragTo: element.coordinate(withNormalizedOffset: to),
                                                                         withVelocity: .fast, thenHoldForDuration: 0)
                    settle(app)
                    return reply
                }
            }
            switch request["direction"] as? String {
            case "up": target.swipeUp()
            case "down": target.swipeDown()
            case "left": target.swipeLeft()
            case "right": target.swipeRight()
            default: throw Failure("unknown")
            }
            settle(app)
            return reply
        default:
            throw Failure("unknown")
        }
    }

    /// The apps in front of the Home Screen, whose own tree names them: "card:<bundle identifier>:sceneID:…" (iOS 27).
    private func ahead(of board: XCUIApplication) -> [String] {
        let names = (try? board.snapshot()).map { flat($0) } ?? []
        let cards = names.compactMap { ($0["identifier"] as? String)?.split(separator: ":") }.filter { $0.count > 2 && $0[0] == "card" }
        return Set(cards.map { String($0[1]) } + [last].compactMap(\.self)).sorted()
            .filter { XCUIApplication(bundleIdentifier: $0).state == .runningForeground }
    }

    /// The app in front, and whether an alert of iOS's own is over it. While one app gives way to another both say that
    /// they are in front, which only an iPad's apps can be for long: it looks until one is left and two looks agree. It
    /// reads nothing of the app, which a debugger may have stopped.
    private func inFront(awaiting bundle: String?) -> [String: Any] {
        if let bundle { _ = XCUIApplication(bundleIdentifier: bundle).wait(for: .runningForeground, timeout: 5) }
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deadline = Date().addingTimeInterval(5)
        var (apps, before) = (ahead(of: board), [String]())
        repeat {
            before = apps
            pause(0.2)
            apps = ahead(of: board)
        } while (apps != before || (apps.count > 1 && UIDevice.current.userInterfaceIdiom != .pad)) && Date() < deadline
        return ["ok": true, "apps": apps, "alert": board.alerts.count > 0]
    }

    private func press(_ name: String) throws -> [String: Any] {
        let button: XCUIDevice.Button
        switch name {
        case "home": button = .home
        case "action": button = .action
        case "camera": button = .camera
        #if !targetEnvironment(simulator)
        case "volumeUp": button = .volumeUp
        case "volumeDown": button = .volumeDown
        #endif
        default: throw Failure("no-button")
        }
        guard XCUIDevice.shared.hasHardwareButton(button) else { throw Failure("no-button") }
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let ahead = button == .home ? ahead(of: board) : []
        XCUIDevice.shared.press(button)
        // After Home an app goes on saying that it is in front for a second or so, and a touch meant
        // for it would land on the Home Screen: the answer waits until the app says otherwise.
        let deadline = Date().addingTimeInterval(4)
        for bundle in ahead {
            let app = XCUIApplication(bundleIdentifier: bundle)
            while app.state == .runningForeground, Date() < deadline { pause(0.1) }
            if app.state == .runningForeground { throw Failure("still-front", ["app": bundle]) }
        }
        settle(board)
        return ["ok": true]
    }

    /// The one element a request names: by label, identifier or both, of a type or of any, and the
    /// `index`th when several match. It must be there within `wait` seconds and able to take a touch.
    private func names(_ request: [String: Any]) -> Bool {
        ["label", "identifier", "labelStarts", "identifierStarts"].contains { request[$0] != nil }
    }

    /// Labels that read as this one does: a clock time, `5:55 PM`, holds a narrow space that is printed like any other, and whoever names
    /// the element again writes a plain one.
    private func reads(_ label: String, andMore: Bool = false) -> NSPredicate {
        guard label.contains(where: \.isWhitespace) else { return NSPredicate(format: andMore ? "label BEGINSWITH %@" : "label == %@", label) }
        let pattern = label.split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace)
            .map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s")
        return NSPredicate(format: "label MATCHES %@", andMore ? pattern + "(?s).*" : pattern)
    }

    private func plain(_ label: String) -> String { String(label.map { $0.isWhitespace ? " " : $0 }) }

    private func locate(_ app: XCUIApplication, _ request: [String: Any], enabled: Bool = false, orRow: Bool = false) throws -> (XCUIElement, [String: Any]) {
        var wanted: [NSPredicate] = []
        if let label = request["label"] as? String { wanted.append(reads(label)) }
        if let identifier = request["identifier"] as? String { wanted.append(NSPredicate(format: "identifier == %@", identifier)) }
        // A long name is printed cut: the Mac then sends its start.
        if let label = request["labelStarts"] as? String { wanted.append(reads(label, andMore: true)) }
        if let identifier = request["identifierStarts"] as? String { wanted.append(NSPredicate(format: "identifier BEGINSWITH %@", identifier)) }
        let type = XCUIElement.ElementType(rawValue: UInt(request["type"] as? Int ?? 0)) ?? .any
        let query = app.descendants(matching: type).matching(NSCompoundPredicate(andPredicateWithSubpredicates: wanted))
        let deadline = Date().addingTimeInterval(request["wait"] as? Double ?? 3)
        let index = request["index"] as? Int
        var count = query.count
        while count < index ?? 1, Date() < deadline {
            try attend()
            pause(0.2)
            count = query.count
        }
        guard count > 0 else { throw Failure("no-match", ["labels": (try? look(app)).map { labels($0) } ?? []]) }
        if count > 1, index == nil {
            let some = query.allElementsBoundByIndex.prefix(8).compactMap { try? $0.snapshot() }
            // The text inside a button carries the button's label. Matches that all lie inside the
            // first one are the same thing to a finger: the first, the outermost, is taken.
            guard some.count == count, let first = some.first?.frame, some.dropFirst().allSatisfy({ first.contains($0.frame) }) else {
                throw Failure("several", ["count": count, "matches": some.map { record($0, depth: 0) }])
            }
        }
        guard (index ?? 1) <= count else { throw Failure("no-match", ["count": count]) }
        let element = query.element(boundBy: (index ?? 1) - 1)
        // An attribute of an element that has gone fails the test: read it from a snapshot.
        guard var snapshot = try? element.snapshot() else { throw Failure("no-match") }
        // An element that is sliding in cannot take a touch yet, and a control that is off takes it and does nothing.
        var hittable = element.isHittable || (orRow && isInRow(app, snapshot))
        while !hittable || (enabled && !snapshot.isEnabled), Date() < deadline {
            try attend()
            pause(0.2)
            hittable = element.isHittable || (orRow && isInRow(app, snapshot))
            snapshot = (try? element.snapshot()) ?? snapshot
        }
        guard hittable else { throw Failure("covered", ["element": record(snapshot, depth: 0)]) }
        snapshot = (try? element.snapshot()) ?? snapshot
        guard !enabled || snapshot.isEnabled else { throw Failure("disabled", ["element": record(snapshot, depth: 0)]) }
        return (element, record(snapshot, depth: 0))
    }

    /// The element that has the keyboard.
    private func holder(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch
    }

    /// Taps a field until it has the keyboard. The tap can be dropped, or the app can give the keyboard to
    /// another field: what is typed then, and what is emptied first, would be that one's.
    private func focus(_ app: XCUIApplication, _ request: [String: Any]) throws -> (XCUIElement, [String: Any]) {
        let holder = holder(app)
        var other: (any XCUIElementSnapshot)?
        for _ in 1...2 {
            let (element, record) = try locate(app, request, enabled: true)
            element.tap()
            settle(app)
            let deadline = Date().addingTimeInterval(1)
            repeat {
                // Where no element says that it has the keyboard, XCUIAutomation's own check is left to decide.
                guard holder.exists, let held = try? holder.snapshot() else { return (element, record) }
                // The field can be inside what was named, or around it. One that has gone holds no keyboard.
                let frame = (try? element.snapshot())?.frame
                if let frame, held.frame.contains(frame) || frame.contains(held.frame) { return (holder, record) }
                other = held
                pause(0.2)
            } while Date() < deadline
            if !element.exists { break }
        }
        throw Failure("no-focus", other.map { ["element": record($0, depth: 0)] } ?? [:])
    }

    // MARK: A look at the whole screen

    /// An element as one look at the screen found it, and where the one it is inside stands in that look.
    private struct Seen {
        var node: any XCUIElementSnapshot
        var parent: Int?
        var frame: CGRect { node.frame }
    }

    /// Ends a command that nobody waits for any more, or whose app has left the front: iOS soon suspends that
    /// one, and it then answers nothing.
    private func attend() throws {
        var byte: UInt8 = 0
        if recv(client, &byte, 1, MSG_PEEK | MSG_DONTWAIT) == 0 { throw Failure("gone") }
        if let front, front.state != .runningForeground { throw Failure("not-front", ["state": front.state.rawValue]) }
    }

    private func look(_ app: XCUIApplication) throws -> [Seen] {
        try attend()
        var seen: [Seen] = []
        func add(_ node: any XCUIElementSnapshot, _ parent: Int?) {
            seen.append(Seen(node: node, parent: parent))
            let own = seen.count - 1
            for child in node.children { add(child, own) }
        }
        do {
            let (whole, over) = try tree(app)
            add(whole, nil)
            let window = seen.lastIndex { $0.parent == 0 }
            for screen in over { add(screen, window) }
        } catch { throw Failure("failed", ["said": String("\(error)".prefix(300))]) }
        return seen
    }

    /// What can be named on a screen, for an answer that says what is there in place of what was asked for.
    private func labels(_ seen: [Seen]) -> [String] {
        var known: Set<String> = []
        return seen.dropFirst().compactMap { one in
            let label = String(one.node.label.prefix(200))
            return label.isEmpty || one.node.elementType == .key || !known.insert(label).inserted ? nil : label
        }
    }

    /// The smallest element with a name that holds a point, and that a finger reaches: a list's rows lie under its bars.
    private func named(at point: CGPoint, _ tree: [[String: Any]], _ app: XCUIApplication) -> [String: Any]? {
        func area(_ element: [String: Any]) -> Double? {
            guard let frame = element["frame"] as? [Double], frame.count == 4, element["label"] != nil || element["identifier"] != nil,
                  CGRect(x: frame[0], y: frame[1], width: frame[2], height: frame[3]).contains(point) else { return nil }
            return frame[2] * frame[3]
        }
        return tree.dropFirst().reversed().compactMap { element in area(element).map { (element, $0) } }.sorted { $0.1 < $1.1 }.prefix(6).first { one, _ in
            let type = XCUIElement.ElementType(rawValue: UInt(one["type"] as? Int ?? 0)) ?? .any
            let alike = NSPredicate(format: "label == %@ AND identifier == %@", one["label"] as? String ?? "", one["identifier"] as? String ?? "")
            return app.descendants(matching: type).matching(alike).allElementsBoundByIndex.contains { $0.isHittable && $0.frame.contains(point) }
        }?.0
    }

    /// An element as a later look finds it: of several of its name the one nearest its place, else the one that has its
    /// identifier, else the one of its kind in its place, which then has another label.
    private func successor(of element: [String: Any], in tree: [[String: Any]]) -> [String: Any]? {
        let place = element["frame"] as? [Double] ?? []
        func away(_ other: [String: Any]) -> Double {
            zip(other["frame"] as? [Double] ?? [], place).reduce(0) { $0 + abs($1.0 - $1.1) }
        }
        let alike = tree.filter { same($0, element) }
        if let nearest = alike.min(by: { away($0) < away($1) }) { return nearest }
        let kind = tree.filter { $0["type"] as? Int == element["type"] as? Int }
        if let identifier = element["identifier"] as? String, let one = kind.first(where: { $0["identifier"] as? String == identifier }) { return one }
        return kind.first { $0["label"] != nil && away($0) < 4 }
    }

    private func same(_ one: [String: Any], _ other: [String: Any]) -> Bool {
        ["type", "label", "identifier"].allSatisfy { "\(one[$0] ?? "")" == "\(other[$0] ?? "")" }
    }

    /// Whether a finger can reach an element: the tree holds what a sheet covers too.
    private func reachable(_ app: XCUIApplication, _ node: any XCUIElementSnapshot, there: Bool = false) -> Bool {
        let alike = NSPredicate(format: "label == %@ AND identifier == %@", node.label, node.identifier)
        return app.descendants(matching: node.elementType).matching(alike).allElementsBoundByIndex.contains {
            $0.isHittable && (!there || (try? $0.snapshot())?.frame == node.frame)
        }
    }

    /// Whether an element is in front of everything else. Apple's `isHittable` answers for the one element alone, and in SwiftUI what lies
    /// around it often takes the touch in its place: a stepper for its text, which has the stepper's name, and a row for a picture in it.
    private func isInFront(_ app: XCUIApplication, _ index: Int, _ seen: [Seen]) -> Bool {
        let one = seen[index]
        return reachable(app, one.node) || seen.indices.contains {
            $0 != index && $0 != 0 && !one.node.label.isEmpty && seen[$0].node.label == one.node.label
                && seen[$0].frame.contains(one.frame) && reachable(app, seen[$0].node)
        } || isInRow(app, index, seen)
    }

    /// The same, in a new look at the screen, for an element that a touch at its middle is to go to by way of its row.
    private func isInRow(_ app: XCUIApplication, _ node: any XCUIElementSnapshot) -> Bool {
        guard let seen = try? look(app), let index = seen.firstIndex(where: {
            $0.frame == node.frame && $0.node.elementType == node.elementType && $0.node.label == node.label && $0.node.identifier == node.identifier
        }) else { return false }
        return isInRow(app, index, seen)
    }

    private func isInRow(_ app: XCUIApplication, _ index: Int, _ seen: [Seen]) -> Bool {
        let node = seen[index].node, middle = CGPoint(x: node.frame.midX, y: node.frame.midY)
        // Under a bar the row can still be reached beside it, and the picture cannot.
        guard view(of: index, seen).contains(middle) else { return false }
        let alike = NSPredicate(format: "label == %@ AND identifier == %@", node.label, node.identifier)
        return app.cells.containing(alike).allElementsBoundByIndex.contains { $0.isHittable && $0.frame.contains(middle) }
    }

    /// The elements `index` is inside, the nearest first.
    private func around(_ index: Int, _ seen: [Seen]) -> [Int] {
        Array(sequence(first: index) { seen[$0].parent }.dropFirst())
    }

    /// The first element a request means. Keys of a keyboard are not meant: a letter is in many words.
    private func find(_ request: [String: Any], _ seen: [Seen]) -> Int? { all(request, seen).first }

    private func all(_ request: [String: Any], _ seen: [Seen]) -> [Int] {
        let type = request["type"] as? Int ?? 0
        let held = (request["contains"] as? String).map { plain($0).lowercased() }
        let label = (request["label"] as? String).map(plain), labelStarts = (request["labelStarts"] as? String).map(plain)
        return seen.indices.dropFirst().filter { index in
            let node = seen[index].node
            let texts = [node.label, node.identifier, node.value.map { "\($0)" } ?? "", node.placeholderValue ?? ""]
            return (type == 0 || Int(node.elementType.rawValue) == type) && node.elementType != .key
                && label.map { plain(node.label) == $0 } ?? true
                && (request["identifier"] as? String).map { node.identifier == $0 } ?? true
                && labelStarts.map { plain(node.label).hasPrefix($0) } ?? true
                && (request["identifierStarts"] as? String).map { node.identifier.hasPrefix($0) } ?? true
                && held.map { held in texts.contains { plain($0).lowercased().contains(held) } } ?? true
        }
    }

    /// Waits until an element is there, or with `gone` until none is.
    private func wait(_ app: XCUIApplication, _ request: [String: Any]) throws -> [String: Any] {
        let gone = request["gone"] as? Bool ?? false
        let start = Date()
        let deadline = start.addingTimeInterval(request["seconds"] as? Double ?? 10)
        while true {
            let seen = try look(app)
            let matches = all(request, seen)
            // What is on the screen has to be in front too. What lies beyond its edge covers nothing, and is told as such.
            // A sheet's elements come after those it covers, so after the first match the last ones are asked.
            let found = gone ? matches.first : (matches.prefix(1) + matches.dropFirst().reversed()).enumerated().first { turn, index in
                let one = seen[index]
                guard turn < 8 || Date() < deadline else { return false }
                guard seen[0].frame.contains(CGPoint(x: one.frame.midX, y: one.frame.midY)) else { return true }
                return isInFront(app, index, seen)
            }?.element
            if (found == nil) == gone {
                var reply: [String: Any] = ["ok": true, "took": Date().timeIntervalSince(start), "screen": rounded(app.frame)]
                if let found { reply["element"] = record(seen[found].node, depth: 0) }
                return reply
            }
            guard Date() < deadline else {
                throw Failure("waited", matches.first.map { ["element": record(seen[$0].node, depth: 0)] } ?? ["labels": labels(seen)])
            }
            pause(0.2)
        }
    }

    // MARK: Scrolling

    private static let lists: Set<XCUIElement.ElementType> = [.scrollView, .collectionView, .table, .webView]
    /// What a finger set down on it moves, and not the list around it.
    private static let holds: Set<XCUIElement.ElementType> = [.slider, .pickerWheel, .map, .textView, .handle, .scrollView, .collectionView, .table]
    private static let bars: Set<XCUIElement.ElementType> = [.navigationBar, .tabBar, .toolbar, .keyboard]

    /// Brings an element into view: along the lists it is inside when the screen has it, else by
    /// searching a list a page at a time, to its end and back to its start, since a list holds only
    /// the rows near the screen. With no element named, goes to the end of the list `toward` names.
    private func scroll(_ app: XCUIApplication, _ request: [String: Any]) throws -> [String: Any] {
        let named = names(request) || request["contains"] != nil || request["type"] != nil
        let deadline = Date().addingTimeInterval(request["seconds"] as? Double ?? 60)
        let asked = request["toward"] as? String
        var ways = asked.map { [$0] }
        var drags = 0
        var stuck = 0
        // The element that `inside` names can itself scroll away: the list is known again by its place.
        var known: (type: XCUIElement.ElementType, frame: CGRect)?
        var seen = try look(app)
        var arrivals = 0
        var brought = 0
        var settled = true
        var passed = labels(seen)
        func missed(_ more: [String: Any]) -> Failure {
            var known: Set<String> = []
            return Failure("not-scrolled-to", more.merging(["labels": passed.filter { known.insert($0).inserted }]) { $1 })
        }
        while true {
            if named, let target = find(request, seen) {
                let moved = try reveal(app, target, seen, again: stuck > 0)
                if moved == nil || stuck > 1 {
                    let element = record(seen[target].node, depth: 0)
                    let middle = CGPoint(x: seen[target].frame.midX, y: seen[target].frame.midY)
                    guard moved == nil, view(of: target, seen).contains(middle) else { throw Failure("covered", ["element": element]) }
                    if settled { return ["ok": true, "element": element, "drags": drags] }
                    // iOS can move the list back a moment later, to keep the field that has the keyboard in view.
                    arrivals += 1
                    guard arrivals < 3 else { throw Failure("moves-back", ["element": element]) }
                    settle(app)
                    seen = try look(app)
                    settled = true
                    continue
                }
                settled = false
                drags += 1
                let now = try look(app)
                stuck = find(request, now).map { now[$0].frame == seen[target].frame } ?? false ? stuck + 1 : 0
                seen = now
            } else {
                // The smallest that holds its frame: a list around it can be of the same type.
                let same = known.flatMap { known in
                    seen.indices.filter { seen[$0].node.elementType == known.type && seen[$0].frame.insetBy(dx: -2, dy: -2).contains(known.frame) }
                        .min { seen[$0].frame.width * seen[$0].frame.height < seen[$1].frame.width * seen[$1].frame.height }
                }
                guard let list = try same ?? list(app, request, seen) else { throw Failure("no-list") }
                // A list inside another can stand half under a bar: first it comes into view itself.
                if brought < 3, try reveal(app, list, seen, again: brought > 0) != nil {
                    brought += 1
                    drags += 1
                    known = nil
                    seen = try look(app)
                    continue
                }
                known = (seen[list].node.elementType, seen[list].frame)
                // To the nearer end first, where the scroll bar says which that is, and then to the other.
                if ways == nil {
                    let sideways = sideways(list, seen)
                    let ahead = sideways ? ["right", "left"] : ["below", "above"]
                    ways = (1...50).contains(along(list, seen, vertical: !sideways) ?? 0) ? ahead.reversed() : ahead
                }
                guard let way = ways?.first else {
                    if !named {
                        settle(app)
                        return ["ok": true, "drags": drags]
                    }
                    throw missed(["drags": drags, "ends": true])
                }
                if let now = try page(app, list, way, seen, quick: !named) {
                    seen = now
                    if named { passed += labels(seen) }
                    drags += 1
                    settled = false
                } else if let more = try way == "above" || way == "left" ? nil : grown(app, seen) { seen = more } else { ways?.removeFirst() }
            }
            guard Date() < deadline else { throw missed(["drags": drags, "ends": false, "toward": ways?.first ?? "below"]) }
        }
    }

    /// At its end a list may be loading more: the screen once it holds something else, or nil when nothing came within a second.
    private func grown(_ app: XCUIApplication, _ seen: [Seen]) throws -> [Seen]? {
        let before = Set(labels(seen))
        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline {
            pause(0.2)
            let now = try look(app)
            if now.count > seen.count, !Set(labels(now)).isSubset(of: before) { return now }
        }
        return nil
    }

    /// The list a search scrolls: the one around the element `inside` names, else the largest one
    /// that is in no other.
    private func list(_ app: XCUIApplication, _ request: [String: Any], _ seen: [Seen]) throws -> Int? {
        if let inside = request["inside"] as? String {
            guard let anchor = find(["label": inside], seen) ?? find(["identifier": inside], seen) else { throw Failure("no-inside") }
            return ([anchor] + around(anchor, seen)).first { Self.lists.contains(seen[$0].node.elementType) }
        }
        func area(_ index: Int) -> CGFloat { seen[index].frame.width * seen[index].frame.height }
        let outer = seen.indices.filter { index in
            Self.lists.contains(seen[index].node.elementType)
                && !around(index, seen).contains { Self.lists.contains(seen[$0].node.elementType) }
        }
        // A sheet of half the screen's height leaves the list behind it in the tree, and larger than its own.
        let open = outer.count < 2 ? [] : outer.filter { index in
            let middle = CGPoint(x: seen[index].frame.midX, y: seen[index].frame.midY)
            return !outer.contains { $0 > index && seen[$0].frame.contains(middle) } && reachable(app, seen[index].node, there: true)
        }
        return (open.isEmpty ? outer : open).max { area($0) <= area($1) }
    }

    /// Whether a list moves sideways: its scroll bar says so, or else what it holds reaches out further that way.
    private func sideways(_ list: Int, _ seen: [Seen]) -> Bool {
        if along(list, seen, vertical: true) != nil { return false }
        if along(list, seen, vertical: false) != nil { return true }
        let own = seen[list].frame
        let held = seen.indices.filter { around($0, seen).contains(list) }.reduce(own) { $0.union(seen[$1].frame) }
        return held.width - own.width > held.height - own.height
    }

    /// The part of a list, or of another element, that is in view: inside the screen and the lists around it, and not under a bar.
    private func view(of list: Int, _ seen: [Seen]) -> CGRect {
        var view = seen[0].frame
        for index in [list] + around(list, seen) where Self.lists.contains(seen[index].node.elementType) {
            view = view.intersection(seen[index].frame)
        }
        for bar in seen.indices where Self.bars.contains(seen[bar].node.elementType) {
            guard !around(bar, seen).contains(list), !around(list, seen).contains(bar) else { continue }
            // A bar that floats can report the whole screen as its frame: what stands in it covers the list.
            var frame = seen[bar].frame
            if seen[bar].node.elementType == .keyboard {
                // The bar of suggestions above the keys covers the list too: both stand in one view.
                for index in around(bar, seen) where seen[index].frame.height < seen[0].frame.height / 2 { frame = frame.union(seen[index].frame) }
            }
            let covers = frame.height < seen[0].frame.height / 2 ? [frame]
                : seen.indices.filter { seen[$0].node.children.isEmpty && around($0, seen).contains(bar) }.map { seen[$0].frame.insetBy(dx: -12, dy: -12) }
            for cover in covers where cover.intersects(view) && cover.height < seen[0].frame.height / 2 {
                if cover.midY < view.midY {
                    view = CGRect(x: view.minX, y: cover.maxY, width: view.width, height: max(0, view.maxY - cover.maxY))
                } else {
                    view.size.height = max(0, cover.minY - view.minY)
                }
            }
        }
        return view
    }

    /// One drag towards showing an element the screen's tree has, or nil when it is in view.
    private func reveal(_ app: XCUIApplication, _ target: Int, _ seen: [Seen], again: Bool) throws -> Bool? {
        // From the outermost list inwards: first the inner list comes into view, then the element in it.
        let lists = around(target, seen).filter { Self.lists.contains(seen[$0].node.elementType) }.reversed() as [Int]
        for (position, list) in lists.enumerated() {
            let view = view(of: list, seen)
            let wanted = seen[position + 1 < lists.count ? lists[position + 1] : target].frame
            for vertical in [true, false] {
                let (low, high) = vertical ? (wanted.minY, wanted.maxY) : (wanted.minX, wanted.maxX)
                let (top, bottom) = vertical ? (view.minY, view.maxY) : (view.minX, view.maxX)
                var far: CGFloat = 0
                // iOS takes the first 16 points or so of a drag for itself, so a list does not follow a very short one.
                let margin = min(36, max(8, (bottom - top - high + low) / 2))
                if high - low > bottom - top {
                    let middle = (low + high) / 2
                    if middle < top || middle > bottom { far = middle - (top + bottom) / 2 }
                } else if low < top - 1 { far = low - top - margin } else if high > bottom + 1 { far = high - bottom + margin }
                guard far != 0 else { continue }
                // At the end of its list an element can stay partly under a bar, with its middle free to touch.
                if far > 0, along(list, seen, vertical: vertical) == 100, view.contains(CGPoint(x: wanted.midX, y: wanted.midY)) { continue }
                try drag(app, list, view, vertical: vertical, by: far, seen, again: again)
                return true
            }
        }
        return nil
    }

    /// One page of a search, and the screen after it; nil when the list has no more that way. `quick`
    /// flicks the list on by several pages, for going to its end: rows pass unseen.
    private func page(_ app: XCUIApplication, _ list: Int, _ way: String, _ seen: [Seen], quick: Bool) throws -> [Seen]? {
        let vertical = way == "below" || way == "above"
        let back = way == "above" || way == "left"
        let view = view(of: list, seen)
        var far = (vertical ? view.height : view.width) * 0.85
        if back {
            // At the start of its list a drag closes a sheet or refreshes the list. The scroll bar says
            // how far along the list is; with none, small steps show whether it still moves.
            switch along(list, seen, vertical: vertical) {
            case 0?: return nil
            case nil: far = min(far, 80)
            default: break
            }
        }
        /// Where the list's elements are along the way, by their words.
        func places(_ seen: [Seen]) -> [String: [CGFloat]] {
            let held = seen.indices.filter { around($0, seen).contains(list) }.map { seen[$0] }
            return Dictionary(grouping: held) { "\($0.node.elementType.rawValue) \($0.node.label)" }
                .mapValues { $0.map { vertical ? $0.frame.minY : $0.frame.minX } }
        }
        /// Whether the list moved: most of what both looks hold is elsewhere, or they hold nothing alike.
        /// A clock in it changes its words, and a header that stays in place does not move.
        func moved(_ now: [Seen]) -> Bool {
            let (before, after) = (places(seen), places(now))
            let both = before.keys.filter { after[$0] != nil }
            return both.isEmpty || both.count { before[$0] != after[$0] } * 2 >= both.count
        }
        for again in [false, true] {
            try drag(app, list, view, vertical: vertical, by: back ? -far : far, seen, again: again, quick: quick && far > 80)
            let now = try look(app)
            if moved(now) { return now }
            // Nothing moved: this is the end, as the scroll bar says; or else something took the finger.
            if !back, along(list, seen, vertical: vertical) == 100 { return nil }
        }
        return nil
    }

    /// How far along a list is, in percent, as its scroll bar says: a narrow element right inside it
    /// whose value is a percentage. Nil when it has none.
    private func along(_ list: Int, _ seen: [Seen], vertical: Bool) -> Int? {
        for index in seen.indices where seen[index].parent == list {
            let frame = seen[index].frame
            guard seen[index].node.elementType == .other, vertical ? frame.height > frame.width : frame.width > frame.height,
                  let value = seen[index].node.value.map({ "\($0)" }), value.hasSuffix("%") else { continue }
            return Int(value.dropLast().trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    /// Moves a list's content by `far` points, or by as much as one drag can, with a finger that
    /// starts on nothing that it would move instead. `again`: from another place than before.
    private func drag(_ app: XCUIApplication, _ list: Int, _ view: CGRect, vertical: Bool, by far: CGFloat, _ seen: [Seen], again: Bool,
                      quick: Bool = false) throws {
        // Clear of the screen's edges, where a drag belongs to iOS, and of a bar over the list: a control in it takes a
        // finger that comes down beside it too (20 points above the search field of Settings, iOS 27.3).
        let screen = seen[0].frame.insetBy(dx: 12, dy: 40)
        var area = view.insetBy(dx: min(6, view.width / 4), dy: min(6, view.height / 4)).intersection(screen)
        let whole = seen[list].frame.intersection(seen[0].frame)
        if !area.isNull, view.maxY < whole.maxY - 1 { area.size.height = max(min(area.height, vertical ? 0 : 8), area.height - 44) }
        if again { area = vertical ? area.insetBy(dx: 0, dy: area.height * 0.2) : area.insetBy(dx: area.width * 0.2, dy: 0) }
        guard !area.isNull, (vertical ? area.height : area.width) > 20, (vertical ? area.width : area.height) > 4 else { throw Failure("no-room") }
        let room = vertical ? area.height : area.width
        let step = min(abs(far), room * 0.9) * (far < 0 ? -1 : 1)
        let over = Set(around(list, seen) + [list])
        let taken = seen.indices.filter { index in
            around(index, seen).contains(list) ? Self.holds.contains(seen[index].node.elementType)
                : !over.contains(index) && seen[index].node.children.isEmpty && !seen[index].node.label.isEmpty  // a button that floats over the list
        }.map { seen[$0].frame }
        func free(_ point: CGPoint) -> Bool { !taken.contains { $0.contains(point) } }
        // Along the way the finger goes there is some room to choose where it starts, and across it all of the list's width.
        let slack = room - abs(step)
        var starts: [CGPoint] = []
        for along in [0, 0.25, 0.5, 0.75, 1].map({ $0 * slack }) {
            for across in [0.5, 0.25, 0.75, 0.02, 0.98] {
                starts.append(vertical
                    ? CGPoint(x: area.minX + across * area.width, y: step > 0 ? area.maxY - along : area.minY + along)
                    : CGPoint(x: step > 0 ? area.maxX - along : area.minX + along, y: area.minY + across * area.height))
            }
        }
        let from = starts.first(where: free) ?? starts[0]
        let to = vertical ? CGPoint(x: from.x, y: from.y - step) : CGPoint(x: from.x - step, y: from.y)
        point(app, from.x, from.y).press(forDuration: 0.05, thenDragTo: point(app, to.x, to.y), withVelocity: quick ? 5000 : speed(abs(step)), thenHoldForDuration: 0)
        // No wait here: the call above returns when the list has stopped.
    }

    /// How fast a finger drags so that a list stops with it. Faster than 400 points a second, or in less than
    /// 0.6 seconds, the list slides on: rows pass unseen, and waiting for it to stop takes longer than the slow
    /// drag (iOS 27.3: 535 points at 400 a second 1.8 s, at 1000 a second 816 points in 2.8 s).
    private func speed(_ far: Double) -> XCUIGestureVelocity { XCUIGestureVelocity(min(400, max(20, far / 0.65))) }

    // MARK: Controls

    /// Taps a switch where it takes a tap. A row's middle is its words, where a tap may not flip it:
    /// the switch itself is inside the row's element, or at one end of it. Answers with what it read before
    /// and reads now, nil when it left the screen; nothing when the element is no switch.
    private func flip(_ app: XCUIApplication, _ element: XCUIElement) -> (before: String, now: String?)? {
        guard let row = try? element.snapshot(), [.switch, .toggle].contains(row.elementType) else { return nil }
        let before = row.value.map { "\($0)" } ?? ""
        var inner: CGRect?
        func look(_ node: any XCUIElementSnapshot) {
            for child in node.children {
                if child.elementType == row.elementType, child.frame.width < row.frame.width { inner = child.frame }
                look(child)
            }
        }
        look(row)
        let frame = row.frame
        // At the right end, or where the app's language is written from right to left, at the left one.
        let places = inner.map { [CGPoint(x: $0.midX, y: $0.midY)] }
            ?? (frame.width > 3 * frame.height ? [frame.maxX - 40, frame.minX + 40] : [frame.midX]).map { CGPoint(x: $0, y: frame.midY) }
        var now: String? = before
        for place in places where now == before {
            point(app, place.x, place.y).tap()
            settle(app)
            let deadline = Date().addingTimeInterval(1.5)
            repeat {
                now = (try? element.snapshot()).map { $0.value.map { "\($0)" } ?? "" }
                if now != before { break }
                pause(0.2)
            } while Date() < deadline
        }
        return (before, now)
    }

    /// Sets a switch, a slider or a picker's wheel, and answers with what it then reads.
    private func adjust(_ app: XCUIApplication, _ request: [String: Any]) throws -> [String: Any] {
        let (element, before) = try locate(app, request, enabled: true)
        let to = request["to"] as? String ?? ""
        switch XCUIElement.ElementType(rawValue: UInt(before["type"] as? Int ?? 0)) {
        case .switch, .toggle:
            guard let want = ["on": "1", "off": "0"][to.lowercased()] else { throw Failure("adjust-switch", ["element": before]) }
            if before["value"] as? String != want { _ = flip(app, element) }
        case .slider:
            guard let position = Double(to), (0...1).contains(position) else { throw Failure("adjust-slider", ["element": before]) }
            element.adjust(toNormalizedSliderPosition: position)
        case .pickerWheel:
            element.adjust(toPickerWheelValue: to)
        default:
            throw Failure("not-adjustable", ["element": before])
        }
        settle(app)
        guard let after = try? element.snapshot() else { throw Failure("not-read", ["element": before]) }
        let now = record(after, depth: 0)
        if after.elementType == .switch || after.elementType == .toggle, now["value"] as? String != (to.lowercased() == "on" ? "1" : "0") {
            throw Failure("not-taken", ["element": now])
        }
        return ["ok": true, "element": now, "was": before["value"] ?? ""]
    }

    /// Empties the field that was just tapped: all of its text is selected, and deleted. A simulator just
    /// made has been seen to ignore the first ⌘A, so what the field holds is read, and the rest deleted by key.
    private func clear(_ app: XCUIApplication, _ field: XCUIElement) throws {
        func left() -> String {
            guard let now = try? field.snapshot(), let value = now.value.map({ "\($0)" }), value != now.placeholderValue else { return "" }
            return value
        }
        app.typeKey("a", modifierFlags: .command)
        app.typeKey(.delete, modifierFlags: [])
        settle(app)
        let rest = left()
        if !rest.isEmpty {
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.9)).tap()  // behind the last character
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: min(rest.count, 1000)))
            settle(app)
        }
        guard left().isEmpty else { throw Failure("not-emptied") }
    }

    private func name(of kind: XCUIAccessibilityAuditType) -> String {
        let names: [(XCUIAccessibilityAuditType, String)] = [
            (.contrast, "contrast"), (.elementDetection, "element detection"), (.hitRegion, "touch area"),
            (.sufficientElementDescription, "description"), (.dynamicType, "text size"), (.textClipped, "text clipped"), (.trait, "trait"),
        ]
        return names.first { kind.contains($0.0) }?.1 ?? "audit"
    }

    /// A frame that is not a number cannot be written as JSON, and ends the test.
    private func rounded(_ frame: CGRect) -> [Double] {
        [frame.minX, frame.minY, frame.width, frame.height].map { $0.isFinite && abs($0) < 1e9 ? (Double($0) * 10).rounded() / 10 : 0 }
    }

    private func point(_ app: XCUIApplication, _ x: Double, _ y: Double) -> XCUICoordinate {
        // `elements` prints the screen's coordinates, and an offset starts at the app's own corner.
        let corner = app.frame.origin
        return app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x - corner.x, dy: y - corner.y))
    }

    private func record(_ node: any XCUIElementSnapshot, depth: Int) -> [String: Any] {
        var record: [String: Any] = [
            "depth": depth, "type": Int(node.elementType.rawValue),
            "frame": rounded(node.frame),
        ]
        if !node.label.isEmpty { record["label"] = node.label }
        if !node.identifier.isEmpty { record["identifier"] = node.identifier }
        if let value = node.value.map({ "\($0)" }), !value.isEmpty { record["value"] = value }
        if let placeholder = node.placeholderValue, !placeholder.isEmpty { record["placeholder"] = placeholder }
        if !node.isEnabled { record["disabled"] = true }
        if node.isSelected { record["selected"] = true }
        if node.hasFocus { record["focused"] = true }
        return record
    }

    /// The app's elements, and apart from them the screens that stand over those. Apple's snapshot of an app keeps the screen that
    /// is modal and leaves out every other, also one in front of it: a sheet of half the height over a full-screen cover (iOS 27.3).
    private func tree(_ app: XCUIApplication) throws -> (whole: any XCUIElementSnapshot, over: [any XCUIElementSnapshot]) {
        let whole = try app.snapshot()
        guard front != nil else { return (whole, []) }  // the Home Screen has dozens of windows, and its alerts are modal
        let kept = whole.children.flatMap(\.children)
        let screens = app.windows.children(matching: .any)
        let count = screens.count
        guard let last = kept.last, count > kept.count else { return (whole, []) }
        var over: [any XCUIElementSnapshot] = []
        for index in (0..<count).reversed() {  // the one in front comes last
            guard let screen = try? screens.element(boundBy: index).snapshot() else { continue }
            if alike(screen, last) { return (whole, over.reversed()) }
            over.append(screen)
        }
        return (whole, [])  // the screen changed meanwhile, and which of them is in front is not known
    }

    /// Whether two looks are of the same screen: most of its names are in both.
    private func alike(_ one: any XCUIElementSnapshot, _ other: any XCUIElementSnapshot) -> Bool {
        func names(_ node: any XCUIElementSnapshot) -> Set<String> { Set(flat(node).compactMap { $0["label"] as? String ?? $0["identifier"] as? String }) }
        let (first, second) = (names(one), names(other))
        return one.elementType == other.elementType && one.frame == other.frame
            && first.intersection(second).count * 2 >= max(first.count, second.count)
    }

    private func flat(_ tree: (whole: any XCUIElementSnapshot, over: [any XCUIElementSnapshot])) -> [[String: Any]] {
        flat(tree.whole) + tree.over.flatMap { flat($0, depth: 2) }
    }

    private func flat(_ node: any XCUIElementSnapshot, depth: Int = 0) -> [[String: Any]] {
        [record(node, depth: depth)] + node.children.flatMap { flat($0, depth: depth + 1) }
    }

    /// Waits until the screen has stopped moving: everything is in its place in two looks, or two seconds
    /// have passed. A touch on a screen that is still moving is dropped, and a picture of one is blurred.
    /// A clock that changes its words is at rest. Answers with the last look; nil when the app has left the front.
    @discardableResult
    private func settle(_ app: XCUIApplication) -> [[String: Any]]? {
        let deadline = Date().addingTimeInterval(2)
        var before: [String]?
        var last: [[String: Any]] = []
        repeat {
            pause(0.2)
            guard front.map({ $0.state == .runningForeground }) ?? true, let tree = try? tree(app) else { return nil }
            last = flat(tree)
            let now = last.map { "\($0["type"] ?? "") \($0["frame"] ?? "")" }
            if now == before { return last }
            before = now
        } while Date() < deadline
        return last
    }

    private func pause(_ seconds: TimeInterval) {
        _ = XCTWaiter.wait(for: [XCTestExpectation(description: "pause")], timeout: seconds)
    }
}
