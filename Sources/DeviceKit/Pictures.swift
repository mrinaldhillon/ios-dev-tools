import CoreGraphics
import Foundation
import ImageIO
public import ToolKit

public let comparePicturesHelp = """
    ios-device compare-pictures BEFORE AFTER
    ios-device compare-pictures PICTURE

    Says where two pictures differ: how many pixels, by how much at most, and the box that holds them all.
    With one picture, it is compared with itself as last committed in Git: after a snapshot test recorded
    its picture anew. One colour step in a few pixels is drawing noise; a box tells where to look.

    Red, green, blue and alpha are compared in one colour space that holds every colour of both, and a
    difference of half a step of 255 or more counts. Takes what macOS reads, and is meant for PNG files: a JPEG differs by its compression.

    Exit status: 0 they are the same, 1 they differ or could not be read.
    """

/// A picture's pixels as red, green, blue and alpha, from 0 to 1. The colours of a wider space than sRGB lie outside that, and are not cut.
private func pixels(_ data: Data, _ name: String) throws -> (width: Int, height: Int, values: [Float]) {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw Refusal("\(name) is no picture that can be read")
    }
    var values = [Float](repeating: 0, count: image.width * image.height * 4)
    let isDrawn = values.withUnsafeMutableBytes { memory in
        let layout = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.extendedSRGB),
              let context = CGContext(data: memory.baseAddress, width: image.width, height: image.height, bitsPerComponent: 32, bytesPerRow: image.width * 16,
                                      space: space, bitmapInfo: layout) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return true
    }
    guard isDrawn else { throw Refusal("\(name) could not be drawn") }
    return (image.width, image.height, values)
}

/// The command `compare-pictures`: whether two pictures are the same, and the line that says where they are not.
public func comparePictures(_ words: [String], run: Runner) throws -> (same: Bool, text: String) {
    guard (1...2).contains(words.count), !words.contains(where: { $0.hasPrefix("--") }) else {
        throw Refusal("takes two pictures, or one that Git holds; see compare-pictures --help")
    }
    func read(_ path: String) throws -> Data {
        guard let data = FileManager.default.contents(atPath: path) else { throw Refusal("there is no file \(path)") }
        return data
    }
    let after = URL(fileURLWithPath: words.last!), before: Data, name: String
    if words.count == 2 {
        (before, name) = (try read(words[0]), URL(fileURLWithPath: words[0]).lastPathComponent)
    } else {
        let shown = try run(["/usr/bin/git", "-C", after.deletingLastPathComponent().path, "show", "HEAD:./" + after.lastPathComponent], 30)
        guard shown.status == 0 else { throw Refusal("Git's last commit holds no \(after.lastPathComponent): \(shown.stderr.trimmingCharacters(in: .whitespacesAndNewlines))") }
        (before, name) = (shown.stdout, after.lastPathComponent + " as last committed")
    }
    let a = try pixels(before, name), b = try pixels(try read(after.path), after.lastPathComponent)
    guard a.width == b.width, a.height == b.height else { return (false, "differ: \(a.width)×\(a.height) pixels and \(b.width)×\(b.height) pixels") }
    var changed = 0, most = 0, left = a.width, top = a.height, right = -1, bottom = -1
    for pixel in 0..<(a.width * a.height) {
        var apart: Float = 0
        for index in pixel * 4..<pixel * 4 + 4 { apart = max(apart, abs(a.values[index] - b.values[index])) }
        guard apart * 255 >= 0.5 else { continue }
        let step = max(1, Int((apart * 255).rounded()))
        let (y, x) = pixel.quotientAndRemainder(dividingBy: a.width)
        (changed, most) = (changed + 1, max(most, step))
        (left, top, right, bottom) = (min(left, x), min(top, y), max(right, x), max(bottom, y))
    }
    return changed == 0 ? (true, words.count == 2 ? "same: \(name) and \(after.lastPathComponent)" : "same: \(after.lastPathComponent) and \(name)")
        : (false, "differ: \(changed) of \(a.width * a.height) pixels, by \(most) of 255 at most, in the box \(left),\(top) \(right - left + 1)×\(bottom - top + 1) (pixels from the top left)")
}
