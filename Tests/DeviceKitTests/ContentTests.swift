import DeviceKit
import Foundation
import Testing
import ToolKit

private let app = "com.example.app"

private func machine() throws -> Machine {
    let machine = Machine([.simulator("Sim", "SIM-1"), .phone("Phone", "PHONE-1")])
    machine["SIM-1"].installed = [app]
    machine["PHONE-1"].installed = [app]
    try FileManager.default.createDirectory(atPath: machine.container(app) + "/Documents", withIntermediateDirectories: true)
    try Data("saved".utf8).write(to: URL(fileURLWithPath: machine.container(app) + "/Documents/store.txt"))
    try Data("from the Mac".utf8).write(to: URL(fileURLWithPath: machine.home + "/seed.txt"))
    return machine
}

@Test func aPushArrivesAsItsServerWouldSendIt() throws {
    let machine = try machine()
    #expect(machine.call("send_push", ["device": "Sim", "bundleId": app, "title": "Hello", "body": "there"]).hasPrefix("sent to com.example.app on Sim."))
    let arrived = machine["SIM-1"].pushes.first?.payload["aps"] as? [String: Any]
    #expect(arrived?["alert"] as? [String: String] == ["title": "Hello", "body": "there"])
    _ = machine.call("send_push", ["device": "Sim", "bundleId": app, "payload": ["aps": ["badge": 3], "room": "7"]])
    #expect(machine["SIM-1"].pushes.last?.payload["room"] as? String == "7")
}

@Test func aPushThatCannotArriveIsRefused() throws {
    let machine = try machine()
    #expect(machine.call("send_push", ["device": "Phone", "bundleId": app, "title": "x"]).hasPrefix("refused: not on a phone: "))
    #expect(machine.call("send_push", ["device": "Sim", "bundleId": app]) == "refused: what to send: title, body or both; or payload, by itself")
    #expect(machine.call("send_push", ["device": "Sim", "bundleId": app, "payload": ["room": "7"]]).contains("with its aps object"))
    #expect(machine.call("send_push", ["device": "Sim", "bundleId": app, "body": String(repeating: "x", count: 5000)]).hasSuffix("and Apple takes 4096"))
    #expect(machine["SIM-1"].pushes.isEmpty)
}

@Test func mediaIsAddedOnlyFromFilesThatAreThere() throws {
    let machine = try machine()
    try Data("a card".utf8).write(to: URL(fileURLWithPath: machine.home + "/card.vcf"))
    #expect(machine.call("add_media", ["device": "Sim", "files": [machine.home + "/card.vcf"]]) == "added 1 file to Sim")
    #expect(machine.call("add_media", ["device": "Sim", "files": [machine.home + "/seed.txt"]]).hasPrefix("refused: files: none is a picture, a video or a contact"))
    #expect(machine.call("add_media", ["device": "Sim", "files": [machine.home + "/none.jpg"]]).hasPrefix("refused: files: no file is at"))
    #expect(machine["SIM-1"].media.map { ($0 as NSString).lastPathComponent } == ["card.vcf"])
}

