import Foundation
import ToolKit

/// A text from outside on one line, without the characters that steer a terminal or cannot be seen, and cut after `most`. The mark that
/// parts the fields of a line is the program's own.
func plain(_ text: String, most: Int) -> String {
    let seen = text.unicodeScalars.filter {
        $0.properties.isWhitespace || (!$0.properties.isDefaultIgnorableCodePoint && ![.control, .format, .privateUse].contains($0.properties.generalCategory))
    }
    let line = String(String.UnicodeScalarView(seen)).replacing("·", with: "-").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return line.count > most ? line.prefix(most) + "… (cut)" : line
}

/// One resource of an answer. Its texts come out plain and cut: what names a branch, a test or an error message is written by others.
struct Item {
    let type: String, id: String, attributes: [String: Any]
    private let relationships: [String: Any]

    init(_ any: Any?) throws {
        guard let resource = any as? [String: Any], let type = resource["type"] as? String, let id = resource["id"] as? String,
              id.wholeMatch(of: Self.identifier) != nil
        else { throw Refusal("App Store Connect's answer is not of the form that Apple documents") }
        self.type = type
        self.id = id
        attributes = resource["attributes"] as? [String: Any] ?? [:]
        relationships = resource["relationships"] as? [String: Any] ?? [:]
    }

    /// What an identifier may hold, so that none can name another path.
    nonisolated(unsafe) static let identifier = /[A-Za-z0-9_-][A-Za-z0-9._~=:+-]{0,199}/

    func text(_ name: String, most: Int = 120) -> String? { Self.text(attributes[name], most: most) }
    func number(_ name: String) -> Int? { attributes[name] as? Int }
    func flag(_ name: String) -> Bool? { Input.flag(attributes[name]) }
    static func text(_ value: Any?, most: Int = 120) -> String? {
        guard let text = value as? String else { return nil }
        let line = plain(text, most: most)
        return line.isEmpty ? nil : line
    }

    /// Where a relationship to one resource leads, as `Page.included` is keyed.
    func related(_ name: String) -> String? {
        guard let to = (relationships[name] as? [String: Any])?["data"] as? [String: Any], let type = to["type"] as? String, let id = to["id"] as? String else { return nil }
        return type + "/" + id
    }
}

/// What a request or several pages of a list brought.
struct Page {
    var items: [Item] = [], included: [String: Item] = [:]
    /// Whether the list goes on after what was read.
    var goesOn = false
}

/// The App Store Connect API for one call of a tool.
struct API {
    static let host = "api.appstoreconnect.apple.com"
    let key: APIKey, fetch: Fetch
    /// When reading is given up, however many requests it takes.
    let end = Date(timeIntervalSinceNow: 120)

    /// The only address that a token is sent to.
    static func isAPI(_ url: URL) -> Bool {
        url.scheme == "https" && url.host()?.lowercased() == host && [nil, 443].contains(url.port) && url.user() == nil && url.path().hasPrefix("/v1/")
    }

    private func url(_ path: String, _ query: [URLQueryItem]) -> URL {
        var parts = URLComponents()
        (parts.scheme, parts.host, parts.path) = ("https", Self.host, "/v1/" + path)
        if !query.isEmpty { parts.queryItems = query }
        return parts.url!
    }

    /// One resource, or nil when there is none at `path`.
    func one(_ path: String, include: [String] = []) throws -> Page? {
        let (status, body) = try send(url(path, include.isEmpty ? [] : [URLQueryItem(name: "include", value: include.joined(separator: ","))]))
        if status == 404 { return nil }
        return try page(accepted(status, body))
    }

