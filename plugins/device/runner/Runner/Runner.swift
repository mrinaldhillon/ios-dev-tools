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
            let client = accept(listener, nil, nil)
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
            return failure.reply
        } catch {
            return ["ok": false, "error": "failed", "said": String("\(error)".prefix(300))]
        }
        if let said = reported() { reply = ["ok": false, "error": "failed", "said": said] }
        return reply
    }

    private func reported() -> String? {
        guard let first = issues.withLock({ $0 }).first else { return nil }
        return String((first.split(separator: "\n").first.map(String.init) ?? first).prefix(300))
    }

    private func perform(_ request: [String: Any]) throws -> [String: Any] {
        let command = request["command"] as? String ?? ""
        if command == "ping" { return ["ok": true] }
        if command == "press" { return try press(request["button"] as? String ?? "") }

        let bundle = request["app"] as? String ?? "com.apple.springboard"
        let app = XCUIApplication(bundleIdentifier: bundle)
        if bundle != "com.apple.springboard" { last = bundle }
        // The Home Screen is always there. Another app must be in front: it is never started from here.
        if bundle != "com.apple.springboard", !app.wait(for: .runningForeground, timeout: 3) {
            throw Failure("not-front", ["state": app.state.rawValue])
        }
        switch command {
        case "elements":
            let tree: any XCUIElementSnapshot
            do { tree = try app.snapshot() } catch { throw Failure("failed", ["said": String("\(error)".prefix(300))]) }
            return ["ok": true, "elements": flat(tree)]
        case "tap":
            let hold = request["hold"] as? Double ?? 0
            let twice = request["double"] as? Bool ?? false
            if let x = request["x"] as? Double, let y = request["y"] as? Double {
                let point = point(app, x, y)
                if hold > 0 { point.press(forDuration: hold) } else if twice { point.doubleTap() } else { point.tap() }
                settle(app)
                return ["ok": true]
            }
            let (element, record) = try locate(app, request)
            if hold > 0 { element.press(forDuration: hold) } else if twice { element.doubleTap() } else { element.tap() }
            settle(app)
            return ["ok": true, "element": record]
        case "type":
            var reply: [String: Any] = ["ok": true]
            if names(request) {
                let (element, record) = try locate(app, request)
                element.tap()
                settle(app)
                reply["element"] = record
            }
            app.typeText(request["text"] as? String ?? "")
            settle(app)
            return reply
        case "swipe":
            if let from = request["from"] as? [Double], let to = request["to"] as? [Double], from.count == 2, to.count == 2 {
                // Faster than this a list slides on past where the finger stopped.
                point(app, from[0], from[1]).press(forDuration: 0.05, thenDragTo: point(app, to[0], to[1]),
                                                   withVelocity: 400, thenHoldForDuration: request["hold"] as? Double ?? 0)
                settle(app)
                return ["ok": true]
            }
            var reply: [String: Any] = ["ok": true]
            var target: XCUIElement = app
            if names(request) {
                let (element, record) = try locate(app, request)
                target = element
                reply["element"] = record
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
        XCUIDevice.shared.press(button)
        pause(0.5)
        // After Home an app goes on saying that it is in front for a second or so, and a touch meant
        // for it would land on the Home Screen: the answer waits until the app says otherwise.
        if button == .home {
            let app = last.map { XCUIApplication(bundleIdentifier: $0) }
            if let app, app.state == .runningForeground {
                let deadline = Date().addingTimeInterval(4)
                while app.state == .runningForeground, Date() < deadline { pause(0.1) }
                if app.state == .runningForeground { throw Failure("still-front", ["app": last ?? ""]) }
            } else {
                pause(1)  // an app no command here was about: there is no state to watch
            }
        }
        return ["ok": true]
    }

    /// The one element a request names: by label, identifier or both, of a type or of any, and the
    /// `index`th when several match. It must be there within `wait` seconds and able to take a touch.
    private func names(_ request: [String: Any]) -> Bool {
        ["label", "identifier", "labelStarts", "identifierStarts"].contains { request[$0] != nil }
    }

    private func locate(_ app: XCUIApplication, _ request: [String: Any]) throws -> (XCUIElement, [String: Any]) {
        var wanted: [NSPredicate] = []
        if let label = request["label"] as? String { wanted.append(NSPredicate(format: "label == %@", label)) }
        if let identifier = request["identifier"] as? String { wanted.append(NSPredicate(format: "identifier == %@", identifier)) }
        // A long name is printed cut: the Mac then sends its start.
        if let label = request["labelStarts"] as? String { wanted.append(NSPredicate(format: "label BEGINSWITH %@", label)) }
        if let identifier = request["identifierStarts"] as? String { wanted.append(NSPredicate(format: "identifier BEGINSWITH %@", identifier)) }
        let type = XCUIElement.ElementType(rawValue: UInt(request["type"] as? Int ?? 0)) ?? .any
        let query = app.descendants(matching: type).matching(NSCompoundPredicate(andPredicateWithSubpredicates: wanted))
        let deadline = Date().addingTimeInterval(request["wait"] as? Double ?? 3)
        let index = request["index"] as? Int
        var count = query.count
        while count < index ?? 1, Date() < deadline {
            pause(0.2)
            count = query.count
        }
        guard count > 0 else { throw Failure("no-match") }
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
        // An element that is sliding in cannot take a touch yet.
        var hittable = element.isHittable
        while !hittable, Date() < deadline {
            pause(0.2)
            hittable = element.isHittable
        }
        guard hittable else { throw Failure("covered", ["element": record(snapshot, depth: 0)]) }
        snapshot = (try? element.snapshot()) ?? snapshot
        return (element, record(snapshot, depth: 0))
    }

    private func point(_ app: XCUIApplication, _ x: Double, _ y: Double) -> XCUICoordinate {
        // `elements` prints the screen's coordinates, and an offset starts at the app's own corner.
        let corner = app.frame.origin
        return app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x - corner.x, dy: y - corner.y))
    }

    private func record(_ node: any XCUIElementSnapshot, depth: Int) -> [String: Any] {
        var record: [String: Any] = [
            "depth": depth, "type": Int(node.elementType.rawValue),
            // A frame that is not a number cannot be written as JSON, and ends the test.
            "frame": [node.frame.minX, node.frame.minY, node.frame.width, node.frame.height].map {
                $0.isFinite && abs($0) < 1e9 ? ($0 * 10).rounded() / 10 : 0
            },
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

    private func flat(_ node: any XCUIElementSnapshot, depth: Int = 0) -> [[String: Any]] {
        [record(node, depth: depth)] + node.children.flatMap { flat($0, depth: depth + 1) }
    }

    /// Waits until the screen has stopped moving: two looks alike, or two seconds. A touch on a
    /// screen that is still moving is dropped, and a picture of one is blurred.
    private func settle(_ app: XCUIApplication) {
        let deadline = Date().addingTimeInterval(2)
        var before: [String]?
        repeat {
            pause(0.2)
            guard let tree = try? app.snapshot() else { return }
            let now = flat(tree).map { "\($0["type"] ?? "") \($0["label"] ?? "") \($0["frame"] ?? "")" }
            if now == before { return }
            before = now
        } while Date() < deadline
    }

    private func pause(_ seconds: TimeInterval) {
        _ = XCTWaiter.wait(for: [XCTestExpectation(description: "pause")], timeout: seconds)
    }
}