@Test func aFolderOfFilesGoesToTheFilesAppToTheLibraryOrIntoAnApp() throws {
    let machine = try machine()
    let set = machine.home + "/set"
    try FileManager.default.createDirectory(atPath: set + "/trip", withIntermediateDirectories: true)
    for name in ["a.pdf", "trip/b.jpg", "trip/notes.txt"] { try Data(name.utf8).write(to: URL(fileURLWithPath: set + "/" + name)) }
    #expect(machine.call("add_files", ["device": "Sim", "files": [set, machine.home + "/seed.txt"]])
        == "added 2 to the Files app of Sim, under On My iPhone: set, seed.txt")
    let local = machine.home + "/local/File Provider Storage"
    #expect(try String(contentsOfFile: local + "/set/trip/notes.txt", encoding: .utf8) == "trip/notes.txt")
    #expect(machine.call("add_files", ["device": "Sim", "files": [set]]).hasPrefix("refused: files: set is in the Files app already"))
    #expect(machine.call("add_files", ["device": "Phone", "files": [set]]).hasPrefix("refused: not on a phone: "))
    // Of a folder the library takes the pictures, and the others are named.
    #expect(machine.call("add_media", ["device": "Sim", "files": [set]]) == "added 1 file to Sim. Left out, as they are no picture, video or contact: a.pdf, trip/notes.txt")
    for (device, phones) in [("Sim", []), ("Phone", ["Phone"])] {
        #expect(machine.call("app_files", ["device": device, "bundleId": app, "path": "Documents/\(device)/new", "copyFrom": set], phones: phones)
            .hasPrefix("copied \(set) to Documents/\(device)/new"))
        #expect(machine.call("app_files", ["device": device, "bundleId": app, "path": "Documents/\(device)"], phones: phones).contains("new/trip/b.jpg"))
    }
    #expect(machine.call("app_files", ["device": "Sim", "bundleId": app, "path": "Documents/Sim/new", "copyFrom": set]).hasPrefix("refused: path: Documents/Sim/new is there already"))
}

@Test func thePasteboardIsReadAndWrittenAndAPhonesOnlyWhenAllowed() throws {
    let machine = try machine()
    #expect(machine.call("pasteboard", ["device": "Sim"]) == "the pasteboard of Sim holds no text")
    #expect(machine.call("pasteboard", ["device": "Sim", "text": "clip ü"]) == "the pasteboard of Sim holds 6 characters now")
    #expect(machine.call("pasteboard", ["device": "Sim"]) == "clip ü")
    machine["PHONE-1"].pasteboard = "a password"
    #expect(machine.call("pasteboard", ["device": "Phone"]).hasPrefix("refused: not on this phone: to read or change the pasteboard on a phone"))
    #expect(machine.call("pasteboard", ["device": "Phone"], phones: ["Phone"]) == "a password")
    // A simulator's can be this Mac's own: without the user's word nothing is read or written.
    machine.pasteboardAllowed = false
    let answer = machine.call("pasteboard", ["device": "Sim"])
    #expect(answer.hasPrefix("refused: not allowed: a simulator can share this Mac's pasteboard") && !answer.contains("clip"))
    #expect(machine.call("pasteboard", ["device": "Sim", "text": "new"]).hasPrefix("refused: not allowed"))
    #expect(machine["SIM-1"].pasteboard == "clip ü")
}

@Test func aFaceIsAnsweredOnlyWhereOneIsEnrolled() throws {
    let machine = try machine()
    #expect(machine.call("biometrics", ["device": "Sim"]) == "Face ID: not enrolled")
    #expect(machine.call("biometrics", ["device": "Sim", "answer": "match"]).hasPrefix("refused: Face ID: not enrolled: an app does not ask for it."))
    #expect(machine.call("biometrics", ["device": "Sim", "enrolled": true, "answer": "yes"]) == "refused: answer: match or fail")
    #expect(machine.call("biometrics", ["device": "Sim"]) == "Face ID: not enrolled")
    #expect(machine.call("biometrics", ["device": "Sim", "enrolled": true, "answer": "match"]) == "Face ID: enrolled; sent a match")
    #expect(machine.call("biometrics", ["device": "Sim", "answer": "fail"]).hasPrefix("Face ID: enrolled; sent a failed match"))
    #expect(machine["SIM-1"].answered == ["match", "fail"])
    #expect(machine.call("biometrics", ["device": "Phone"]).hasPrefix("refused: not on a phone: "))
}

