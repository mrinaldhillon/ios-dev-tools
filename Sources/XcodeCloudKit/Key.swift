import CryptoKit
public import Foundation
import ToolKit

/// Which App Store Connect API key is used, and where its file is looked for.
public struct KeySettings: Sendable {
    let keyID: String, issuerID: String
    /// The folders that Apple's `altool --help` names, in its order, each with what a shell calls it.
    let folders: [(path: String, spelled: String)]

    public init(keyID: String, issuerID: String, environment: [String: String], home: String = NSHomeDirectory(),
                current: String = FileManager.default.currentDirectoryPath) {
        self.keyID = keyID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.issuerID = issuerID.trimmingCharacters(in: .whitespacesAndNewlines)
        folders = [(current + "/private_keys", "./private_keys")]
            + ["private_keys", ".private_keys", ".appstoreconnect/private_keys"].map { ("\(home)/\($0)", "~/\($0)") }
            + (environment["API_PRIVATE_KEYS_DIR"].map { [($0, "\"$API_PRIVATE_KEYS_DIR\"")] } ?? [])
    }

    /// A text without the key's identifiers and without anything of a token's form. Every answer and every refusal goes through this.
    func hidden(in text: String) -> String {
        var text = text.replacing(/eyJ[\w-]+\.[\w-]+\.[\w-]+/, with: "(hidden)")
        for identifier in [keyID, issuerID] where identifier.count > 5 {
            text = text.replacingOccurrences(of: identifier, with: "(hidden)", options: .caseInsensitive)
        }
        return text
    }

    /// Reads the key. A refusal names neither identifier.
    func key() throws -> APIKey {
        guard !keyID.isEmpty, !issuerID.isEmpty else {
            throw Refusal("no App Store Connect API key is set up. Ask the user to put the key ID and the issuer ID in the plugin's settings "
                + "(/plugin configure xcode-cloud@ios-dev-tools), or for the shell in IOS_CLOUD_KEY_ID and IOS_CLOUD_ISSUER_ID")
        }
        guard keyID.wholeMatch(of: /[A-Za-z0-9]+/) != nil else { throw Refusal("the key ID in the settings has other characters than letters and digits") }
        guard UUID(uuidString: issuerID) != nil else {
            throw Refusal("the issuer ID in the settings is not of the form that App Store Connect shows above the list of keys, such as 57246542-96fe-1a63-e053-0824d011072a")
        }
        for (folder, spelled) in folders {
            let file = "\(folder)/AuthKey_\(keyID).p8"
            guard let about = try? FileManager.default.attributesOfItem(atPath: URL(fileURLWithPath: file).resolvingSymlinksInPath().path) else { continue }
            guard about[.type] as? FileAttributeType == .typeRegular, let size = about[.size] as? Int, size < 1 << 14, let mode = about[.posixPermissions] as? Int else {
                throw Refusal("AuthKey_<key ID>.p8 in \(spelled) is not a key file")
            }
            guard mode & 0o077 == 0 else { throw Refusal("the key file can be read by others on this Mac. Run: chmod 600 \(spelled)/AuthKey_*.p8") }
            guard let pem = try? String(contentsOfFile: file, encoding: .utf8), let key = try? P256.Signing.PrivateKey(pemRepresentation: pem) else {
                throw Refusal("the key file holds no private key as App Store Connect gives it. Apple lets a key be downloaded once: make a new one there")
            }
            return APIKey(keyID: keyID, issuerID: issuerID, key: key)
        }
        throw Refusal("no file AuthKey_<key ID>.p8 in ~/.appstoreconnect/private_keys, nor in the other folders altool looks in "
            + "(./private_keys, ~/private_keys, ~/.private_keys, $API_PRIVATE_KEYS_DIR). Ask the user to put the key there, and to chmod 600 it")
    }
}

/// A team's key, and the tokens signed with it.
struct APIKey {
    let keyID: String, issuerID: String, key: P256.Signing.PrivateKey

    /// A token for one request. Apple calls two minutes appropriate for that. A `scope` lets it do that request alone; Apple has one for GET only.
    func token(scope: String?) throws -> String {
        let now = Int(Date().timeIntervalSince1970)
        var claims: [String: Any] = ["iss": issuerID, "iat": now, "exp": now + 120, "aud": "appstoreconnect-v1"]
        if let scope { claims["scope"] = [scope] }
        func part(_ data: Data) -> String { data.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "") }
        func part(_ object: [String: Any]) throws -> String {
            part(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
        }
        let text = try part(["alg": "ES256", "kid": keyID, "typ": "JWT"]) + "." + part(claims)
        return text + "." + part(try key.signature(for: Data(text.utf8)).rawRepresentation)
    }
}
