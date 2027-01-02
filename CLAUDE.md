# Developing ios-dev-tools

A suite of Claude Code plugins for iOS development. Each works alone, takes no side on how an app is built, and needs only Xcode.

## Where a text goes

| The text | Where |
|---|---|
| What an agent needs to pick a tool | the tool's description and its arguments' |
| What holds for a plugin's tools together | the server's instructions: every session pays for them |
| An order of steps, a trap that shows no error, which tool for which question | the plugin's skill |
| What went wrong in one call, and the next step | that call's answer |
| How to install, use and set a plugin, for a person and for an agent | `docs/<plugin>.md` |
| Why it is built so; measurements; what was tried | `docs/design/<plugin>.md` |
| Why a change was made | the commit message |
| Why the code is so | a comment at the code |

- A skill says what to do. Give a reason, in a few words, only where the mistake shows no error. No measurements, no history, nothing
  that a tool's description or answer says already.
- Before adding a line to a skill, read the whole skill, and try to make a tool refuse or answer better instead.
- `Tests/PluginTests` holds each text to a limit in words. Shorten the text; raise a limit only on the owner's word.
- Name no project, person or device in anything that is committed.

## Building

- Read Apple's documentation before a claim (`ios-docs`, `man`, `--help`). Use Apple's own command where one does the job, and the newest way.
- Build only what Apple's tools leave out, for the newest Xcode and for iOS. A user needs nothing but Xcode and Claude Code.
- Call Apple's command-line tools and read their output; link no private framework. The one exception: `ios-docs` reads the
  documentation database Xcode keeps, in one file that checks its form and refuses when it has changed.
- No package dependencies, with two exceptions. Every MCP server is built on the protocol's own `swift-sdk`, pinned to 1.0.0; its
  version and those of what it links stand in each plugin's `THIRD-PARTY.txt`. The others are Apple's, for the plugin `xcsym`, each pinned to the release of the installed Xcode's Swift
  (`xcrun swift --version`), now 6.4.4: `swift-build` at d14e22d and `indexstore-db` at 64aa0b2 (tags `swift-6.4.4-RELEASE`), and
  `swift-syntax` 604.0.0. Change them together, with the versions in `plugins/xcsym/THIRD-PARTY.txt`.
- Every target takes the shared compiler settings at the end of `Package.swift`; a warning is an error. Mend the code, not the settings.
- A capability is one function in a library; a command and an MCP tool both call it.
- A tool that changes something answers with what it was and what it reads now, and fails when that is not what was asked.
- Commit nothing of Apple's: documentation, skills and symbol data are read or built on the user's Mac.
- Take facts from the SDK, Xcode or the device: no lists of Apple's names in the code. The one exception: the names of Apple's
  tools that change nothing (`Sources/XcodeKit/Marks.swift`), which Apple does not mark, so each is read before it is listed.
- A wait ends when a state was read; a time is its upper limit only.
- Inputs are checked in the tool, and go to Apple's commands as a list, never through a shell.
- A program keeps its files in its `CacheFolder`, and in the temporary folder only what goes with the call. A test writes in `TestFolder`.
- Nothing is uploaded, and no answer holds a secret.

## Checking

| What changed | Run |
|---|---|
| Any code | `swift test --filter <its tests>`, and `swift test` before a release |
| `DeviceKit`, the runner, the test-support files | `scripts/live-device` with `tools`, `screen` or `tests`; `scripts/live-phone` only with the phone's owner told |
| `DocsKit` · `XcodeKit` · `LanguageServerKit`, `SymbolKit` | `scripts/live-docs` · `scripts/live-xcode` · `scripts/live-lsp` |
| A plugin's manifest, hooks or skill | `claude plugin validate plugins/<name>` |

- A test is seen failing before the code that it is for is written. Never break code or data on purpose to see whether a test objects.
- A release: the version in `Sources/SuiteVersion` and each manifest, `scripts/build`, the documentation, then the commit and the push.
