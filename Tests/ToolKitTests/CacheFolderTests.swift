import Foundation
import Testing
import TestSupport
import ToolKit
@testable import ServerKit

/// A made-up home folder with files in it.
private struct Home {
    let top = TestFolder.new("home").path
    func write(_ file: String) throws {
        try FileManager.default.createDirectory(atPath: top + "/" + (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(file.utf8).write(to: URL(fileURLWithPath: top + "/" + file))
    }
    var files: [String] {
        (FileManager.default.enumerator(atPath: top)?.allObjects as? [String] ?? []).filter { !isDirectory(top + "/" + $0) }.sorted()
    }
    private func isDirectory(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
    }
}

@Test func aPluginsFolderIsInTheUsersCachesUnlessASettingNamesAnother() {
    #expect(CacheFolder("device", setting: "IOS_DEVICE_HOME", in: ["HOME": "/Users/x"]).path == "/Users/x/Library/Caches/ios-dev-tools/device")
    #expect(CacheFolder("device", setting: "IOS_DEVICE_HOME", in: ["HOME": "/Users/x", "IOS_DEVICE_HOME": "/elsewhere"]).path == "/elsewhere")
    #expect(CacheFolder("device", setting: "IOS_DEVICE_HOME", in: ["HOME": "/Users/x", "IOS_DEVICE_HOME": ""]).path == "/Users/x/Library/Caches/ios-dev-tools/device")
}

@Test func theFolderOfAnEarlierVersionGoesButWhatCannotBeBuiltAgainMoves() throws {
    let home = Home(), old = "Library/Application Support/ios-dev-tools", new = "Library/Caches/ios-dev-tools/docs"
    for file in ["docs/sdk.sqlite", "docs/samples/one/A.swift", "docs/notes.json", "device/runner"] { try home.write(old + "/" + file) }
    try home.write(new + "/notes.json")
    let folder = CacheFolder("docs", setting: "DOCS_HOME", in: ["HOME": home.top])
    folder.replaceOld(["docs", "lsp"]) { ["samples", "notes.json"].contains($0) }
    #expect(home.files == [old + "/device/runner", new + "/notes.json", new + "/samples/one/A.swift"])

    // Nothing of a folder that a setting put elsewhere is an earlier version's.
    CacheFolder("device", setting: "IOS_DEVICE_HOME", in: ["HOME": home.top, "IOS_DEVICE_HOME": home.top + "/own"]).replaceOld(["device"]) { _ in false }
    #expect(home.files.contains(old + "/device/runner"))
}

@Test func aPictureForAShellStaysForADay() throws {
    let folder = TestFolder.new("pictures").path
    let first = try keep(Data("one".utf8), named: "one.jpg", in: folder), second = try keep(Data("two".utf8), named: "two.jpg", in: folder)
    #expect(FileManager.default.contents(atPath: first) == Data("one".utf8))
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -90000)], ofItemAtPath: first)
    let third = try keep(Data("three".utf8), named: "three.jpg", in: folder)
    #expect([first, second, third].map(FileManager.default.fileExists(atPath:)) == [false, true, true])
}