    /// A list's pages, read while `wanted` holds for what has come, up to 50 of them.
    func list(_ path: String, include: [String] = [], newestFirst: Bool = false, limit: Int = 200, while wanted: (Page) -> Bool = { _ in true }) throws -> Page {
        var query = [URLQueryItem(name: "limit", value: "\(limit)")]
        if !include.isEmpty { query.append(URLQueryItem(name: "include", value: include.joined(separator: ","))) }
        if newestFirst { query.append(URLQueryItem(name: "sort", value: "-number")) }
        var next: URL? = url(path, query), all = Page()
        for _ in 0..<50 {
            guard let url = next else { break }
            let (status, body) = try send(url)
            let answer = try accepted(status, body), page = try page(answer)
            all.items += page.items
            all.included.merge(page.included) { $1 }
            next = nil
            if let link = (answer["links"] as? [String: Any])?["next"] as? String {
                // Apple documents it as a reference, which may leave out the host.
                guard let to = URLComponents(string: link, encodingInvalidCharacters: false)?.url(relativeTo: url)?.absoluteURL, Self.isAPI(to) else {
                    throw Refusal("App Store Connect names a next page at another address than \(Self.host). The key's token is not sent there")
                }
                next = to
            }
            all.goesOn = next != nil
            guard wanted(all) else { break }
        }
        return all
    }

    /// Creates a resource, and answers with it.
    func create(_ path: String, _ body: [String: Any]) throws -> Item {
        let unknown = ". Whether the build was started is not known: look at `builds` before starting it again"
        let answer: (status: Int, body: [String: Any])
        do {
            answer = try send(url(path, []), body: body)
            if 200..<300 ~= answer.status { return try Item(answer.body["data"]) }
        } catch { throw Refusal("\(error)\(unknown)") }
        if answer.status >= 500 { throw Refusal("App Store Connect answered \(answer.status)\(unknown)") }
        return try Item(accepted(answer.status, answer.body)["data"])
    }

    private func page(_ answer: [String: Any]) throws -> Page {
        let included = (answer["included"] as? [Any] ?? []).compactMap { try? Item($0) }
        return Page(items: try (answer["data"] as? [Any] ?? [answer["data"] as Any]).map(Item.init),
                    included: Dictionary(included.map { ($0.type + "/" + $0.id, $0) }) { $1 })
    }

    private func send(_ url: URL, body: [String: Any]? = nil) throws -> (status: Int, body: [String: Any]) {
        let left = end.timeIntervalSinceNow
        guard left > 0 else { throw Refusal("App Store Connect took longer than 2 minutes, and was given up. Ask again later") }
        var request = URLRequest(url: url), scope: String?
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else {
            // As Apple writes a scope: the method, the path and the query as read, without the three parameters that Apple leaves out.
            let query = (URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems ?? []).filter { !["limit", "cursor", "sort"].contains($0.name) }
            scope = "GET \(url.path(percentEncoded: false))" + (query.isEmpty ? "" : "?" + query.map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&"))
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer " + (try key.token(scope: scope)), forHTTPHeaderField: "Authorization")
        let reply = try fetch(request, 32 << 20, min(60, left), nil)
        // A server in trouble may answer with a page for people: its status says enough.
        return (reply.status, (try? JSONSerialization.jsonObject(with: reply.body)) as? [String: Any] ?? [:])
    }

    /// The body of an answer that did what was asked; any other is a refusal that says what to do.
    private func accepted(_ status: Int, _ body: [String: Any]) throws -> [String: Any] {
        switch status {
        case 200..<300: return body
        case 401: throw Refusal("App Store Connect did not accept the key (401). Ask the user to check that the key ID and the issuer ID in the settings belong to the "
            + "key file, that the key is not revoked, and that this Mac's clock is right")
        case 403: throw Refusal("the key's role does not allow this (403). Ask the user for a key whose role may use Xcode Cloud: App Store Connect > Users and Access > Integrations")
        case 429: throw Refusal("the key's requests for this hour are used up (429). Ask again later")
        default:
            let first = (body["errors"] as? [[String: Any]])?.first
            let detail = Item.text(first?["detail"], most: 300) ?? Item.text(first?["title"], most: 300)
            throw Refusal("App Store Connect answered \(status)" + (detail.map { ": \($0)" } ?? ". Ask again later"))
        }
    }
}
