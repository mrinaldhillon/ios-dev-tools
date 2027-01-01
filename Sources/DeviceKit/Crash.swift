import Foundation

extension Host {
    /// What this Mac's crash report says of a simulator's app that ended a moment ago: when, why, and the first place in
    /// code whose source is known. The report is written a second or two after the crash, so a step that ended the app, which
    /// began at `start`, waits for it and takes no older one.
    func crash(of app: String, on device: Device, since start: Date? = nil) -> String? {
        guard !device.isPhone else { return nil }
        for again in 0..<(start == nil ? 1 : 8) {
            if again > 0 { automation.pause(0.5) }
            if let found = newestReport(of: app, on: device, since: start ?? .distantPast) { return found }
        }
        return nil
    }

    private func newestReport(of app: String, on device: Device, since start: Date) -> String? {
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSS Z"
        let files = FileManager.default
        func written(_ path: String) -> Date { (try? files.attributesOfItem(atPath: path))?[.modificationDate] as? Date ?? .distantPast }
        let recent = ((try? files.contentsOfDirectory(atPath: automation.reports)) ?? []).filter { $0.hasSuffix(".ips") }
            .map { (path: automation.reports + "/" + $0, written: written(automation.reports + "/" + $0)) }
            .filter { $0.written.timeIntervalSinceNow > -600 }.sorted { $0.written > $1.written }
        for (path, _) in recent {
            // A line of JSON that says whose report it is, and then the report.
            guard let parts = files.contents(atPath: path)?.split(separator: 10, maxSplits: 1), parts.count == 2,
                  let head = try? JSONSerialization.jsonObject(with: parts[0]) as? [String: Any], head["bundleID"] as? String == app,
                  let body = try? JSONSerialization.jsonObject(with: parts[1]) as? [String: Any],
                  (body["procPath"] as? String)?.contains("/\(device.udid)/") == true,
                  let captured = body["captureTime"] as? String, let time = clock.date(from: captured), time >= start else { continue }
            let exception = body["exception"] as? [String: Any] ?? [:]
            var said = "crashed at \(captured.split(separator: " ")[1].prefix(8)): \(exception["type"] as? String ?? "no reason given")" + ((exception["signal"] as? String).map { " (\($0))" } ?? "")
            if let words = (body["exceptionReason"] as? [String: Any])?["composed_message"] as? String { said += ", \(words.prefix(300))" }
            let thread = (body["faultingThread"] as? Int).flatMap { at in
                (body["threads"] as? [[String: Any]]).flatMap { $0.indices.contains(at) ? $0[at]["frames"] as? [[String: Any]] : nil }
            }
            let frames = (body["lastExceptionBacktrace"] as? [[String: Any]] ?? []) + (thread ?? [])
            if let place = frames.first(where: { $0["sourceFile"] != nil }), let file = place["sourceFile"] as? String {
                said += " at \(file):\(place["sourceLine"] as? Int ?? 0), in \(place["symbol"] as? String ?? "code without a name")"
            }
            return said + ". Report: \(path)"
        }
        return nil
    }
}
