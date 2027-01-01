# ios-dev-tools: plan

A public suite of Claude Code plugins for iOS development. Each plugin does one job with Apple's
own developer tools underneath, and can be used alone in any project. This file is the plan for
building it out of what `ios-kit` holds today. What is built so far is said in sections 5 and 7.

Written 2026-12-24. Checked against Xcode 27.3 (27C47), Swift 6.4.4.

## 1. Goal

- A project switches on only the plugin it needs. The suite brings no process and no opinions:
  those stay in `ios-kit`. Each plugin has one short skill that says how its tools behave, so that the
  suite is enough by itself.
- Nothing to install besides Xcode and Claude Code. No Homebrew, no Python packages, no Node.
- The same tools serve a Claude Code session and a client with no shell (the Claude desktop app's
  chat), because each plugin's work is reachable as an MCP server as well as a command.

Not goals: supporting Xcode versions before the current one, platforms other than iOS on a Mac,
or replacing a tool Apple already ships.

## 2. Decisions taken

| Decision | Choice | Decided |
|---|---|---|
| Where it lives | A new repository, `ios-dev-tools`, public. `ios-kit` stays private and depends on it. | 2026-12-24 |
| Language | All Swift. No Python. | 2026-12-24 |
| Xcode support | The newest Xcode release only, stated in the README. | 2026-12-24 |
| Device scope | One plugin covers simulators and phones. | 2026-12-24 |
| Licence | MIT, in `LICENSE`. | 2026-12-25 |
| Distribution | A Claude plugin release, as today. Each plugin contains its programs already built, signed with a Developer ID and notarized by Xcode Cloud. Nothing is compiled on the user's Mac. | 2026-12-24 |

## 3. Design rules

Every plugin is held to these. A design pass (section 7) is not finished until each is answered.

1. **Apple's tool first.** Before building, read what Xcode's MCP tools, `simctl`, `devicectl`,
   `xcodebuild`, `xcrun mcpbridge` and Apple's own skills already do. Build only the gap, and write
   down what the gap is.
2. **Public interfaces only.** Call Apple's command-line tools and read their JSON output. Do not
   link Apple's private frameworks (CoreSimulator, CoreDevice): they change without notice. One
   exception, taken by the owner on 2026-12-29: `ios-docs` reads Apple's guides from the database
   Xcode keeps on the Mac, whose form Apple does not document. One file knows that form, checks it,
   and refuses in plain words when it has changed.
3. **No package dependencies.** Foundation and Apple's frameworks only, so a build works offline
   and there is nothing to audit. This rules out the MCP Swift SDK and swift-argument-parser: the
   MCP stdio transport is small enough to write once (the Python one in `ios-kit` is 60 lines). One
   exception, taken by the owner on 2026-12-30: `ios-build-server`, which answers for the files of app
   targets, is built with Apple's own `swift-build`, pinned to a release. The first version ran a test
   tool that Xcode ships beside its index: each question cost a second more, and it built packages twice.
4. **One implementation, two front ends.** Each capability is a function in a library. A command
   and an MCP tool both call it, so a person in a terminal and a model get the same behaviour.
5. **A tool that refuses beats a rule.** Inputs are validated in the tool and passed to Apple's
   commands as separate arguments, never through a shell. What cannot be undone needs a second,
   deliberate step (as `erase` and `delete` do today: only a simulator that is shut down).
6. **Say what happened.** A tool that changes something answers with what it was and what it reads
   now, and is an error when the two do not match what was asked.
7. **Small in context.** A plugin's skills, hook text and tool descriptions are paid for by every
   session that enables it. Each design states its cost in words.
8. **No Apple text in the repository.** Documentation, skills and symbol data are read or built on
   the user's Mac from their own Xcode. Nothing of Apple's is committed.
9. **Tested without a device.** Each tool has tests that run against stand-ins for Apple's
   commands, in Swift Testing. Runs on a real simulator or phone are a separate, named check.

## 4. The plugins

### `xcode`

**Job.** Make Xcode's own MCP server dependable for an agent: in the headless service,
the project's workspace opened and warm, calls kept on this project.

