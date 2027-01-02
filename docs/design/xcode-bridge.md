# The `xcode-bridge` plugin: design

How to use it: [../xcode-bridge.md](../xcode-bridge.md).

Accepted by the owner on 2026-12-27 and built that day, as the plugin `xcode-bridge` with the
program `ios-xcode`. The owner's four decisions are at the end.
Read for this page: an earlier tool's `xcode-mcpbridge`, `xcode-headless`, `xcode-workspace-guard`,
`xcode-skills`, `xcode-mcp-roster`, its signed helper and its workspace script (about
1,160 lines), and the help of Apple's `xcrun mcp-server` and `xcrun mcpbridge`. Checked on Xcode 27.3.

## The gap it fills

Xcode ships an MCP server with about 50 tools: build, test, previews, diagnostics, documentation
search, driving a simulator. Apple's `xcrun mcpbridge` connects an agent to it. Used bare, the
bridge fails an agent in five ways, each seen in use:

| With a bare `xcrun mcpbridge` | What this plugin does |
|---|---|
| It lists the windows of a running Xcode.app beside the service's own workspaces, so an agent can build in the user's window, or change its scheme | Keeps every call away from Xcode.app's windows, and says so when this project is open there |
| The project is not open in the service, and the first call fails or waits about 15 seconds | Opens the project's workspace when a session starts, in the background |
| A call must name its workspace. Left out, the service refuses and lists every open project. Naming another project's workspace answers for that project and looks right | A hook fills in this project's workspace on a call that names none, and refuses a call that names another project's |
| Apple's skills for agents reach the terminal only by loading Apple's plugin, which declares a second, bare bridge | Copies Apple's skills from the user's own Xcode into their skills folder, on request, and copies them again when the selected Xcode's build has changed |
| A package opened by itself is lost, without a word, from the workspace that holds it: previews and diagnostics then answer "File not found in project structure" | Refuses that open, checks on each open of its own that the workspace has its packages, and has a command that starts the service afresh |

It adds no tool of its own. The tools an agent sees are Apple's. Those that only read are marked so, and run without a question to the user.

## What is built

One program, `ios-xcode`. The plugin declares it as its MCP server and as its hook.

| Command | What it does | Replaces in the earlier tool |
|---|---|---|
| `ios-xcode bridge` | Checks that headless mode is on, starts the warm-up, then becomes `xcrun mcpbridge`, or stays as its parent. What the plugin's MCP server runs | `xcode-mcpbridge` |
| `ios-xcode open` | Opens the workspace in the service and waits until it answers. Prints its identifier. `--detach` returns at once. Refuses a workspace that Xcode.app has open | `xcode-headless` |
| `ios-xcode close` | Closes the workspace in the service, for every session using it. The service closes by identifier only, so the identifier is asked for first | none: new |
| `ios-xcode restart` | Stops the service and opens the workspace in a new one, for a service that lost a package. Names the other projects it closed. Sessions need no reconnecting | none: new |
| `ios-xcode guard` | The hook before each Xcode tool call: fills in the workspace, or refuses another project's, one that Xcode.app has open, and the two opens that break this project's. After a call that did not find a file, it says how Xcode spells it, or that the package is lost | `xcode-workspace-guard` |
| `ios-xcode skills list`, `install`, `remove`, `refresh`, `path` | Apple's skills, copied from `xcrun agent plugin path`, each marked with the Xcode build it came from. `bridge` starts `refresh --behind` apart from itself when a copy is from another build, so that an Xcode update needs no command; the log says what it copied | `xcode-skills` |
| `ios-xcode hint` | The hook that names Apple's skill for what a Swift file imports | none: new |
| `ios-xcode prompt` | The hook at the start of a session and of each subagent, which gives Apple's prompt for its agent. `--print` shows it | none: new |
| `ios-xcode tools` | The tools the bridge really serves, by name | `xcode-mcp-roster` |
| `ios-xcode status` | Headless mode, the service, this project's workspace and whether it is open, the skills installed, in one screen with what to do about each fault | none: new |

### Which workspace is this project's

One rule, used by every command:

1. `IOS_XCODE_WORKSPACE`, or `--workspace`, when given.
2. Else at the repository's root: its one `.xcworkspace`, else its one `.xcodeproj`.
3. Else the same in the working directory and each folder above it, nearest first.
4. Else, new here: a `Package.swift` at the root makes the root folder the workspace. Xcode's
   service opens a Swift package's folder, which the earlier tool did not find.
5. Two candidates of the deciding kind: none is chosen, and the refusal names the setting.

The repository's root is found by walking up to a `.git`, with no `git` command, so it also works
in a worktree. Outside a repository the working directory alone is looked at.

### What changes from the earlier tool

