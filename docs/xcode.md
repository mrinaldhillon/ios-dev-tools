# The `xcode` plugin: design

For the owner to accept before anything is written. Nothing of it exists here yet.
Read for this page: `ios-kit`'s `bin/xcode-mcpbridge`, `xcode-headless`, `xcode-workspace-guard`,
`xcode-skills`, `xcode-mcp-roster`, `share/xcode-agent.c` and `lib/ios-kit-workspace.sh` (about
1,160 lines), and the help of Apple's `xcrun mcp-server`. Checked on Xcode 27.3.

## The gap it fills

Xcode ships an MCP server with about 50 tools: build, test, previews, diagnostics, documentation
search, driving a simulator. Apple's `xcrun mcpbridge` connects an agent to it. Used bare, the
bridge fails an agent in four ways, each seen in `ios-kit`'s use:

| With a bare `xcrun mcpbridge` | What this plugin does |
|---|---|
| It dials a running Xcode.app and waits on its approval dialog; with no Xcode.app open it finds whichever server it meets first | Starts the bridge pinned to Xcode's headless service, so Xcode.app being open or closed changes nothing |
| The project is not open in the service, and the first call fails or waits about 15 seconds | Opens the project's workspace when a session starts, in the background |
| A call must name its workspace. Left out, the service refuses and lists every open project. Naming another project's workspace answers for that project and looks right | A hook fills in this project's workspace on a call that names none, and refuses a call that names another project's |
| Apple's skills for agents reach the terminal only by loading Apple's plugin, which declares a second, bare bridge | Copies Apple's skills from the user's own Xcode into their skills folder, on request |

It adds no tool of its own. The tools an agent sees are Apple's, unchanged.

## What is built

One program, `ios-xcode`. The plugin declares it as its MCP server and as its hook.

| Command | What it does | Replaces in `ios-kit` |
|---|---|---|
| `ios-xcode bridge` | Checks that headless mode is on, finds the one service process, starts the warm-up, then becomes `xcrun mcpbridge` pinned to that process. What the plugin's MCP server runs | `xcode-mcpbridge` |
| `ios-xcode open` | Opens the workspace in the service and waits until it answers. Prints its identifier. `--detach` returns at once | `xcode-headless` |
| `ios-xcode guard` | The hook before each Xcode tool call: fills in the workspace, or refuses another project's | `xcode-workspace-guard` |
| `ios-xcode skills list`, `install`, `remove`, `refresh`, `path` | Apple's skills, copied from `xcrun agent plugin path`, each marked with the Xcode build it came from | `xcode-skills` |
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

## Tests

- About ten for each of: the workspace rule, on made-up folders; the guard's five decisions,
  against a stand-in for the bridge; the bridge's refusals; installing and removing skills from a
  made-up payload.
- `scripts/live-xcode`: on a tiny made-up Swift package, start the bridge, open the package, list
  the tools, and make one call that the guard fills in.
- The guard runs before every Xcode call, so its time is measured. `ios-kit`'s Python takes
  about 30 milliseconds to start.

## Not yet known

- **Approval with an ad hoc signature.** Until Xcode Cloud signs the program with a Developer ID,
  it is signed ad hoc. This Mac allows every agent, so it cannot show what Xcode's approval
  dialog does with such a program on a Mac that does not. `ios-kit`'s notes say an unsigned
  program is approved for a day at a time.
- **`DocumentationSearch` is sometimes missing** from the tool list for seconds after the service
  starts. `ios-kit` retries; the cause was never found.

## What the owner decides

1. **The server's name, and so every tool's name.** A server a plugin declares gives tools named
   `mcp__plugin_xcode_xcode__BuildProject`. `ios-kit` instead registers the bridge for the user
   under the name `xcode`, which gives `mcp__xcode__BuildProject`, the name Apple's own
   instructions and `ios-kit`'s hooks and agents use. Declared by the plugin, enabling the plugin
   is all the setup there is. Registered for the user, names stay as they are and a setup step is
   needed. Proposed: declared by the plugin, with `ios-kit` taught both names when it moves over.
2. **A Swift package folder as a workspace** (rule 4 above). Proposed: yes.
3. **The plugin's name.** `xcode` is short and is Apple's trademark. `xcode-bridge` says what it
   is. Proposed: `xcode-bridge` for the plugin, `ios-xcode` for the program.
4. **The Xcode Cloud tool** stays in `ios-kit` for now. Proposed: yes.
