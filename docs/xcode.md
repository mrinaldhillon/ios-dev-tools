# The `xcode` plugin: design

Accepted by the owner on 2026-12-27 and built that day, as the plugin `xcode-bridge` with the
program `ios-xcode`. The owner's four decisions are at the end.
Read for this page: `ios-kit`'s `bin/xcode-mcpbridge`, `xcode-headless`, `xcode-workspace-guard`,
`xcode-skills`, `xcode-mcp-roster`, `share/xcode-agent.c` and `lib/ios-kit-workspace.sh` (about
1,160 lines), and the help of Apple's `xcrun mcp-server` and `xcrun mcpbridge`. Checked on Xcode 27.3.

## The gap it fills

Xcode ships an MCP server with about 50 tools: build, test, previews, diagnostics, documentation
search, driving a simulator. Apple's `xcrun mcpbridge` connects an agent to it. Used bare, the
bridge fails an agent in four ways, each seen in `ios-kit`'s use:

| With a bare `xcrun mcpbridge` | What this plugin does |
|---|---|
| It dials a running Xcode.app and waits on its approval dialog; with no Xcode.app open it finds whichever server it meets first | Starts the bridge pinned to Xcode's headless service, so Xcode.app being open or closed changes nothing |
| The project is not open in the service, and the first call fails or waits about 15 seconds | Opens the project's workspace when a session starts, in the background |
| A call must name its workspace. Left out, the service refuses and lists every open project. Naming another project's workspace answers for that project and looks right | A hook fills in this project's workspace on a call that names none, and refuses a call that names another project's |
| Apple's skills for agents reach the terminal only by loading Apple's plugin, which declares a second, bare bridge | Copies Apple's skills from the user's own Xcode into their skills folder, on request, and copies them again when the selected Xcode's build has changed |

It adds no tool of its own. The tools an agent sees are Apple's, unchanged.

## What is built

One program, `ios-xcode`. The plugin declares it as its MCP server and as its hook.

| Command | What it does | Replaces in `ios-kit` |
|---|---|---|
| `ios-xcode bridge` | Checks that headless mode is on, finds the one service process, starts the warm-up, then becomes `xcrun mcpbridge` pinned to that process. What the plugin's MCP server runs | `xcode-mcpbridge` |
| `ios-xcode open` | Opens the workspace in the service and waits until it answers. Prints its identifier. `--detach` returns at once | `xcode-headless` |
| `ios-xcode close` | Closes the workspace in the service, for every session using it. The service closes by identifier only, so the identifier is asked for first | none: new |
| `ios-xcode guard` | The hook before each Xcode tool call: fills in the workspace, or refuses another project's | `xcode-workspace-guard` |
| `ios-xcode skills list`, `install`, `remove`, `refresh`, `path` | Apple's skills, copied from `xcrun agent plugin path`, each marked with the Xcode build it came from. `bridge` starts `refresh --behind` apart from itself when a copy is from another build, so that an Xcode update needs no command; the log says what it copied | `xcode-skills` |
| `ios-xcode tools` | The tools the bridge really serves, by name | `xcode-mcp-roster` |
| `ios-xcode status` | Headless mode, the service, this project's workspace and whether it is open, the skills installed, in one screen with what to do about each fault | none: new |

### Which workspace is this project's

One rule, used by every command:

1. `IOS_XCODE_WORKSPACE`, or `--workspace`, when given.
2. Else at the repository's root: its one `.xcworkspace`, else its one `.xcodeproj`.
3. Else the same in the working directory and each folder above it, nearest first.
4. Else, new here: a `Package.swift` at the root makes the root folder the workspace. Xcode's
   service opens a Swift package's folder, which `ios-kit` does not find today and which the
   design-system project needed set by hand.
5. Two candidates of the deciding kind: none is chosen, and the refusal names the setting.

The repository's root is found by walking up to a `.git`, with no `git` command, so it also works
in a worktree. Outside a repository the working directory alone is looked at.

### What changes from `ios-kit`

- **No signed helper built on the user's Mac.** Xcode approves the program that starts the bridge
  by its code signature. `ios-kit` compiles and signs a small C program on each Mac for that.
  Here the shipped program is that program, with one signature on every Mac.
- **No list of Apple's tool names in the repository.** The guard has to know which tools take a
  workspace. `ios-kit` commits a generated list. Here the program asks the bridge once for each
  Xcode build and keeps the answer beside its other state.
- **No fallback copy of the skills.** `ios-kit` falls back to a folder Xcode unpacks in a
  temporary directory. That location is undocumented, so only `xcrun agent plugin path` is used.
- **One source of Apple's skills in each place** (decided 2026-12-27). Apple's own plugin, which
  `CLAUDE_CODE_PLUGIN_DIRS` with `xcrun agent plugin path` loads into a terminal session, brings
  its skills together with a second, bare `xcode` server and a hook. Claude Code has no setting
  that switches off one server of a plugin, and a plugin cannot point at skills outside its own
  folder. So a terminal session gets copies beside this bridge, Xcode's own agent keeps Apple's
  plugin, and a chat that reads no folder on the Mac gets an uploaded set.
