import Foundation
import ServerKit
import SuiteVersion
import ToolKit
import XcodeCloudKit

let environment = ProcessInfo.processInfo.environment
func setting(_ name: String) -> String { environment["IOS_CLOUD_\(name)"] ?? environment["CLAUDE_PLUGIN_OPTION_\(name)"] ?? "" }
/// The plugin's folder, which holds this program in `bin`.
let plugin = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().path ?? ""

await commandLine(
    program: "ios-cloud",
    about: "Xcode Cloud's builds, through the App Store Connect API.",
    notes: """
        IOS_CLOUD_KEY_ID      the key ID of a team's App Store Connect API key
        IOS_CLOUD_ISSUER_ID   the issuer ID shown above the list of keys
        The key's file, AuthKey_<key ID>.p8, is looked for where Apple's altool looks: ./private_keys, ~/private_keys,
        ~/.private_keys, ~/.appstoreconnect/private_keys and $API_PRIVATE_KEYS_DIR. Only its owner may read it (chmod 600).
        """,
    // A download takes minutes, and no call shares anything with another.
    server: MCPServer(
        name: "xcode-cloud", version: suiteVersion, instructions: cloudInstructions,
        tools: cloudTools(settings: KeySettings(keyID: setting("KEY_ID"), issuerID: setting("ISSUER_ID"), environment: environment),
                          template: plugin + "/templates/ci_post_xcodebuild.sh"),
        calls: .sideBySide))
