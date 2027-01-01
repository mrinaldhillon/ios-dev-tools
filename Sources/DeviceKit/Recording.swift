import Foundation
import ToolKit

/// What a recording keeps of a tool's call.
enum Kept {
    /// A call that only looks is no step. Nor is one whose answer can be a secret.
    case nothing
    /// What was asked and answered: the device has no screen to look at after it.
    case answer
    /// And the screen after it: its picture and its elements.
    case screen
}

/// A record of what was done on a device, for someone who was not there: a page with every step in order, and the
/// screen after each. The program writes it, not the caller, so a step that was refused is in it too.
extension Host {
    private struct Recording {
        var folder: String
        var steps = 0
        var refused = 0
        var begun = Date()
        /// The apps its steps were about.
        var apps: [String] = []
        var name: String { URL(filePath: folder).lastPathComponent }
        var page: String { folder + "/steps.md" }
    }

    func recordSteps(_ input: Input) throws -> ToolAnswer {
        if try input.flag("stop", says: "true ends the recording") ?? false {
            guard !input.has("folder") else { throw Refusal("stop goes without a folder") }
            let device = try one(input)
            // After a step that is being written, which would write the recording anew.
            return try alone(on: device, "recording-lock") {
                guard let recording = recording(on: device) else { throw Refusal("no steps are being recorded on \(device.name)") }
                let logged = recording.apps.isEmpty ? "" : device.isPhone ? ". A phone's log was not searched for errors"
                    : device.state != "booted" ? ". The log was not searched for errors: \(device.name) is not booted" : errors(of: recording, on: device)
                try? FileManager.default.removeItem(atPath: file(device, "recording"))
                return .text("\(recording.steps) step\(recording.steps == 1 ? "" : "s"), \(recording.refused) of them refused\(logged): \(recording.page)")
            }
        }
        let device = try ready(input)
        try allowed(device, to: "record the screen")
        guard let folder = input.string("folder"), folder.hasPrefix("/") else {
            throw Refusal("folder: an absolute path on this Mac, of a new or an empty folder")
        }
        return try alone(on: device, "recording-lock") { try begin(on: device, in: URL(filePath: folder).standardizedFileURL.path(percentEncoded: false)) }
    }

    /// Adds what the apps' own code logged as an error meanwhile to the page: a step can look right while something failed.
    private func errors(of recording: Recording, on device: Device) -> String {
        var said = ""
        for app in recording.apps {
            let lines: [String]
            do { lines = try errors(of: app, on: device, since: recording.begun) } catch {
                let why = "what \(app) logged could not be read, so errors in it are not known"
                said += ", and \(why)"
                note("\n## \(why)\n\n````\n\(String("\(error)".prefix(600)).replacing("````", with: "~~~~"))\n````\n", in: recording)
                continue
            }
            guard !lines.isEmpty else { continue }
            let count = "\(lines.count) error\(lines.count == 1 ? " or fault" : "s and faults") logged by the code of \(app)"
            said += ", and \(count)"
            note("\n## \(count)\(lines.count > 50 ? ", the last 50" : "")\n\n````\n\(lines.suffix(50).joined(separator: "\n").replacing("````", with: "~~~~"))\n````\n", in: recording)
        }
        return said
    }

    private func note(_ text: String, in recording: Recording) {
        guard let page = FileHandle(forWritingAtPath: recording.page) else { return }
        defer { try? page.close() }
        _ = try? page.seekToEnd()
        try? page.write(contentsOf: Data(text.utf8))
    }

