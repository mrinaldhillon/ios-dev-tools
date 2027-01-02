# ios-dev-tools

Claude Code plugins for iOS development. Each does one job on Apple's own developer tools, and works alone.

**Needs:** a Mac with the current Xcode (27.3 as of this writing) and Claude Code. Nothing else is
installed: no Homebrew, no Python packages, no Node.

## The plugins

| Plugin | With it, Claude can | How to use it |
|---|---|---|
| `device` | try a change in the running app, on a simulator or on your iPhone: read the screen, tap, type, change the look and the text size, send a push, keep proof of each step | [docs/device.md](docs/device.md) |
| `ios-docs` | look up what Apple's APIs are in the SDK of your Xcode, what a release added, and what Apple's guides say, without the network | [docs/ios-docs.md](docs/ios-docs.md) |
| `xcode-bridge` | use Xcode's own tools from a terminal session: build, test, draw a preview, run under the debugger. It never touches a window you have open | [docs/xcode-bridge.md](docs/xcode-bridge.md) |
| `swift-language-server` | find where Swift code is declared and who uses it, and ask for the compiler's errors in the files it edited | [docs/swift-language-server.md](docs/swift-language-server.md) |

A fifth, `xcode-cloud`, reads how a build of Apple's Xcode Cloud went. It is in the repository and not offered for installation, because it was never
tried with a real key: [docs/xcode-cloud.md](docs/xcode-cloud.md).

Each page says how to set the plugin up, what to ask Claude for, how to use it from a terminal, what to do when something goes wrong, and,
where there is something, what happens by itself. Why a plugin is built as it is, with what was measured, is in [docs/design](docs/design); the plan of the whole is in [PLAN.md](PLAN.md).

**Which one does what, where two could:**

| To | Use |
|---|---|
| See a screen that has a `#Preview` | `xcode-bridge`: no need to run the app |
| See what only the running app shows, on a phone too | `device` |
| Know whether an API exists, and since when | `ios-docs` |
| Know who uses one of your own functions | `swift-language-server`; for a whole project, and before a rename, the separate plugin `xcsym` |
| Check the files just edited | `swift-language-server`'s `issues` for a package's files, and for an app target's too with `IOS_LSP_APP_FILES=1`; without it, Xcode's file check for an app's. Both take seconds |
| Check the whole change | a build, through `xcode-bridge` or `xcodebuild` |

## Install

```
claude plugin marketplace add <this repository>
claude plugin install device@ios-dev-tools       # and the others you want, by the same form
```

The pages say what else a plugin needs once. Your project needs nothing: no file of it names these plugins, and it works the same without them.

Claude inside Xcode keeps a home of its own, and does not see a plugin that is installed for the terminal. Install it there with the same two commands, run with
`CLAUDE_CONFIG_DIR=~/Library/Developer/Xcode/CodingAssistant/ClaudeAgentConfig` before them. Leave `xcode-bridge` out there: Xcode's Claude has the same tools.

A client with no shell, such as the chat of the Claude desktop app, can use a plugin's MCP server by itself: the command is the program in the
plugin's `bin` folder, such as `plugins/device/bin/ios-device`, with the argument `mcp`. What is a setting in Claude Code is a variable in that server's environment there.

To try a plugin from a clone without installing it: `claude --plugin-dir plugins/device`.

## Running the programs

In a Claude Code session, while a plugin is enabled, its program (`ios-device`, `ios-docs`, `ios-xcode` or `ios-lsp`) is on the PATH of the
shell that Claude uses. Where the name does not resolve there, the plugin's skill gives the program's full path. A plain terminal does not have
these programs on its PATH: run one there by its full path, in the `bin` folder of the installed plugin.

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
| `plugins/<name>/` | What Claude Code installs: the manifest, one short skill on how the tools behave (`xcode-cloud` has none), the hooks, and `bin/` with the built program |
| `plugins/xcode-cloud/templates` | A script that a project may copy, to have Xcode Cloud print failed tests into the build's log |
| `plugins/device/runner` | The UI test runner the screen tools build and start on a device: source, not a built program |
| `plugins/device/test-support` | The two Swift files that `ios-device support` copies into a project's test targets |
| `plugins/ios-docs/agents` | The agent `researcher` |
| `Sources/SuiteVersion` | The suite's version |
| `scripts/probe` | A small app the live scripts install and drive |
| `docs`, `docs/design` | A page on using each plugin, and one on why it is built as it is |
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
