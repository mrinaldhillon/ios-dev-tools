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
        var name: String { URL(filePath: folder).lastPathComponent }
        var page: String { folder + "/steps.md" }
    }

    func recordSteps(_ input: Input) throws -> ToolAnswer {
        let stop = try input.flag("stop", says: "true, with no folder: the recording ends") ?? false
        if stop, !input.has("folder") {
            let device = try one(input)
            guard let recording = recording(on: device) else { throw Refusal("no steps are being recorded on \(device.name)") }
            try? FileManager.default.removeItem(atPath: file(device, "recording"))
            return .text("\(recording.steps) step\(recording.steps == 1 ? "" : "s"), \(recording.refused) of them refused: \(recording.page)")
        }
        let device = try ready(input)
        try allowed(device, to: "record the screen")
        guard !stop, let folder = input.string("folder"), folder.hasPrefix("/"), !folder.hasSuffix("/") else {
            throw Refusal("folder: an absolute path on this Mac, of a new or an empty folder")
        }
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
            let screen = try lookedAt(device, recording, as: "00-start", mustList: true)
            try Data("""
                # Steps on \(device.name)

                \(device.model), iOS \(device.os), \(device.kind.rawValue). Begun \(now()).

                ## Before the first step

                \(screen)

                """.utf8).write(to: URL(filePath: recording.page))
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
        else { return try call(input) }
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
        if kept == .screen {
            do { screen = try lookedAt(device, recording, as: "\(number)-\(tool)", awaiting: started) } catch { screen = "No picture: \(error)" }
        }
        do {
            try page.seekToEnd()
            try page.write(contentsOf: Data("""

                ## \(recording.steps) · \(tool)\({ if case .failure = outcome { ", refused" } else { "" } }())

                ````
                \(asked(input))
                \(said)
                ````

                \(now()), \(String(format: "%.1f", took)) seconds

                \(screen)

                """.utf8))
            try save(recording, on: device)
        } catch { return "not recorded: \(recording.folder) cannot be written" }
        return "record_steps: step \(recording.steps) in \(recording.name)"
    }

    /// The screen's picture and its elements, each in a file, and the lines that show them in the page.
    /// An app that was just started is waited for. Elements that cannot be read leave the picture, unless they must be.
    private func lookedAt(_ device: Device, _ recording: Recording, as name: String, awaiting app: String? = nil,
                          mustList: Bool = false) throws -> String {
        var lists: [String] = []
        do {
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
            if mustList { throw error }
            lists.append("not read: \(error)")
        }
        try picture(of: device, to: "\(recording.folder)/\(name).png")
        try Data((lists.joined(separator: "\n\n") + "\n").utf8).write(to: URL(filePath: "\(recording.folder)/\(name).txt"))
        return "[Its elements](\(name).txt)\n\n![](\(name).png)"
    }

    /// What a call asked, without what can be a secret: a text that was typed, and the values of variables.
    private func asked(_ input: Input) -> String {
        var values = input.values.filter { $0.key != "device" }
        if let text = values["text"] as? String { values["text"] = "\(text.count) character\(text.count == 1 ? "" : "s")" }
        if let variables = values["environment"] as? [String: Any] { values["environment"] = variables.keys.sorted() }
        let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data ?? Data(), as: UTF8.self)
    }

    private func now() -> String { Date().formatted(.iso8601.year().month().day().dateTimeSeparator(.space).time(includingFractionalSeconds: false)) + " UTC" }

    private func recording(on device: Device) -> Recording? {
        guard let data = FileManager.default.contents(atPath: file(device, "recording")),
              let kept = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let folder = kept["folder"] as? String
        else { return nil }
        return Recording(folder: folder, steps: kept["steps"] as? Int ?? 0, refused: kept["refused"] as? Int ?? 0)
    }

    private func save(_ recording: Recording, on device: Device) throws {
        let kept: [String: Any] = ["folder": recording.folder, "steps": recording.steps, "refused": recording.refused]
        guard FileManager.default.createFile(atPath: file(device, "recording"), contents: try JSONSerialization.data(withJSONObject: kept),
                                             attributes: [.posixPermissions: 0o600])
        else { throw Refusal("cannot write in \(sessions)") }
    }

    /// Whether any device is recorded: asked first, since finding a call's device takes a moment.
    private var isAnythingRecorded: Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: sessions))?.contains { $0.hasSuffix(".recording") } == true
    }
}