| Piece | What it does | From `ios-kit` |
|---|---|---|
| Bridge | Starts Apple's `mcpbridge` on the headless service; declared as the plugin's MCP server | `bin/xcode-mcpbridge` |
| Workspace | Finds the project's workspace (also a Swift package folder, which `ios-kit` does not find today) and opens it headless | `bin/xcode-headless`, `lib/ios-kit-workspace.sh` |
| Guard | A hook that fills in the workspace on a call that names none, and refuses one aimed at another project | `bin/xcode-workspace-guard` |
| Apple's skills | Copies Apple's skills out of the user's Xcode into their skills folder | `bin/xcode-skills` |

Apple's tools underneath: `xcrun mcpbridge`, `xcrun mcp-server`, `xcrun agent plugin path`.
Depends on: nothing.

Open design questions:
- Xcode approves the program that starts `mcpbridge` by its code signature. The shipped
  program carries the suite's Developer ID signature, the same on every Mac. Confirm that Xcode's
  approval then holds across plugin updates, so that `ios-kit`'s step of signing a local
  `xcode-agent` with the user's own identity is no longer needed.
- The guard runs before every Xcode call. A compiled binary should start faster than today's
  Python (about 30 ms): measure it.
- Whether Xcode Cloud belongs here (section 6).

### `device`

**Job.** One server for simulators and phones: find them, read and change their settings, manage
their apps, and see what happened.

| Tool group | Simulator | Phone |
|---|---|---|
| `list` | yes | yes (paired phones) |
| Settings: `get`, `set` | yes | yes |
| `screenshot` | yes | to design |
| Apps: `apps`, `install`, `uninstall`, `launch`, `terminate` | yes | yes |
| `open_url`, `log` | yes | to design |
| `privacy`, `status_bar`, `location` | yes | no: Apple offers these for simulators only |
| Power and lifecycle: `boot`, `shutdown`, `restart`, `create`, `erase`, `delete`, `models` | yes | no: a phone has none of these |

Apple's tools underneath: `devicectl` for everything it reaches on both kinds (settings were
confirmed on a simulator with Xcode 27.3, and `ios-kit` uses the same commands on a phone);
`simctl` for what only a simulator has.
From `ios-kit`: `bin/simulator-mcp` (the whole tool list above, simulator side), and the settings
and device-finding parts of `bin/app-walk`.
Depends on: nothing.

Open design questions:
- A phone is someone's real device. Which tools need a stronger guard there than on a simulator
  (uninstalling an app removes real data), and should a phone have to be named in the project's
  settings before any tool will touch it?
- How a tool says "not on a phone" so that a model does not retry it.
- Screenshot and log on a phone: which public `devicectl` command provides each. Not yet checked.
- **Driving the screen is built here** (0.5.0, 2026-12-27; first planned with `ui-proof`, then
  built ahead of it on the owner's word). `device` provides the underlying functions: `elements`,
  `tap`, `type`, `swipe` and `press`, the same on a simulator and a phone, through a UI test runner
  on XCUIAutomation that the plugin builds on the user's Mac with `xcodebuild` and signs with their
  team for a phone. `ui-proof` is to be built on them.

### `apple-docs`

**Job.** Answer questions about Apple's APIs and guidelines from the documentation that matches
the installed Xcode: whether a symbol exists, its signature and availability, what changed, the
Human Interface Guidelines.

From `ios-kit`: `bin/apple-docs`, `apple-docs-build`, `apple-docs-sync`, `sf-symbols-check`,
`lib/apple_doc*.py`, the `apple-docs` skill. This is the largest port: about 5,000 lines.
Apple's tools and frameworks underneath: the documentation and SDK inside Xcode, SQLite (ships
with macOS) for the index and full-text search.
Depends on: nothing.

Open design questions:
- **Search by meaning.** Today it needs Ollama and numpy. The Apple-only candidate is the
  NaturalLanguage framework's embeddings. `ios-kit` has a benchmark with recorded baselines
  (`bin/apple-docs-bench`): run the candidate against it. If it scores clearly worse, ship
  full-text search only and say so, rather than keep a third-party model.
