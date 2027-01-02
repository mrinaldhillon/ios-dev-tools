import CryptoKit
import Foundation
import ToolKit
import XcodeCloudKit

typealias JSON = [String: Any]

/// A resource as the App Store Connect API writes it. `to` names one resource a relationship leads to.
func item(_ type: String, _ id: String, _ attributes: JSON = [:], to: [String: (type: String, id: String)] = [:]) -> JSON {
    ["type": type, "id": id, "attributes": attributes,
     "relationships": to.mapValues { ["data": ["type": $0.type, "id": $0.id]] }]
}

/// Stands in for App Store Connect: checks each request's token as Apple's documentation says it does, and answers in pages.
/// Tests look at what a tool answered, and at the requests that arrived.
/// It answers one request at a time, whichever thread asks, and a test touches the rest while none is under way.
final class Apple: @unchecked Sendable {
    private let answering = NSLock()
    static let keyID = "TESTKEY001", issuerID = "0b6b3c1e-0000-4000-8000-00000000abcd"
    let privateKey = P256.Signing.PrivateKey()
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("ios-cloud-test-\(UUID().uuidString)")

    /// What a path lists, or the one resource it holds.
    var lists: [String: [JSON]] = [:], single: [String: JSON] = [:]
    var included: [JSON] = []
    /// What the download links lead to.
    var files: [String: Data] = [:]
    /// The address of every page after the first, in place of the API's own.
    var next: String?
    /// What every request is answered with, in place of the above.
    var failure: (status: Int, body: JSON)?
    /// The most a page holds here, so that tests meet a second one.
    var page = 2
    private(set) var requests: [URLRequest] = [], claims: [JSON] = []

    init() throws {
        try FileManager.default.createDirectory(at: keyFolder, withIntermediateDirectories: true)
        try writeKey()
    }
    deinit { try? FileManager.default.removeItem(at: home) }

    var keyFolder: URL { home.appendingPathComponent(".appstoreconnect/private_keys") }
    var keyFile: URL { keyFolder.appendingPathComponent("AuthKey_\(Self.keyID).p8") }
    func writeKey(mode: Int = 0o600) throws {
        try Data(privateKey.pemRepresentation.utf8).write(to: keyFile)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: keyFile.path)
    }

    /// Calls one tool. A refusal is told apart by its first word.
    func call(_ name: String, _ arguments: JSON = [:], keyID: String = Apple.keyID, issuerID: String = Apple.issuerID) -> String {
        let settings = KeySettings(keyID: keyID, issuerID: issuerID, environment: [:], home: home.path, current: home.path)
        let tools = cloudTools(settings: settings, template: "/plugin/templates/ci_post_xcodebuild.sh") { [unowned self] request, most, _, file in try answering.withLock { try answer(request, most, file) } }
        guard let tool = tools.first(where: { $0.name == name }) else { return "no tool is named \(name)" }
        do { if case .text(let text) = try tool.call(arguments) { return text } else { return "?" } } catch { return "refused: \(error)" }
    }

    private func answer(_ request: URLRequest, _ most: Int, _ file: URL?) throws -> Reply {
        requests.append(request)
        let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: true)!
        if let file, let data = files[request.url!.absoluteString] {
            if data.count > most { throw Refusal("the file is larger than it was said to be") }
            try data.write(to: file)
            return Reply(status: 200)
        }
        func reply(_ status: Int, _ body: JSON) throws -> Reply { Reply(status: status, body: try JSONSerialization.data(withJSONObject: body)) }
        func error(_ status: Int, _ detail: String) throws -> Reply { try reply(status, ["errors": [["status": "\(status)", "detail": detail]]]) }
        guard parts.host == "api.appstoreconnect.apple.com" else { return try error(404, "another host") }
        if let failure { return try reply(failure.status, failure.body) }

        let words = (request.value(forHTTPHeaderField: "Authorization") ?? "").split(separator: " ").map(String.init)
        guard words.count == 2, words[0] == "Bearer", let claims = verified(words[1]) else { return try error(401, "the token is not valid") }
        self.claims.append(claims)
        let query = parts.queryItems ?? []
        if let scope = claims["scope"] as? [String] {
            // Apple leaves these three out when it compares a request with the scope.
            let asked = query.filter { !["limit", "cursor", "sort"].contains($0.name) }.map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&")
            guard scope.contains("\(request.httpMethod ?? "") \(parts.path)" + (asked.isEmpty ? "" : "?" + asked)) else { return try error(403, "outside the token's scope") }
        } else if request.httpMethod == "GET" { return try error(403, "a token for reading has a scope here") }

        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        let include = Set((value("include") ?? "").split(separator: ",").map(String.init))
        /// The API says where a relationship leads only when the request includes it.
        func shown(_ resource: JSON) -> JSON {
            resource.merging(["relationships": (resource["relationships"] as? JSON ?? [:]).filter { include.contains($0.key) }]) { $1 }
        }
        if let resource = single["\(request.httpMethod ?? "") \(parts.path)"] {
            return try reply(request.httpMethod == "POST" ? 201 : 200, ["data": shown(resource), "included": include.isEmpty ? [] : included, "links": ["self": "x"]])
        }
        guard request.httpMethod == "GET", var all = lists[parts.path] else { return try error(404, "nothing is at \(parts.path)") }
        func number(_ resource: JSON) -> Int { (resource["attributes"] as? JSON)?["number"] as? Int ?? 0 }
        if value("sort") == "-number" { all.sort { number($0) > number($1) } }
        let from = Int(value("cursor") ?? "") ?? 0, size = min(page, Int(value("limit") ?? "") ?? 50)
        var links = ["self": "x"]
        if from + size < all.count {
            var following = parts
            following.queryItems = query.filter { $0.name != "cursor" } + [URLQueryItem(name: "cursor", value: "\(from + size)")]
            links["next"] = next ?? following.string!
        }
        return try reply(200, ["data": all.dropFirst(from).prefix(size).map(shown), "included": include.isEmpty ? [] : included, "links": links])
    }

    /// The claims of a token that this key signed and that is valid now; nil for any other.
    private func verified(_ token: String) -> JSON? {
        func data(_ part: String) -> Data? {
            let plain = part.replacing("-", with: "+").replacing("_", with: "/")
            return Data(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
        }
        let parts = token.split(separator: ".").map(String.init)
        guard parts.count == 3, let head = data(parts[0]), let body = data(parts[1]), let raw = data(parts[2]),
              let signature = try? P256.Signing.ECDSASignature(rawRepresentation: raw),
              privateKey.publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)),
              let header = try? JSONSerialization.jsonObject(with: head) as? [String: String],
              header == ["alg": "ES256", "kid": Self.keyID, "typ": "JWT"],
              let claims = try? JSONSerialization.jsonObject(with: body) as? JSON,
              claims["iss"] as? String == Self.issuerID, claims["aud"] as? String == "appstoreconnect-v1",
              let made = claims["iat"] as? Int, let ends = claims["exp"] as? Int,
              (made...ends).contains(Int(Date().timeIntervalSince1970)), ends - made <= 20 * 60
        else { return nil }
        return claims
    }
}