- **No signed helper built on the user's Mac.** Xcode approves the program that starts the bridge
  by its code signature. The earlier tool compiles and signs a small C program on each Mac for that.
  Here nothing is built for it: started by a signed program such as Claude Code, `ios-xcode` becomes the bridge and that program is the one
  approved; started by a shell or a script, it stays as the bridge's parent and is itself the one approved. It is signed ad hoc for now
  (see "Not yet known").
- **No list of Apple's tool names in the repository.** The guard has to know which tools take a
  workspace. The earlier tool commits a generated list. Here the program asks the bridge once for each
  Xcode build and keeps the answer beside its other state. Which tools only read, no answer of the bridge says:
  that is a list here since 0.15.0 (next point).
- **The bridge's introduction is added to** (since 0.15.0). Claude Code refuses a tool in plan mode unless the server marks it as
  one that only reads (`readOnlyHint`), and Apple marks none. A second process of this program stands between the bridge and the
  session's end of standard output. It marks the 22 of Apple's 51 tools that change nothing, and adds to Apple's instructions that the plugin
  opens the project, since Apple's say that the session has to. Every other message passes byte for byte. The first process
  still becomes the bridge, or its parent, so the program that Xcode is asked to approve is the same. A new tool of Apple's is not marked until
  `readingTools` in `Marks.swift` has it.
- **A reading tool runs without a question** (since 0.21.0). The guard answers "allow" for the tools in `readingTools` and for no other. A
  "deny" or an "ask" among the user's own rules still wins, as Claude Code documents for a hook's answer.
- **Apple's skill is named where it is needed** (since 0.21.0). A hook (`ios-xcode hint`) reads what a Swift file imports, and the first time an
  agent reads or writes one it names the installed skill that Apple calls after that framework. In trial sessions agents read whole
  projects with the shell and not with `Read`, so it also looks at what a shell command printed.
- **Copied skills are mended.** Apple writes them for Xcode's own agent, and some name tools by names that a terminal session does not have. The
  copy gets the right ones (`Skills.swift`), and the bridge does the same with its tools' descriptions.
- **No fallback copy of the skills.** The earlier tool falls back to a folder Xcode unpacks in a
  temporary directory. That location is undocumented, so only `xcrun agent plugin path` is used.
- **One source of Apple's skills in each place** (decided 2026-12-27). Apple's own plugin, which
  `CLAUDE_CODE_PLUGIN_DIRS` with `xcrun agent plugin path` loads into a terminal session, brings
  its skills together with a second, bare `xcode` server and a hook. Claude Code has no setting
  that switches off one server of a plugin, and a plugin cannot point at skills outside its own
  folder. So a terminal session gets copies beside this bridge, Xcode's own agent keeps Apple's
  plugin, and a chat that reads no folder on the Mac gets an uploaded set.
- **State** in `~/Library/Application Support/ios-dev-tools/xcode/`: which workspaces the service
  has open, the last warm-up's result, the guard's log.
- **The bridge is not pinned to one process** (since 0.5.1). The earlier tool pins it, since an older Xcode's
  bare bridge attached to whichever server it met first. On 27.3 it reaches the service and starts
  it when none runs. A pinned bridge is dead for good once the service has started again, and it
  cannot tell what Xcode.app has open.
- **Nothing is shared with Xcode.app** (decided by the owner 2026-12-27). A scheme or a simulator
  that an agent picks would change in the user's window, and the user's choices would change the
  agent's answers. A project open in Xcode.app is therefore refused, with the way out: close its
  window, work in another checkout, or use `xcodebuild` or `swift` in the shell.
- **Never `sudo`.** Headless mode off is a refusal that names Apple's one-time command.
- **An invented identifier goes to this project, and the answer says so.** Apple's description of the
  argument gives "workspace1" as an example, and sessions pass it. A value that is a path in any spelling
  is another thing: it is held to the project as a whole path is.
- **The guard never blocks a call because it failed itself.** Anything unexpected is logged and
  the call goes through unchanged.

### Apple's prompt for its agent

Xcode adds a text to the system prompt of its own agent (`AgentSystemPromptAddition.idechatprompttemplate` in the chat framework). A hook at the
start of a session and of each subagent gives a terminal session the same text, so that the two places are steered alike: every section but
"Xcode", which tells of Xcode's own file tools, and "Markdown Tables". Of Xcode's nine file tools only `XcodeRM` is served to an outside agent.
A block for one tool stays when that tool is served here; the server's name is written as the terminal's. A file that is missing, or that holds
a tag the program does not know, gives nothing and one line in `guard.log`. It goes through a hook and not the server's instructions, which
Claude Code cuts at 4,096 characters. Not on a resume: the session holds it. Apple marks nine tools to be sent whole with every session; where
the plugin opens the project, the mark comes off `XcodeListWorkspaces` and `XcodeOpenWorkspace`, as Xcode's own agent has seven.

## What it does not do

- Xcode's own agent has these tools natively. The plugin is not for it, and enabling it there
  would list every tool twice.