- Xcode's MCP server already has a `DocumentationSearch` tool. State exactly what `apple-docs`
  answers that it does not, and drop whatever overlaps.
- Build time and disk size of the local index, and when it is rebuilt after an Xcode update.

### `ui-proof`

**Job.** Walk an app one step at a time and keep the evidence, where Xcode's own tools stop: on a
phone, and where a walk must be repeatable and compared with an earlier one.

From `ios-kit`: `bin/app-walk` (4,671 lines), `bin/app-walk-mcp`, `bin/xcode-app`, `bin/picdiff`,
`share/walk-runner`, `share/test-support`, the `ui-prover` agent and `prove-ui-change` skill.
Apple's tools and frameworks underneath: XCUIAutomation for the runner, Xcode's
`DeviceInteraction` tools on a simulator, CoreGraphics for comparing screenshots.
Depends on: `xcode`, `device`. The interaction functions it needs live in `device`, and are built
(0.5.0).

Open design questions:
- How much of `app-walk` survives. Settings, device finding and app install move to `device`. On a
  simulator, Xcode's `DeviceInteraction` tools already step through a UI. The pass must name what
  is left that Apple does not do, and port only that.
- The test host for phone walks is generated by `xcodegen` today. Replace it with a project kept
  in the repository, or a Swift package if a UI test can be hosted from one.
- The agent and the skill carry opinions about what counts as proof. Decide which part is a
  neutral tool and belongs here, and which stays in `ios-kit`.

## 5. Repository layout and distribution

Proposed, and to be settled by the experiment in phase 0:

```
ios-dev-tools/
  .claude-plugin/marketplace.json     one marketplace, one entry per plugin
  plugins/xcode/                      .claude-plugin/plugin.json, skills, hooks, its Swift package
  plugins/device/
  plugins/apple-docs/
  plugins/ui-proof/
  Shared/                             Swift sources every plugin uses: MCP transport, running a
                                      command, argument checks
  Tests/
```

Three facts from Claude Code's plugin documentation shape this:
- One marketplace can list several plugins in subfolders of one repository.
- A plugin declares `dependencies`, and they install automatically.
- An installed plugin is a copy of its own folder. Files outside it are not there, except that a
  symbolic link to elsewhere in the same marketplace is copied in. The documentation shows this
  only for a sibling plugin, so a link to a shared folder at the root is unproven.

What phase 0 has to answer:
1. **Shared code.** Does a symbolic link from each plugin to `Shared/` survive installation? If
   not: build one binary from the marketplace's full clone and have each plugin call it, or keep
   a copy of the shared sources in each plugin, written by a script and checked in CI.
2. **From Xcode Cloud into the plugin.** Xcode Cloud reads the repository on GitHub and can start
   a build on a push or a tag. It does not write back: a notarized build stays in its artifacts
   for 30 days, and Apple's documentation names Xcode, App Store Connect and the App Store Connect
   API as the ways to fetch it. So a release has a step that fetches the artifact and commits it
   into each plugin's `bin`. Try it end to end with one trivial tool, and settle:
   - Who runs that step: a release command on the owner's Mac, or a GitHub workflow holding an
     App Store Connect API key.
   - Where the built programs are committed: `main`, or a release branch the marketplace points
     at, so that source history does not grow with every build.
   - Whether the notarize step accepts a command-line program or only an app. If only an app, the
     tools ship inside a small app bundle.
   - Xcode Cloud cannot build a Swift package by itself, so the repository holds an Xcode project
     that wraps the packages.
   - How a reader can check that a committed program was built from the tagged source.
3. **Chat.** claude.ai and Cowork do not install a plugin that has a `bin` folder. For the desktop
   app's chat the unit is the MCP server, so setup must be able to write the desktop app's server
   list, pointing at the built binary.
4. **Versions.** One version number for all plugins, released together, unless phase 0 shows a
   reason for separate ones.

### What phase 0 found (2026-12-25)

Tried with the `device` plugin and one tool, `list`, on Xcode 27.3.

