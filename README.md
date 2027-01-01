# ios-dev-tools

Claude Code plugins for iOS development. Each does one job on Apple's own developer tools, and can be
enabled alone. The plan and the decisions behind it are in [PLAN.md](PLAN.md).

**Needs:** a Mac with the current Xcode (27.3 as of this writing) and Claude Code. Nothing else is
installed: no Homebrew, no Python packages, no Node.

## The plugins

| Plugin | What it does | State |
|---|---|---|
| `device` | Simulators and paired phones, as an MCP server and the `ios-device` command: 38 tools for settings, apps and their files, notifications, logs, reading and driving an app's screen, and a recording of what was done ([design](docs/device.md)) | built; signed ad hoc |
| `xcode-bridge` | Xcode's own MCP tools for a terminal session: Xcode's background service and never Xcode.app's windows, the project's workspace opened and filled in on each call, Apple's skills copied on request and kept to the selected Xcode's build ([design](docs/xcode.md)) | built |
| `ios-docs` | Facts about Apple's APIs from the installed iOS SDK: existence, declaration, availability, members, what a release added, the new and deprecated types a change uses. Apple's guides, the HIG and Xcode's documentation, found by phrases and read offline; release notes, samples, the Style Guide and SF Symbols. An agent, `researcher`, that reads them and answers with sources; a hook that merges its search into Xcode's `DocumentationSearch` and shortens the answer ([design](docs/ios-docs.md)) | built |
| `swift-language-server` | Xcode's Swift language server for Claude Code's `LSP` tool: told of every Swift package, of each file that changed on disk, and that an iOS project's packages are for an iPhone. Compiler errors are not pushed into the session: the tool `issues` asks for those of the files an agent edited. With `IOS_LSP_APP_FILES=1` it answers for the files of an Xcode project's targets too, and keeps their index up to date for programs that read it ([design](docs/swift-language-server.md)) | built |
| `xcode-cloud` | Xcode Cloud's builds through the App Store Connect API, as an MCP server and the `ios-cloud` command: how a build went with its issues and failed tests in one answer, its artifacts, the workflows, and starting a build. Needs an API key of your team ([use and design](docs/xcode-cloud.md)) | built; not yet tried with a real key |

## Install

```
claude plugin marketplace add <this repository>
claude plugin install device@ios-dev-tools
claude plugin install ios-docs@ios-dev-tools
claude plugin install xcode-bridge@ios-dev-tools   # needs, once: sudo xcrun mcp-server enable
claude plugin install swift-language-server@ios-dev-tools   # and turn the official swift-lsp plugin off
claude plugin install xcode-cloud@ios-dev-tools   # asks for the key ID and the issuer ID of an App Store Connect API key
ios-docs update-data    # once, and after each Xcode update: about half a minute
ios-docs download-data  # the same, for release notes, samples and the Style Guide: 10 MB from Apple
```

Xcode's own agent keeps a separate Claude Code home, and a plugin installed in the terminal's is not
seen there. Install it there with the same two commands, run with
`CLAUDE_CONFIG_DIR=~/Library/Developer/Xcode/CodingAssistant/ClaudeAgentConfig`.

To try a plugin from a clone without installing it: `claude --plugin-dir plugins/device`.

A client with no shell, such as the Claude desktop app's chat, uses a plugin's MCP server directly:
its command is `plugins/device/bin/ios-device` with the argument `mcp`. To let it install and uninstall
apps, read and drive the screen, and read the log and an app's files on a phone there, set `IOS_DEVICE_PHONES` to the
phone's name in that server's environment.

The screen tools build a small UI test runner on your Mac the first time they are used, and for a phone
sign it with your Apple Development team (`ios-device team` shows which). The runner's source is in
`plugins/device/runner`.

## Layout

| Path | What is there |
|---|---|
| `Package.swift`, `Sources/`, `Tests/` | One Swift package for the whole suite. Only `ios-build-server` has a package dependency, Apple's `swift-build` |
| `Sources/ToolKit` | What every tool shares: running a command, refusing, serving MCP |
| `Sources/DeviceKit`, `Sources/ios-device` | The `device` plugin's tools, and the program that offers them |
| `Sources/DocsKit`, `Sources/ios-docs` | The `ios-docs` plugin's index, tools and guide reader, and its program |
| `Sources/XcodeKit`, `Sources/ios-xcode` | The `xcode-bridge` plugin's bridge, guard and skills copier, and its program |
| `Sources/LanguageServerKit`, `Sources/ios-lsp` | The `swift-language-server` plugin's relay to `sourcekit-lsp`, and its program |
| `Sources/ios-build-server` | The same plugin's second program: it answers for the files of an Xcode project's targets, when that is switched on |
| `Sources/XcodeCloudKit`, `Sources/ios-cloud` | The `xcode-cloud` plugin's key, requests and tools, and its program |
| `plugins/<name>/` | What Claude Code installs: the manifest, one short skill on how the tools behave (`xcode-cloud` has none), and `bin/` with the built program |
| `plugins/xcode-cloud/templates` | A script that a project may copy, to have Xcode Cloud print failed tests into the build's log |
| `plugins/device/runner` | The UI test runner the screen tools build and start on a device: source, not a built program |
| `scripts/probe` | A small app the live scripts install and drive |
| `scripts/build` | Builds the programs for release, signs them, and puts each into its plugin |

Each capability is one function. The command line and the MCP server both call it. `ios-lsp` serves one
MCP tool, `issues`: for the rest Claude Code's own `LSP` tool is its front end.

## Developing

| To | Run |
|---|---|
| Test | `swift test` |
| Run the device tools for real, on a simulator the script makes | `scripts/live-device` |
| Run them on a paired iPhone, which is told to its owner first | `scripts/live-phone <phone's name>` |
| Run the Xcode bridge for real, on a package the script makes | `scripts/live-xcode` |
| Run the documentation tools for real, on the installed SDK and Apple's documentation | `scripts/live-docs` |
| Run the language server for real, on a project the script makes | `scripts/live-lsp` |
| Build the programs into the plugins | `scripts/build` |
| Check the manifests | `claude plugin validate .` |

Tests run against stand-ins for Apple's commands, and need no simulator and no phone. The built
programs in `plugins/*/bin` are committed: rebuild and commit them with the source change they belong to.
Programs are signed ad hoc for now. Building, Developer ID signing and notarization by Xcode Cloud
come later (PLAN.md, section 5).
