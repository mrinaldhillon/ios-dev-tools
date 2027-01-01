import Foundation
import ToolKit

/// What a device holds and is sent, beside its apps and its settings: notifications, photos, the
/// pasteboard, a face or a finger, and an app's own files.
extension Host {
    func sendPush(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        try simulatorOnly(device, "a phone takes notifications from Apple's push service alone")
        let bundle = try bundle(input)
        var payload = input.values["payload"] as? [String: Any]
        if input.has("payload"), payload?["aps"] as? [String: Any] == nil {
            throw Refusal("payload: the whole notification as a JSON object, with its aps object")
        }
        let words = ["title", "body"].filter { input.has($0) }
        for name in words where (input.string(name) ?? "").isEmpty { throw Refusal("\(name): text") }
        guard (payload == nil) != words.isEmpty else { throw Refusal("what to send: title, body or both; or payload, by itself") }
        if payload == nil {
            payload = ["aps": ["alert": Dictionary(uniqueKeysWithValues: words.map { ($0, input.string($0)!) }), "sound": "default"] as [String: Any]]
        }
        let scratch = try ScratchDirectory()
        defer { scratch.remove() }
        let file = scratch.url.appendingPathComponent("push.json")
        let bytes = try JSONSerialization.data(withJSONObject: payload!)
        guard bytes.count <= 4096 else { throw Refusal("the notification is \(bytes.count) bytes as JSON, and Apple takes 4096") }
        try bytes.write(to: file)
        try simctl(["push", device.udid, bundle, file.path])
        return .text("sent to \(bundle) on \(device.name). It shows only where the app has asked to send notifications and was allowed to")
    }

    func addMedia(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        try simulatorOnly(device, "Apple has no command that adds to a phone's photos or contacts")
        guard let files = input.strings("files"), !files.isEmpty, files.count <= 100 else {
            throw Refusal("files: the absolute paths of up to 100 pictures, videos or .vcf contacts on this Mac")
        }
        for file in files { _ = try localFile(file, "files") }
        try simctl(["addmedia", device.udid] + files, timeout: 300)
        return .text("added \(files.count) file\(files.count == 1 ? "" : "s") to \(device.name)")
    }

    func pasteboard(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        // With Device Hub open, Xcode 27.3 keeps a simulator's pasteboard and this Mac's alike: reading it shows what
        // the user last copied, which can be a password, and setting it replaces that.
        guard pasteboard else {
            throw Refusal("not allowed: a simulator can share this Mac's pasteboard, so this could read or replace what its user copied. The user "
                + "allows it with the plugin's `pasteboard` setting (or IOS_DEVICE_PASTEBOARD=1). Without it: `type` enters text, and "
                + "what an app copies shows when it is pasted into a field")
        }
        try allowed(device, to: "read or change the pasteboard")
        guard input.has("text") else {
            let done = try run([Self.xcrun, "devicectl", "--quiet", "device", "pasteboard", "paste", "--device", device.udid], 60)
            guard done.status == 0 else {
                let said = done.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw Refusal("the pasteboard of \(device.name) gave no text: \(said.isEmpty ? "exit \(done.status)" : said)")
            }
            let most = 20_000
            return .text(done.text.isEmpty ? "the pasteboard of \(device.name) holds no text"
                : done.text.count <= most ? done.text : "\(done.text.prefix(most))\n(the first \(most) of \(done.text.count) characters)")
        }
        guard let text = input.string("text"), !text.isEmpty, text.utf8.count <= 100_000 else { throw Refusal("text: up to 100000 bytes") }
        let scratch = try ScratchDirectory()
        defer { scratch.remove() }
        let file = scratch.url.appendingPathComponent("text")
        try Data(text.utf8).write(to: file)
        _ = try devicectl(["device", "pasteboard", "copy"], ["--device", device.udid, "--file", file.path])
        return .text("the pasteboard of \(device.name) holds \(text.count) character\(text.count == 1 ? "" : "s") now")
    }

