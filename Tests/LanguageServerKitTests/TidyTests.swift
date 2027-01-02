import Foundation
import Testing
import TestSupport
@testable import LanguageServerKit

/// The program's own folder, with what sessions left in it.
private struct Own {
    let home = TestFolder.new("own").path
    func write(_ file: String, _ text: String = "") throws {
        try FileManager.default.createDirectory(atPath: ((home + "/" + file) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: home + "/" + file))
    }
    /// What is in it, without the program's own two files, once what was put aside is deleted.
    func left() -> [String] {
        let end = Date().addingTimeInterval(5)
        while true {
            let found = ((try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []).sorted()
            if !found.contains(where: { $0.hasPrefix("gone-") }) || Date() > end { return found.filter { !["lock", "boot"].contains($0) } }
            usleep(10_000)
        }
    }
}

@Test func afterARestartOfTheMacAllOfItGoesOnce() throws {
    let own = Own()
    tidy(own.home, boot: "first")
    try own.write("App-1/index-store/v5/units/a")
    try own.write("module-cache/SwiftUI.pcm")
    tidy(own.home, boot: "first")
    #expect(own.left() == ["App-1", "module-cache"])
    // Sessions that start at once: the later ones find the first one's new index.
    DispatchQueue.concurrentPerform(iterations: 8) { number in
        tidy(own.home, boot: "second")
        try? own.write("App-\(number + 2)/state.json", "{}")
    }
    #expect(own.left() == (2...9).map { "App-\($0)" })
}

@Test func whatBelongsToAProjectOrAnIndexThatIsGoneGoes() throws {
    let own = Own(), project = TestFolder.new("there").path
    try FileManager.default.createDirectory(atPath: project + "/App.xcodeproj", withIntermediateDirectories: true)
    tidy(own.home, boot: "now")
    try own.write("There/state.json", #"{"project": "\#(project)/App.xcodeproj"}"#)
    try own.write("Gone/state.json", #"{"project": "\#(project)/Old.xcodeproj"}"#)
    try own.write("Kept/state.json", #"{"project": "\#(project)/Old.xcodeproj"}"#)
    try own.write("New/keeper")
    try own.write("databases/a/store", project)
    try own.write("databases/b/store", project + "/index")
    try own.write("Kept/keeper")
    let keeper = open(own.home + "/Kept/keeper", O_RDWR)
    defer { close(keeper) }
    #expect(flock(keeper, LOCK_EX) == 0)
    tidy(own.home, boot: "now")
    #expect(own.left() == ["Kept", "New", "There", "databases"])
    #expect(try FileManager.default.contentsOfDirectory(atPath: own.home + "/databases") == ["a"])
}