- **State** in `~/Library/Application Support/ios-dev-tools/xcode/`: which workspaces the service
  has open, the last warm-up's result, the guard's log.
- **Never `sudo`.** Headless mode off is a refusal that names Apple's one-time command.
- **The guard never blocks a call because it failed itself.** Anything unexpected is logged and
  the call goes through unchanged.

## What it does not do

- Xcode's own agent has these tools natively. The plugin is not for it, and enabling it there
  would list every tool twice.
- A client without hooks, such as the desktop app's chat, gets the pinned bridge and the warm-up
  but no guard: it must name its workspace on each call.
- Left in `ios-kit`: pinning the Claude Code version Xcode's agent runs (`xcode-claude`), the
  language-server setup, and the Xcode Cloud tool. Building and installing an app for a walk
  (`xcode-app`) belongs to `ui-proof`.

## Depends on

Xcode, with headless MCP enabled once by the user. No other plugin.

## Cost in a session's context

None of its own: no skill, no instructions, no tool. Apple's about 50 tool definitions come with
the bridge, as they do with a bare one. The hook prints only when it refuses a call.

## What was checked (2026-12-27, Xcode 27.3)

- 29 tests on a made-up Mac: the workspace rule on made-up folders; the guard's decisions, and that
  a guard which fails itself lets the call through; opening, its refusals and a background open's
  result file; closing; installing, refreshing and removing skills; the status screen.
- `scripts/live-xcode`, 9 steps against the real Xcode: a made-up Swift package is found and
  opened, the bridge lists its 51 tools, the guard fills the package in, a call through the bridge
  answers for it, and it is closed.
- One real Claude Code session with only this plugin: a call to `XcodeListSchemes` that named no
  workspace answered for the project, which is the hook and the plugin's server working together.
- The guard takes 23 milliseconds for a call it leaves alone, and about 110 for one it fills in,
  since it asks the service each time whether the workspace is open.
- One review (2026-12-27): two reviewers and one checker who tried to refute them. Of 21 findings
  16 were distinct and confirmed, and all 16 are fixed in 0.4.1, each with a test seen failing
  first where a test could show it. The ones a user would have met: a named workspace that is not
  there made the guard refuse every call for good; a Swift file beside the project, in no target,
  made every open wait two minutes and fail; a workspace closed since it was remembered was never
  opened again; an Xcode named by its application's path in `DEVELOPER_DIR`, or with parentheses in
  its name, was not found; the hook did not run for a server a user had registered as `xcode`.

## What was found on the way

- **A Swift package's folder opens as a workspace**, and is listed by its folder's path.
- **A workspace whose folder is removed and made again while the service holds it open stops
  answering**: every diagnostics call fails until it is closed and opened again. This is what a
  worktree removed and added again at the same path does. `ios-xcode open` says so when it gives
  up, and `ios-xcode close` is the way out.
- **`XcodeCloseWorkspace` takes an identifier only.** A path, which every other tool accepts, is
  refused.
- **Where Xcode keeps build products is the user's Xcode setting.** With a location relative to the
  workspace, opening a project in the service makes a `DerivedData` folder in the project.

## Not yet known

- **Approval with an ad hoc signature.** Until Xcode Cloud signs the program with a Developer ID,
  it is signed ad hoc. This Mac allows every agent, so it cannot show what Xcode's approval
  dialog does with such a program on a Mac that does not. `ios-kit`'s notes say an unsigned
  program is approved for a day at a time.
- **`DocumentationSearch` is sometimes missing** from the tool list for seconds after the service
  starts. `ios-xcode tools` asks again a few times; the cause was never found.
- **Auto mode.** Claude Code's documentation says that when a hook changes an MCP call's input
  after auto mode has reviewed the call, the changed call can be denied once, and goes through
  when the agent repeats it. So a filled-in call may cost one extra round there. The guard does
  not approve calls itself: that would let through a call the user's own rules would stop.
- **A session in a worktree** was not tried live. The rule treats a worktree as a root of its own.
- **Two sessions starting at once on one workspace** rely on a file lock that was tried only with
  one process.

## What the owner decided

1. **The server is declared by the plugin**, so enabling the plugin is the whole setup and a tool
   is named `mcp__plugin_xcode-bridge_xcode__BuildProject`. The guard also runs for a server a user
   registered as `xcode`. `ios-kit`'s hooks and agents name `mcp__xcode__…` and have to learn the
   new name when `ios-kit` moves over.
2. **A Swift package's folder counts as a workspace.**
3. **The plugin is `xcode-bridge` and the program `ios-xcode`**, since "Xcode" is Apple's trademark.
4. **The Xcode Cloud tool stays in `ios-kit` for now.**