    private func begin(on device: Device, in folder: String) throws -> ToolAnswer {
        let folder = folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        if let open = recording(on: device) {
            throw Refusal("the steps on \(device.name) are being recorded in \(open.folder) already: stop that first, with stop: true")
        }
        let files = FileManager.default
        let isNew = !files.fileExists(atPath: folder)
        guard isNew || (try? files.contentsOfDirectory(atPath: folder))?.isEmpty == true else {
            throw Refusal("folder: \(folder) holds files already: name a new or an empty one")
        }
        do {
            try files.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { throw Refusal("folder: \(folder) cannot be made") }
        let recording = Recording(folder: folder)
        do {
            // A device whose screen cannot be read is refused here, and not at the first step.
            let screen = try lookedAt(device, recording, as: "00-start", begins: true)
            try put(Data("""
                # Steps on \(device.isPhone ? "a phone" : device.name)

                \(device.model), iOS \(device.os), \(device.kind.rawValue). Begun \(now()).

                ## Before the first step

                \(unnamed(screen, device))

                """.utf8), at: recording.page)
            try save(recording, on: device)
        } catch {
            for name in ["00-start.png", "00-start.txt", "steps.md"] { try? files.removeItem(atPath: folder + "/" + name) }
            if isNew { try? files.removeItem(atPath: folder) }
            throw error
        }
        return .text("recording the steps on \(device.name) in \(folder), until record_steps with stop: true. Every step is kept with its answer, "
            + "a picture and the screen's elements, a refused one too")
    }

    /// Calls a tool, and adds the call to the recording of its device when there is one. What the tool did stands,
    /// whether or not it could be recorded.
    func recorded(_ tool: String, _ input: Input, _ kept: Kept, _ call: (Input) throws -> ToolAnswer) throws -> ToolAnswer {
        guard kept != .nothing, isAnythingRecorded, let device = (try? ready(input)) ?? (try? one(input)), recording(on: device) != nil
        else { return try call(input) }  // no device of that name, which the tool refuses itself
        let begun = Date()
        let outcome = Result { try call(input) }
        let took = Date().timeIntervalSince(begun)
        let note = (try? alone(on: device, "recording-lock") { keep(tool, input, kept, outcome, took, on: device) }) ?? "not recorded"
        switch outcome {
        case .success(.text(let text)): return .text(text + "\n" + note)
        case .success(let other): return other
        case .failure(let error): throw Refusal("\(error)\n\(note)")
        }
    }

    private func keep(_ tool: String, _ input: Input, _ kept: Kept, _ outcome: Result<ToolAnswer, any Error>, _ took: TimeInterval,
                      on device: Device) -> String {
        guard var recording = recording(on: device) else { return "not recorded: the recording has ended" }
        guard let page = FileHandle(forWritingAtPath: recording.page) else {
            try? FileManager.default.removeItem(atPath: file(device, "recording"))
            return "not recorded: \(recording.folder) is not there any more, and the recording has ended"
        }
        defer { try? page.close() }
        recording.steps += 1
        if let app = input.string("bundleId"), app != Self.springboard, !recording.apps.contains(app) { recording.apps.append(app) }
        let (said, started): (String, String?)
        switch outcome {
        case .success(.text(let text)): (said, started) = (text, tool == "launch" ? input.string("bundleId") : nil)
        case .success: (said, started) = ("done", nil)
        case .failure(let error):
            (said, started) = ("\(error)", nil)
            recording.refused += 1
        }
        let number = String(format: "%02d", recording.steps)
        var screen = ""
        // A call to a device that is shut down or out of reach is refused, and the runner's start would boot it. A phone
        // can have been taken out of the user's setting since the recording began.
        if kept == .screen, (try? ready(Input(["device": device.udid]))) != nil, (try? allowed(device, to: "record the screen")) != nil {
            do { screen = try lookedAt(device, recording, as: "\(number)-\(tool)", awaiting: started) } catch { screen = "No picture: \(error)" }
        }
        let block = unnamed("\(asked(input))\n\(said)", device)
        // Longer than any the block holds, so that nothing an app prints can end it.
        let fence = String(repeating: "`", count: max(4, 1 + (block.matches(of: /`+/).map(\.output.count).max() ?? 0)))
        let isLast = tool == "delete" && (try? outcome.get()) != nil
        do {
            try page.seekToEnd()
            try page.write(contentsOf: Data("""

                ## \(recording.steps) · \(tool)\({ if case .failure = outcome { ", refused" } else { "" } }())

                \(fence)
                \(block)
                \(fence)

                \(now()), \(String(format: "%.1f", took)) seconds

                \(unnamed(screen, device))

                """.utf8))
            if isLast { try? FileManager.default.removeItem(atPath: file(device, "recording")) } else { try save(recording, on: device) }
        } catch { return "not recorded: \(recording.folder) cannot be written" }
        return "record_steps: step \(recording.steps) in \(recording.name)" + (isLast ? ", and the last: the recording has ended" : "")
    }

    /// The screen's picture and its elements, each in a file, and the lines that show them in the page.
    /// An app that was just started is waited for. Elements that cannot be read leave the picture, unless they must be.
    private func lookedAt(_ device: Device, _ recording: Recording, as name: String, awaiting app: String? = nil,
                          begins: Bool = false) throws -> String {
        var lists: [String] = []
        do {
            // A look starts no runner once the recording has begun: the caller may have stopped it, and one whose last call
            // a debugger cut short is still at that call, and would be taken for dead.
            if !begins {
                guard let known = saved(device), isRunner(known.pid) else { throw Refusal("the screen runner is not on") }
                guard (try? alone(on: device) { try send(known, ["command": "ping"], timeout: 2) }) != nil
                else { throw Refusal("the screen runner is still at an earlier call") }
            }
            // The screen is read where it is now: a step can lead to another app, and an alert of iOS's own stands over it.
            let front = try ask(device, Self.springboard, ["command": "front"].merging(app.map { ["awaiting": $0] } ?? [:]) { $1 })
            var shown = front["apps"] as? [String] ?? []
            if shown.isEmpty || Input.flag(front["alert"]) == true { shown.append(Self.springboard) }
            for app in shown {
                do { lists.append(try elements(Input(["device": device.udid, "bundleId": app, "limit": 1000]), atRest: true)) } catch {
                    lists.append("not read: \(error)")
                }
            }
        } catch {
            if begins { throw error }
            lists.append("not read: \(error)")
        }
        try picture(of: device, to: "\(recording.folder)/\(name).png")
        try put(Data((unnamed(lists.joined(separator: "\n\n"), device) + "\n").utf8), at: "\(recording.folder)/\(name).txt")
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: "\(recording.folder)/\(name).png")
        return "[Its elements](\(name).txt)\n\n![](\(name).png)"
    }

    /// A recording is made to be shown, and a phone is often named after a person: its model stands in the name's place.
    private func unnamed(_ text: String, _ device: Device) -> String {
        device.isPhone ? text.replacingOccurrences(of: device.name, with: device.model).replacingOccurrences(of: device.udid, with: device.model) : text
    }

    /// A file for the user alone, also in a folder that others can open.
    private func put(_ data: Data, at path: String) throws {
        guard FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600])
        else { throw Refusal("cannot write \(path)") }
    }

    /// What a call asked, without what can be a secret: a text that was typed, and the values of variables. A value of
    /// the wrong kind, which the tool refuses, can be one too.
    private func asked(_ input: Input) -> String {
        var values = input.values.filter { $0.key != "device" }
        if let text = values["text"] { values["text"] = (text as? String).map { "\($0.count) character\($0.count == 1 ? "" : "s")" } ?? "not shown" }
        if let variables = values["environment"] { values["environment"] = (variables as? [String: Any])?.keys.sorted() ?? "not shown" }
        // A number that is none, which the command line can pass, has no form in JSON.
        guard JSONSerialization.isValidJSONObject(values),
              let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return values.keys.sorted().joined(separator: ", ") }
        return String(decoding: data, as: UTF8.self)
    }

    private func now() -> String { Date().formatted(.iso8601.year().month().day().dateTimeSeparator(.space).time(includingFractionalSeconds: false)) + " UTC" }

    private func recording(on device: Device) -> Recording? {
        guard let data = FileManager.default.contents(atPath: file(device, "recording")),
              let kept = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let folder = kept["folder"] as? String
        else { return nil }
        return Recording(folder: folder, steps: kept["steps"] as? Int ?? 0, refused: kept["refused"] as? Int ?? 0,
                         begun: (kept["begun"] as? Double).map(Date.init(timeIntervalSince1970:)) ?? Date(), apps: kept["apps"] as? [String] ?? [])
    }

    private func save(_ recording: Recording, on device: Device) throws {
        let kept: [String: Any] = ["folder": recording.folder, "steps": recording.steps, "refused": recording.refused,
                                   "begun": recording.begun.timeIntervalSince1970, "apps": recording.apps]
        guard FileManager.default.createFile(atPath: file(device, "recording"), contents: try JSONSerialization.data(withJSONObject: kept),
                                             attributes: [.posixPermissions: 0o600])
        else { throw Refusal("cannot write in \(sessions)") }
    }

    /// Whether any device is recorded: asked first, since finding a call's device takes a moment.
    private var isAnythingRecorded: Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: sessions))?.contains { $0.hasSuffix(".recording") } == true
    }
}