private let api = "/v1/"
private func run(_ number: Int, _ state: (String, String?), _ counts: [String: Int]?, day: Int, workflow: String, product: String, ref: String) -> JSON {
    item("ciBuildRuns", "run-\(product)-\(number)", [
        "number": number, "createdDate": "2026-11-\(day < 10 ? "0" : "")\(day)T10:20:30.123Z", "executionProgress": state.0,
        "completionStatus": state.1 ?? NSNull(), "issueCounts": counts ?? NSNull(), "sourceCommit": ["commitSha": "abcdef\(number)0123456789"],
    ], to: ["workflow": ("ciWorkflows", workflow), "product": ("ciProducts", product), "sourceBranchOrTag": ("scmGitReferences", ref)])
}

extension Apple {
    /// Two products: Kit with the workflows Verify and Ship and three builds, and Tool with one workflow and one build.
    static func withBuilds() throws -> Apple {
        let apple = try Apple()
        let products = [item("ciProducts", "kit", ["name": "Kit", "productType": "APP"]), item("ciProducts", "tool", ["name": "Tool", "productType": "FRAMEWORK"])]
        let verify = item("ciWorkflows", "wf-verify", ["name": "Verify", "isEnabled": true]), ship = item("ciWorkflows", "wf-ship", ["name": "Ship", "isEnabled": false])
        let nightly = item("ciWorkflows", "wf-nightly", ["name": "Nightly", "isEnabled": true])
        let refs = [
            item("scmGitReferences", "ref-old", ["name": "old", "canonicalName": "refs/heads/old", "kind": "BRANCH", "isDeleted": true]),
            item("scmGitReferences", "ref-1.0", ["name": "1.0", "canonicalName": "refs/tags/1.0", "kind": "TAG", "isDeleted": false]),
            item("scmGitReferences", "ref-main", ["name": "main", "canonicalName": "refs/heads/main", "kind": "BRANCH", "isDeleted": false]),
        ]
        let one = run(1, ("COMPLETE", "SUCCEEDED"), ["errors": 0, "testFailures": 0, "warnings": 0, "analyzerWarnings": 0], day: 1, workflow: "wf-verify", product: "kit", ref: "ref-main")
        let two = run(2, ("COMPLETE", "FAILED"), ["errors": 1, "testFailures": 2, "warnings": 1, "analyzerWarnings": 0], day: 2, workflow: "wf-verify", product: "kit", ref: "ref-main")
        let three = run(3, ("RUNNING", nil), nil, day: 4, workflow: "wf-ship", product: "kit", ref: "ref-1.0")
        let other = run(1, ("COMPLETE", "CANCELED"), nil, day: 3, workflow: "wf-nightly", product: "tool", ref: "ref-main")
        apple.included = products + [verify, ship, nightly] + refs
        apple.lists = [
            api + "ciProducts": products,
            api + "ciProducts/kit/workflows": [verify, ship], api + "ciProducts/tool/workflows": [nightly],
            api + "ciProducts/kit/buildRuns": [one, two, three], api + "ciProducts/tool/buildRuns": [other],
            api + "ciWorkflows/wf-verify/buildRuns": [one, two], api + "ciWorkflows/wf-ship/buildRuns": [three],
            api + "scmRepositories/repo/gitReferences": refs,
        ]
        apple.single = ["GET \(api)ciWorkflows/wf-verify/repository": item("scmRepositories", "repo")]
        for build in [one, two, three, other] { apple.single["GET \(api)ciBuildRuns/\(build["id"]!)"] = build }
        return apple
    }