- **Shared code: settled.** Because a plugin ships a built program, no Swift source has to be
  inside a plugin's folder. All source is one package at the repository's root, with the shared
  code as the `ToolKit` target. A plugin's folder holds its manifest and `bin/`. The layout above
  is replaced by the one in the README, and the symbolic-link question no longer arises.
- **One program a plugin.** `ios-device <tool>` runs one tool, and `ios-device mcp` serves the
  same tools. The built program is 127 KB.
- **Built on this Mac for now.** `scripts/build` builds for Apple silicon, signs and copies the
  program into the plugin. This Mac has no Developer ID identity, only an Apple Development one,
  so the programs are signed ad hoc until Xcode Cloud does it.
- **Loads as a plugin.** `claude --plugin-dir plugins/device mcp list` shows the server
  connected. Installed from the marketplace on GitHub into Xcode's agent home on 2026-12-25, with
  the built program in the plugin's cache: the release path works without a build on that side.
- **`devicectl list devices` reports simulators and phones in one answer**, told apart by
  `hardwareProperties.reality`. `list` needs nothing from `simctl`.
- **Committed on `main`.** While the repository is private the built programs are committed
  beside the source. Whether a release branch is better is still open.
- **Not done:** Xcode Cloud, notarization, a CI run, and writing the desktop app's server list.

### Phase 1, `device`: where it stands (2026-12-25)

Built: 37 tools in Swift, working on simulators and, where a phone can do it, on a paired phone:
the 21 of `ios-kit`'s simulator server, `orientation`, and since 0.5.0 (2026-12-27) the screen
tools (`elements`, `tap`, `type`, `swipe`, `press`, `stop_runner`), a launch that answers with the
app's console, a phone's log, and a signed install on a phone; and since 0.18.0 (2027-01-01)
`scroll_to`, `wait_for`, `adjust`, `pinch`, `app_files`, `pasteboard`, `send_push`, `add_media` and
`biometrics`, which `ui-proof` needs and every app's work does too. The results are in `docs/device.md`.
Left: Developer ID signing; and replacing `ios-kit`'s `bin/simulator-mcp`, its phone server and the
desktop app's `simulator` entry with this program.

### Phase 3, the documentation plugin: where it stands (2026-12-25)

Taken before phase 2 on the owner's word, and renamed `ios-docs`. Decided: no search by meaning,
which Xcode's `DocumentationSearch` does; facts from the SDK first; guides and the HIG after a
measurement of real use. Built: the index of the whole iOS SDK and seven tools, and since 0.7.0
(2026-12-29) the reading of guides, the HIG and Xcode's documentation, and since 0.8.0 `check-changes` (then named `owed`), the new and
deprecated types a change uses. The owner decided the same day that the plugin is to be complete in itself, so
0.11.0 finds guides too (`search-guides`), 0.12.0 gives every tool and option one name that says what it does, 0.13.0 adds release notes, samples, the
Style Guide and SF Symbols, 0.14.0 takes one question through every look-up (`look-up`, a hook on `DocumentationSearch`, and the agent
`researcher`), and what an update changed is to follow from `ios-kit`.
The design and the measurements are in `docs/ios-docs.md`.

### Phase 2, the Xcode plugin: where it stands (2026-12-27)

Built as the plugin `xcode-bridge` with the program `ios-xcode`: the bridge, opening and
closing a workspace, the guard as the plugin's hook, Apple's skills, the tool list and a status
screen. The owner decided that the plugin declares the server, that a Swift package's folder is a
workspace, and that the Xcode Cloud tool stays in `ios-kit` for now. What was checked, what was
found and what is not yet known are in `docs/xcode.md`. Next is `ui-proof`.

### The language server: added (2026-12-29)