- A client without hooks, such as the desktop app's chat, gets the bridge and the warm-up but no
  guard: it must name its workspace on each call, and nothing keeps it from a window of Xcode.app.
- It does not choose the Claude Code version that Xcode's agent runs. Building an app from a script is
  `xcodebuild`, and putting it on a device is `device`'s `install`.

## Depends on

Xcode, with headless MCP enabled once by the user. No other plugin.

## Cost in a session's context

One skill, `xcode-tools`: its one-sentence description always, and about 410 words when it is loaded.
No tool of its own. Its instructions, about 60 words, follow Apple's; a client that has the bridge without the plugin gets Apple's alone. Apple's about 50 tool definitions come with
the bridge, as they do with a bare one. The hooks add text when they refuse
a call, and one or two sentences after a call that did not find a file. In a folder with an Xcode project they also add Apple's prompt at the
start of each session and subagent (570 words with Xcode 27.3), and they name Apple's skill in one sentence.

## What was checked (2026-12-27, Xcode 27.3)

- Tests on a made-up Mac: the workspace rule on made-up folders; the guard's decisions, and that
  a guard which fails itself lets the call through; opening, its refusals and a background open's
  result file; closing; installing, refreshing and removing skills; the status screen.
- `scripts/live-xcode`, 13 steps against the real Xcode: a made-up Swift package is found and
  opened, the bridge lists its 51 tools, the guard fills the package in, a call through the bridge
  answers for it, and it is closed; then a workspace that holds a package.
- Two real Claude Code sessions for 0.5.1: a call that named no workspace answered for the project,
  and after a call with a wrong path the agent was told the right one.
- One real Claude Code session with only this plugin: a call to `XcodeListSchemes` that named no
  workspace answered for the project, which is the hook and the plugin's server working together.
- Live on 2026-12-29, on a copy of a real workspace that holds a package: a package lost by the
  service was noticed by `open`, explained by `status` and brought back by `restart` in 8 seconds;
  three Claude Code sessions started at once with the service stopped, and each got its answer; a
  session in a git worktree got the worktree's own workspace; a session went on after the service
  was stopped under it; and a preview rendered from a terminal session.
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
- **The service cannot open a workspace that Xcode.app has open.** The bridge names the window, or
  times out after 30 seconds with "hasResolvedInitialRunDestination".
- **The first open of a workspace that holds a package times out after 30 seconds** in a service just
  started, and succeeds at once when asked again. `ios-xcode open` asks again.
- **A package opened by itself is lost from its workspace**, and closing and opening either does not
  bring it back. Only starting the service afresh does.
- **Xcode puts a group's name before a package's folder** in the path of its files: a package in a group
  `Libraries` is `Libraries/Kit/Sources/…`, whether or not the group has a folder of its own.
- **A path is not always taken for a workspace identifier.** The bridge has answered "Unknown workspace
  identifier" for the path of an open workspace, so the guard fills in the current identifier.
- **`XcodeCloseWorkspace` takes an identifier only.** A path is refused.
- **Where Xcode keeps build products is the user's Xcode setting.** With a location relative to the
  workspace, opening a project in the service makes a `DerivedData` folder in the project.

## Not yet known

- **Approval with an ad hoc signature.** Until Xcode Cloud signs the program with a Developer ID,
  it is signed ad hoc. This Mac allows every agent, so it cannot show what Xcode's approval
  dialog does with such a program on a Mac that does not. Notes from the earlier tool say an unsigned
  program is approved for a day at a time.
- **Xcode.app's own approval dialog.** The bridge also asks a running Xcode.app what it has open. On a
  Mac that does not allow every agent, Xcode.app may show its dialog for that. Not tried.
- **What a project open in the service suffers when the user then opens it in Xcode.app.** The package
  was lost that way at least once, it seems; it was not reproduced. `ios-xcode open` finds it.
- **`DocumentationSearch` is sometimes missing** from the tool list for seconds after the service
  starts. `ios-xcode tools` asks again a few times; the cause was never found.
- **Auto mode.** Claude Code's documentation says that when a hook changes an MCP call's input
  after auto mode has reviewed the call, the changed call can be denied once, and goes through
  when the agent repeats it. So a filled-in call may cost one extra round there.
- **A Mac that does not allow every agent** in Xcode's settings was not at hand, so how Xcode's
  question to the user reads from a terminal session is not known.

## What the owner decided

1. **The server is declared by the plugin**, so enabling the plugin is the whole setup and a tool
   is named `mcp__plugin_xcode-bridge_xcode__BuildProject`. The guard also runs for a server a user
   registered as `xcode`.
2. **A Swift package's folder counts as a workspace.**
3. **The plugin is `xcode-bridge` and the program `ios-xcode`**, since "Xcode" is Apple's trademark.
4. **The Xcode Cloud tool stayed with the earlier tool then.** It became the plugin `xcode-cloud` here on 2027-01-01.