    func biometrics(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        try simulatorOnly(device, "a phone's Face ID and Touch ID take its owner's own face or finger")
        func read() throws -> (enrolled: Bool, words: String) {
            let kinds = try devicectl(["device", "settings", "biometrics"], ["--device", device.udid])["biometrics"] as? [[String: Any]] ?? []
            guard !kinds.isEmpty else { throw Refusal("\(device.name) has neither Face ID nor Touch ID") }
            return (kinds.contains { Input.flag($0["enabled"]) == true },
                    kinds.map { "\($0["type"] as? String ?? "?"): \(Input.flag($0["enabled"]) == true ? "enrolled" : "not enrolled")" }.joined(separator: ", "))
        }
        let answer = input.string("answer")
        if input.has("answer"), !["match", "fail"].contains(answer ?? "") { throw Refusal("answer: match or fail") }
        if let enrolled = try input.flag("enrolled", says: "true for a device with a face or a finger set up, false for one without") {
            _ = try devicectl(["device", "settings", "biometrics"], ["--device", device.udid, enrolled ? "--enable" : "--disable"])
        }
        let now = try read()
        guard let answer else { return .text(now.words) }
        guard now.enrolled else { throw Refusal("\(now.words): an app does not ask for it. Pass enrolled: true first, and then let the app ask") }
        _ = try devicectl(["device", "simulate", "biometrics"], ["--device", device.udid, answer == "match" ? "--success" : "--failure"])
        return .text("\(now.words); sent a " + (answer == "match" ? "match" : "failed match. iOS may now show an alert of its own: "
            + "read and tap it with the bundleId com.apple.LocalAuthenticationUIService"))
    }

    // MARK: An app's files

    func appFiles(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        let bundle = try bundle(input)
        try allowed(device, to: "read or change an app's files")
        let path = try inFolder(input)
        switch (input.has("copyTo"), input.has("copyFrom")) {
        case (true, true): throw Refusal("copyTo or copyFrom, not both")
        case (true, false):
            guard !path.isEmpty else { throw Refusal("path: the app's file or folder to copy to this Mac") }
            guard let to = input.string("copyTo"), to.hasPrefix("/"), !to.hasSuffix("/") else { throw Refusal("copyTo: an absolute path on this Mac, with the file's new name") }
            guard !FileManager.default.fileExists(atPath: to) else { throw Refusal("copyTo: \(to) is there already, and is not replaced") }
            if device.isPhone {
                _ = try devicectl(["device", "copy", "from"], container(device, bundle) + ["--source", path, "--destination", to], timeout: 600)
            } else {
                try FileManager.default.copyItem(atPath: try inside(try folder(device, bundle), path, mustExist: true), toPath: to)
            }
            return .text("copied \(path) to \(to)")
        case (false, true):
            guard !path.isEmpty else { throw Refusal("path: where in the app's folder to put the file, with its name") }
            guard let named = input.string("copyFrom") else { throw Refusal("copyFrom: the absolute path of a file on this Mac") }
            // The file a link leads to: a link in the app's folder would let the app write into the Mac's own file.
            let from = try real(try localFile(named, "copyFrom"))
            if device.isPhone {
                _ = try devicectl(["device", "copy", "to"], container(device, bundle) + ["--source", from, "--destination", path], timeout: 600)
            } else {
                let to = try inside(try folder(device, bundle), path, mustExist: false)
                var isFolder: ObjCBool = false
                if FileManager.default.fileExists(atPath: to, isDirectory: &isFolder) {
                    guard !isFolder.boolValue else { throw Refusal("path: \(path) is a folder: add the file's name") }
                }
                // Put in place in one step: what was there stays when the copy fails.
                let new = to + ".\(UUID().uuidString)"
                try FileManager.default.copyItem(atPath: from, toPath: new)
                guard rename(new, to) == 0 else {
                    let why = String(cString: strerror(errno))
                    try? FileManager.default.removeItem(atPath: new)
                    throw Refusal("path: \(path) could not be written: \(why)")
                }
            }
            return .text("copied \(named) to \(path) of \(bundle). An app that is running may not notice: launch it again")
        case (false, false):
            let found = device.isPhone ? try listOnPhone(device, bundle, path) : try list(try folder(device, bundle), path)
            guard !found.isEmpty else { return .text("no file is in \(path.isEmpty ? "the folder" : path) of \(bundle)") }
            let head = "\(found.count) file\(found.count == 1 ? "" : "s") in \(path.isEmpty ? "the folder" : path) of \(bundle)"
                + (found.count > 200 ? ", the first 200; narrow with path" : "")
            return .text(([head] + found.sorted { $0.path < $1.path }.prefix(200).map { "\($0.path) · \($0.size) byte\($0.size == 1 ? "" : "s")" }).joined(separator: "\n"))
        }
    }