Not in the first plan. The owner asked for `ios-kit`'s wrapper of Xcode's `sourcekit-lsp` to be moved here. Built as the plugin
`swift-language-server` with the program `ios-lsp` (0.9.0), apart from `xcode-bridge` because Xcode's own agent uses the `LSP`
tool too and does not get the bridge. `ios-kit` still runs its own copy until it depends on this plugin.
The question for a file's errors, `ios-lsp issues` and the MCP tool `issues`, came with 0.10.0, with a switch to turn it off.
The files of an Xcode project's targets came with 0.16.0 (2026-12-30), off until `IOS_LSP_APP_FILES=1` is set. Since 0.17.0 their index is kept up to date for programs that read it.
The design, and what was left out, are in `docs/swift-language-server.md`.

## 6. What stays in ios-kit

`ios-kit` keeps what is a way of working, and loses what moved:

- Stays: the context, approval, turn-economy and handoff hooks; the `swift` and `using-ios-kit`
  skills; the advisor and reviewer agents; the workflows; the commands; setup and update.
- Goes: everything listed under "From `ios-kit`" in section 4, removed in the release that first
  depends on the suite's plugin for it.
- Undecided: Xcode Cloud (`bin/xcode-cloud`, 415 lines). It is a neutral tool and would move, with
  request signing done by CryptoKit. It can join `xcode` or be a fifth plugin.

## 7. Phases

Each phase ends with something that works on a Mac with only Xcode and Claude Code installed.

| Phase | What is done | Finished when |
|---|---|---|
| 0. Skeleton | The repository layout, one trivial plugin with a Swift MCP server, the Xcode Cloud build, the release step and the install path, the test runner | The four questions in section 5 are answered by trying them, and the answers are written here |
| 1. `device` | Design pass, then port `simulator-mcp` to Swift, then add phones | Every tool in the table runs on a simulator, the phone column is filled in from what was tried, and the desktop app's chat can use it |
| 2. `xcode` | Design pass, then port the bridge, workspace, guard and skills installer | A project with only this plugin gets Xcode's tools, guarded, with no hand-written settings |
| 3. `apple-docs` | Design pass including the search benchmark, then the port | It answers `ios-kit`'s benchmark at least as well as today, or the difference is stated |
| 4. `ui-proof` | Design pass that names what Apple leaves out, then the port of only that | A walk on a phone and a walk on a simulator both produce evidence, with no `xcodegen` |
| 5. `ios-kit` on top | `ios-kit` declares the suite as its dependency and deletes the moved code | A project that enables only `ios-kit` behaves as it does today |

`device` goes first because it is the smallest, has no dependencies, and proves the whole build,
release and install path, including the chat. `xcode` is second because `ui-proof` needs it.

**A design pass** produces one page for the plugin, added to this repository, before any code:
the gap it fills, its tools with their inputs and answers, what it runs underneath, its
dependencies, its context cost, its guards, and its tests. The owner reads and accepts it.

## 8. Risks

- **A rewrite, not a move.** About 21,000 lines of Python and their tests become Swift. Behaviour
  that today's tests pin down can be lost. Each port keeps the Python tool's test cases as the
  list of behaviours the Swift one must show.
- **Built programs in a public repository.** Users run programs they did not compile. The
  Developer ID signature and notarization say who built them, and the release step must make it
  checkable that they came from the tagged source. The release also depends on the owner's Apple
  Developer membership and on Xcode Cloud being available.
- **Apple moves.** `devicectl` reaching simulators is new, and Xcode's MCP tools change between
  releases. Supporting only the newest Xcode keeps this to one target, at the cost of a check and
  a release after each Xcode update.
- **Two code bases for a while.** Until phase 5, a fix may be needed in both `ios-kit` and here.
  Phases are ordered so that each moved tool is deleted from `ios-kit` as soon as it is replaced.

## 9. Decisions still open

For the owner:
1. Whether Xcode Cloud moves, and where to.
2. If Apple's embeddings score worse than today's search: accept full-text only, or keep search by
   meaning as an optional extra that needs a third-party model.
3. Whether a phone must be named in a project's settings before any tool touches it.

To check before the suite is made public:
- `ios-kit` commits a few files derived from Apple's material (`share/sweeps/*.json` with Xcode's tool schemas, `dev/apple-skill-corrections.md`). Decide for
  each whether it may be published, before anything like it is copied here.
