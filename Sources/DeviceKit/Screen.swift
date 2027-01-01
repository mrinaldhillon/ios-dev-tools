import Foundation
import ImageIO
import ToolKit

let orientations = ["portrait", "portraitUpsideDown", "landscapeLeft", "landscapeRight"]

/// A picture no longer than `longest` pixels on a side, as a JPEG: a full-size PNG is more than a
/// client takes in one answer.
func smallJPEG(of picture: URL, longest: Int = 1568) -> Data? {
    guard let source = CGImageSourceCreateWithURL(picture as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: longest,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
}

extension Host {
    func screenshot(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        let scratch = try ScratchDirectory()
        defer { scratch.remove() }
        let png = scratch.url.appendingPathComponent("screen.png")
        try picture(of: device, to: png.path)
        guard let jpeg = smallJPEG(of: png) else { throw Refusal("Apple's command gave no picture of \(device.name) that can be read") }
        return .jpeg(jpeg)
    }

    /// The screen at its full size, as a PNG. On a simulator devicectl's own command can hang, as it did on two of
    /// them on 2027-01-01 while Device Hub was open (Xcode 27.3); simctl's did not.
    func picture(of device: Device, to path: String) throws {
        if device.isPhone {
            _ = try devicectl(["device", "capture", "screenshot"], ["--device", device.udid, "--destination", path])
        } else {
            try simctl(["io", device.udid, "screenshot", "--type=png", path])
        }
    }

    func orientation(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        if input.has("hinge") {
            guard !input.has("to"), let angle = Input.number(input.values["hinge"]), (0...180).contains(angle) else {
                throw Refusal("hinge: degrees from 0 (closed) to 180 (flat), without to")
            }
            return try hinge(device, to: angle)
        }
        func read(_ result: [String: Any]) -> String {
            // Lying flat reads as unknown; the last upright one is what the screen follows.
            result["deviceOrientationNonFlat"] as? String ?? result["deviceOrientation"] as? String ?? "not read"
        }
        let was = read(try devicectl(["device", "orientation", "get"], ["--device", device.udid]))
        guard input.has("to") else { return .text("orientation: \(was)") }
        guard let asked = input.string("to"), orientations.contains(asked) else {
            throw Refusal("to: one of \(orientations.joined(separator: ", "))")
        }
        let now = read(try devicectl(["device", "orientation", "set"], ["--device", device.udid, asked]))
        let line = "orientation: was \(was), now \(now)"
        if now != asked { throw Refusal("\(line) — asked for \(asked), and it does not read so") }
        return .text(line)
    }

    func statusBar(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        try simulatorOnly(device, "a phone does not let its status bar be overridden")
        guard let clean = try input.flag("clean", says: "true for the clean status bar, false for the real one") else {
            throw Refusal("clean: true for the clean status bar, false for the real one")
        }
        if clean {
            _ = try devicectl(["device", "simulate", "statusBar", "preset"], ["--device", device.udid, "screenshot"])
            return .text("the status bar is the clean one, until status_bar with clean: false or a restart")
        }
        _ = try devicectl(["device", "simulate", "statusBar", "clear"], ["--device", device.udid])
        return .text("the status bar is the real one")
    }

    func location(_ input: Input) throws -> ToolAnswer {
        let device = try ready(input)
        if try input.flag("clear", says: "true, with no coordinates") == true, !input.has("latitude"), !input.has("longitude") {
            _ = try devicectl(["device", "simulate", "location", "clear"], ["--device", device.udid])
            return .text("location cleared")
        }
        guard let latitude = Input.number(input.values["latitude"]), let longitude = Input.number(input.values["longitude"]),
              abs(latitude) <= 90, abs(longitude) <= 180
        else { throw Refusal("latitude from -90 to 90 and longitude from -180 to 180, or clear: true by itself") }
        // With the = a negative number is the flag's value, and not another flag.
        _ = try devicectl(["device", "simulate", "location", "coordinate"],
                          ["--device", device.udid, "--latitude=\(latitude)", "--longitude=\(longitude)"])
        return .text("location set to \(jsonText(latitude)), \(jsonText(longitude))")
    }
}