    /// The path a call names in the app's folder, "" for all of it. It leads nowhere else.
    private func inFolder(_ input: Input) throws -> String {
        guard input.has("path") else { return "" }
        guard let path = input.string("path"), !path.hasPrefix("/"), !path.hasPrefix("-"), path.count <= 1000,
              !path.split(separator: "/").contains("..")
        else { throw Refusal("path: in the app's own folder, such as Documents/store.sqlite") }
        return path.split(separator: "/").joined(separator: "/")
    }

    private func localFile(_ path: String, _ name: String) throws -> String {
        var isFolder: ObjCBool = false
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), !isFolder.boolValue else {
            throw Refusal("\(name): no file is at \(jsonText(path)) (an absolute path on this Mac)")
        }
        return path
    }

    private func container(_ device: Device, _ bundle: String) -> [String] {
        ["--device", device.udid, "--domain-type", "appDataContainer", "--domain-identifier", bundle]
    }

    /// Where this Mac keeps the data of a simulator's app.
    private func folder(_ device: Device, _ bundle: String) throws -> String {
        let folder = try simctl(["get_app_container", device.udid, bundle, "data"])
        guard folder.hasPrefix("/"), FileManager.default.fileExists(atPath: folder) else {
            throw Refusal("\(bundle) has no folder on \(device.name): is it installed, and was it started once?")
        }
        return try real(folder)
    }

    /// A path with every link in it followed.
    private func real(_ path: String) throws -> String {
        guard let found = realpath(path, nil) else { throw Refusal("path: no file is at \(path)") }
        defer { free(found) }
        return String(cString: found)
    }

    /// The place of `path` on this Mac. A link the app made can lead out of its folder: it is not followed there.
    private func inside(_ folder: String, _ path: String, mustExist: Bool) throws -> String {
        let place = folder + "/" + path
        let there = mustExist ? place : (place as NSString).deletingLastPathComponent
        guard FileManager.default.fileExists(atPath: there) else {
            throw Refusal(mustExist ? "path: no file \(path) is in the app's folder (with no path, its files are listed)"
                : "path: the app's folder has no folder \((path as NSString).deletingLastPathComponent)")
        }
        let real = try real(there)
        guard real == folder || real.hasPrefix(folder + "/") else { throw Refusal("path: \(path) is a link that leads out of the app's folder") }
        return mustExist ? real : real + "/" + (path as NSString).lastPathComponent
    }

    private func list(_ folder: String, _ path: String) throws -> [(path: String, size: Int)] {
        let start = path.isEmpty ? folder : try inside(folder, path, mustExist: true)
        func size(_ attributes: [FileAttributeKey: Any]?) -> Int? {
            attributes?[.type] as? FileAttributeType == .typeRegular ? (attributes?[.size] as? NSNumber)?.intValue ?? 0 : nil
        }
        if let one = size(try? FileManager.default.attributesOfItem(atPath: start)) { return [(path, one)] }
        var found: [(path: String, size: Int)] = []
        let all = FileManager.default.enumerator(atPath: start)  // follows no link
        while let name = all?.nextObject() as? String {
            if let size = size(all?.fileAttributes) { found.append((path.isEmpty ? name : path + "/" + name, size)) }
        }
        return found
    }

    private func listOnPhone(_ device: Device, _ bundle: String, _ path: String) throws -> [(path: String, size: Int)] {
        let all = try devicectl(["device", "info", "files"], container(device, bundle) + (path.isEmpty ? [] : ["--subdirectory", path]), timeout: 300)
        return (all["files"] as? [[String: Any]] ?? []).compactMap { file in
            let about = file["resources"] as? [String: Any]
            guard let name = file["relativePath"] as? String, Input.flag(about?["isDirectory"]) != true, Input.flag(about?["isSymbolicLink"]) != true
            else { return nil }
            return (path.isEmpty ? name : path + "/" + name, ((file["metadata"] as? [String: Any])?["size"] as? NSNumber)?.intValue ?? 0)
        }
    }
}