@Test func anAppsFilesAreListedAndCopiedBothWays() throws {
    let machine = try machine()
    #expect(machine.call("app_files", ["device": "Sim", "bundleId": app]) == """
        1 file in the folder of com.example.app
        Documents/store.txt · 5 bytes
        """)
    let copy = machine.home + "/copy.txt"
    #expect(machine.call("app_files", ["device": "Sim", "bundleId": app, "path": "Documents/store.txt", "copyTo": copy]) == "copied Documents/store.txt to \(copy)")
    #expect(try String(contentsOfFile: copy, encoding: .utf8) == "saved")
    #expect(machine.call("app_files", ["device": "Sim", "bundleId": app, "path": "Documents/store.txt", "copyFrom": machine.home + "/seed.txt"])
        .hasPrefix("copied \(machine.home)/seed.txt to Documents/store.txt"))
    #expect(try String(contentsOfFile: machine.container(app) + "/Documents/store.txt", encoding: .utf8) == "from the Mac")
    // What is on this Mac is never replaced.
    #expect(machine.call("app_files", ["device": "Sim", "bundleId": app, "path": "Documents/store.txt", "copyTo": copy]).hasSuffix("is there already, and is not replaced"))
    #expect(try String(contentsOfFile: copy, encoding: .utf8) == "saved")
}

@Test func aLinkOnTheMacIsCopiedAsTheFileItLeadsTo() throws {
    let machine = try machine()
    try FileManager.default.createSymbolicLink(atPath: machine.home + "/link.txt", withDestinationPath: machine.home + "/seed.txt")
    _ = machine.call("app_files", ["device": "Sim", "bundleId": app, "path": "Documents/in.txt", "copyFrom": machine.home + "/link.txt"])
    // A link in the app's folder would let the app write into the Mac's own file.
    let kind = try FileManager.default.attributesOfItem(atPath: machine.container(app) + "/Documents/in.txt")[.type] as? FileAttributeType
    #expect(kind == .typeRegular)
}

@Test func aPhonesAppFilesAreReachedOnlyWhenThePhoneIsAllowed() throws {
    let machine = try machine()
    let copy = machine.home + "/copy.txt"
    #expect(machine.call("app_files", ["device": "Phone", "bundleId": app]).hasPrefix("refused: not on this phone: to read or change an app's files on a phone"))
    #expect(machine.call("app_files", ["device": "Phone", "bundleId": app, "path": "Documents"], phones: ["Phone"]) == """
        1 file in Documents of com.example.app
        Documents/store.txt · 5 bytes
        """)
    _ = machine.call("app_files", ["device": "Phone", "bundleId": app, "path": "Documents/store.txt", "copyTo": copy], phones: ["Phone"])
    #expect(try String(contentsOfFile: copy, encoding: .utf8) == "saved")
    _ = machine.call("app_files", ["device": "Phone", "bundleId": app, "path": "Documents/new.txt", "copyFrom": machine.home + "/seed.txt"], phones: ["Phone"])
    #expect(try String(contentsOfFile: machine.container(app) + "/Documents/new.txt", encoding: .utf8) == "from the Mac")
}

@Test func anAppsFilesLeadNowhereOutsideItsFolder() throws {
    let machine = try machine()
    try FileManager.default.createSymbolicLink(atPath: machine.container(app) + "/Documents/out", withDestinationPath: machine.home)
    let copy = machine.home + "/copy.txt"
    for path in ["../../seed.txt", "/etc/hosts", "Documents/../../../seed.txt"] {
        #expect(machine.call("app_files", ["device": "Sim", "bundleId": app, "path": path, "copyTo": copy]).hasPrefix("refused: path: in the app's own folder"))
    }
    #expect(machine.call("app_files", ["device": "Sim", "bundleId": app, "path": "Documents/out/seed.txt", "copyTo": copy])
        == "refused: path: Documents/out/seed.txt is a link that leads out of the app's folder")
    #expect(machine.call("app_files", ["device": "Sim", "bundleId": app, "path": "Documents/out/new.txt", "copyFrom": machine.home + "/seed.txt"])
        .hasSuffix("is a link that leads out of the app's folder"))
    #expect(!FileManager.default.fileExists(atPath: machine.home + "/new.txt"))
    #expect(!FileManager.default.fileExists(atPath: copy))
}