    /// Gives build 2 of Kit an action that built with a warning, and a test action with an error and two failed tests.
    func addFailedTests(message: String = "XCTAssertEqual failed") {
        func action(_ id: String, _ name: String, _ type: String, _ status: String, _ counts: [String: Int]) -> JSON {
            item("ciBuildActions", id, ["name": name, "actionType": type, "executionProgress": "COMPLETE", "completionStatus": status, "issueCounts": counts, "isRequiredToPass": true])
        }
        func issue(_ type: String, _ message: String, _ path: String? = nil, _ line: Int = 0) -> JSON {
            item("ciIssues", UUID().uuidString, ["issueType": type, "message": message, "fileSource": path.map { ["path": $0, "lineNumber": line] as JSON } ?? NSNull()])
        }
        func test(_ name: String, _ status: String, _ message: String?, _ devices: [(String, String)]) -> JSON {
            item("ciTestResults", UUID().uuidString, [
                "className": "LoginTests", "name": name, "status": status, "message": message ?? NSNull(), "fileSource": ["path": "Tests/LoginTests.swift", "lineNumber": 12],
                "destinationTestResults": devices.map { ["deviceName": $0.0, "osVersion": "27.3", "status": $0.1] },
            ])
        }
        lists[api + "ciBuildRuns/run-kit-2/actions"] = [
            action("act-build", "Build - iOS", "BUILD", "SUCCEEDED", ["errors": 0, "testFailures": 0, "warnings": 1, "analyzerWarnings": 0]),
            action("act-test", "Test - iOS", "TEST", "FAILED", ["errors": 1, "testFailures": 2, "warnings": 0, "analyzerWarnings": 0]),
        ]
        lists[api + "ciBuildActions/act-build/issues"] = [issue("WARNING", "Unused value")]
        lists[api + "ciBuildActions/act-test/issues"] = [issue("TEST_FAILURE", message, "Tests/LoginTests.swift", 12), issue("ERROR", "Cannot find 'x'\nin scope", "App/Main.swift", 42)]
        lists[api + "ciBuildActions/act-test/testResults"] = [
            test("testStart()", "SUCCESS", nil, [("iPhone 17", "SUCCESS")]),
            test("testLogin()", "FAILURE", message, [("iPhone 17", "FAILURE"), ("iPhone Air", "FAILURE")]),
            test("testLogout()", "MIXED", "timed out", [("iPhone 17", "SUCCESS"), ("iPhone Air", "FAILURE")]),
        ]
    }

    /// Gives build 2's test action these artifacts, each with its download link.
    func addArtifacts(_ artifacts: [(name: String, type: String, size: Int, link: String)]) {
        addFailedTests()
        lists[api + "ciBuildActions/act-build/artifacts"] = []
        lists[api + "ciBuildActions/act-test/artifacts"] = artifacts.enumerated().map { number, artifact in
            item("ciArtifacts", "art-\(number)", ["fileName": artifact.name, "fileType": artifact.type, "fileSize": artifact.size, "downloadUrl": artifact.link])
        }
    }
}
