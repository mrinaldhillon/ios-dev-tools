import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import DeviceKit
import ToolKit

/// A folder of the test's own, with the plugin's test-support files in `support` and a project in `app`.
private final class Folder {
    let top = FileManager.default.temporaryDirectory.appendingPathComponent("support-\(UUID().uuidString)").path
    init() throws {
        for folder in ["support", "app/Tests"] { try FileManager.default.createDirectory(atPath: top + "/" + folder, withIntermediateDirectories: true) }
        try write("support/ScreenState.swift", "// reads a screen\n")
        try write("support/UITestSupport.swift", "// reads it aloud\n")
    }
    deinit { try? FileManager.default.removeItem(atPath: top) }
    func write(_ file: String, _ text: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: top + "/" + file)) }
    func read(_ file: String) throws -> String { try String(contentsOfFile: top + "/" + file, encoding: .utf8) }
    func support(_ words: String..., version: String = "1.2.0") -> String {
        do { return try testSupport(words.map { $0.replacing("TOP", with: top) }, source: top + "/support", version: version).replacing(top, with: "TOP") }
        catch { return "refused: \(error)".replacing(top, with: "TOP") }
    }
    func picture(_ name: String, width: Int = 4, height: Int = 3, _ paint: (CGContext) -> Void = { _ in }) throws -> String {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill([CGRect(x: 0, y: 0, width: width, height: height)])
        paint(context)
        let destination = try #require(CGImageDestinationCreateWithURL(URL(fileURLWithPath: top + "/" + name) as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return top + "/" + name
    }
}

@Test func aProjectGetsACopyAndIsToldWhenItIsBehind() throws {
    let folder = try Folder()
    #expect(folder.support("--check", "--unit", "TOP/app/Tests").hasPrefix("refused: TOP/app/Tests/ScreenState.swift is not there"))
    #expect(folder.support("--unit", "TOP/app/Tests").hasPrefix("TOP/app/Tests/ScreenState.swift: written"))
    let copy = try folder.read("app/Tests/ScreenState.swift")
    #expect(copy.hasPrefix("// ios-dev-tools 1.2.0 sha256:") && copy.hasSuffix("\n// reads a screen\n"))
    #expect(folder.support("--check", "--unit", "TOP/app/Tests") == "TOP/app/Tests/ScreenState.swift: current")
    // Another version with the same file: nothing to do.
    #expect(folder.support("--check", "--unit", "TOP/app/Tests", version: "1.3.0") == "TOP/app/Tests/ScreenState.swift: current")
    try folder.write("support/ScreenState.swift", "// reads a screen better\n")
    #expect(folder.support("--check", "--unit", "TOP/app/Tests", version: "1.3.0").contains("is older"))
    #expect(folder.support("--unit", "TOP/app/Tests", version: "1.3.0").contains("updated"))
    #expect(try folder.read("app/Tests/ScreenState.swift").hasSuffix("\n// reads a screen better\n"))
    // A copy from a later version is not put back by an older plugin.
    try folder.write("support/ScreenState.swift", "// reads a screen\n")
    #expect(folder.support("--unit", "TOP/app/Tests").contains("is newer"))
}

@Test func aCopyEditedByHandIsNotOverwritten() throws {
    let folder = try Folder()
    _ = folder.support("--ui", "TOP/app/Tests/Spoken.swift")
    let edited = try folder.read("app/Tests/Spoken.swift") + "// mine\n"
    try folder.write("app/Tests/Spoken.swift", edited)
    #expect(folder.support("--ui", "TOP/app/Tests/Spoken.swift", "--unit", "TOP/app/Tests").contains("Spoken.swift was edited by hand"))
    #expect(try folder.read("app/Tests/Spoken.swift") == edited)
    #expect(!FileManager.default.fileExists(atPath: folder.top + "/app/Tests/ScreenState.swift"))  // all or nothing
    #expect(folder.support("--ui", "TOP/app/Tests/Spoken.swift", "--force").contains("updated"))
    #expect(folder.support("--ui", "TOP/nowhere").hasPrefix("refused: "))
    #expect(folder.support("--check").hasPrefix("refused: "))
}

/// A copy of the same files that an earlier tool stamped is brought over, not taken for an edited one.
@Test func aCopyWithAnotherToolsStampIsBroughtOver() throws {
    let folder = try Folder()
    let body = "// reads a screen, as it was\n"
    try folder.write("app/Tests/ScreenState.swift", "// earlier-tool 9.9.0 sha256:\(sha256(Data(body.utf8)))  (a copy)\n" + body)
    #expect(folder.support("--unit", "TOP/app/Tests").contains("updated"))
}

@Test func twoPicturesAreComparedPixelByPixel() throws {
    let folder = try Folder()
    let white = try folder.picture("white.png"), again = try folder.picture("again.png")
    #expect(try comparePictures([white, again], run: SystemCommand.run) == (true, "same: white.png and again.png"))
    let dot = try folder.picture("dot.png") { $0.setFillColor(red: 0.5, green: 1, blue: 1, alpha: 1); $0.fill([CGRect(x: 1, y: 0, width: 2, height: 1)]) }
    let found = try comparePictures([white, dot], run: SystemCommand.run)
    #expect(!found.same && found.text == "differ: 2 of 12 pixels, by 127 of 255 at most, in the box 1,2 2×1 (pixels from the top left)")
    let clear = try folder.picture("clear.png") { $0.clear(CGRect(x: 0, y: 2, width: 1, height: 1)) }
    #expect(try comparePictures([white, clear], run: SystemCommand.run).text.contains("1 of 12 pixels, by 255 of 255"))
    let wide = try folder.picture("wide.png", width: 5)
    #expect(try comparePictures([white, wide], run: SystemCommand.run).text == "differ: 4×3 pixels and 5×3 pixels")
    #expect(throws: Refusal.self) { try comparePictures([white, folder.top + "/none.png"], run: SystemCommand.run) }
}

@Test func onePictureIsComparedWithItsLastCommit() throws {
    let folder = try Folder()
    func git(_ words: String...) throws { #expect(try SystemCommand.run(["/usr/bin/git", "-C", folder.top, "-c", "user.name=t", "-c", "user.email=t@example.com"] + words, timeout: 20).status == 0) }
    let golden = try folder.picture("golden.png")
    try git("init", "-q"); try git("add", "golden.png")
    #expect(throws: Refusal.self) { try comparePictures([golden], run: SystemCommand.run) }
    try git("commit", "-q", "-m", "a picture")
    #expect(try comparePictures([golden], run: SystemCommand.run) == (true, "same: golden.png and golden.png as last committed"))
    _ = try folder.picture("golden.png") { $0.setFillColor(red: 0, green: 0, blue: 0, alpha: 1); $0.fill([CGRect(x: 0, y: 2, width: 1, height: 1)]) }
    #expect(try comparePictures([golden], run: SystemCommand.run).text.contains("in the box 0,0 1×1"))
}
