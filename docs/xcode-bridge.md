# Using `xcode-bridge`

Xcode comes with about 50 tools for agents: build, test, draw a preview, run the app, read a crash, search Apple's documentation. This plugin
gives them to Claude in a terminal session. The tools are Apple's. The plugin makes sure that they work on the right project, and that they never
touch a window you have open in Xcode.

Why it is built as it is: [design/xcode-bridge.md](design/xcode-bridge.md).

## Set it up

This page names the command `ios-xcode`. In a plain terminal the command is not on your PATH: see [Running the programs](../README.md#running-the-programs).

```
sudo xcrun mcp-server enable                       # once: lets Xcode's tools run without Xcode's window
claude plugin install xcode-bridge@ios-dev-tools
ios-xcode status                                   # says what is set up, and the fix for what is not
ios-xcode skills list                              # Apple's own skills, inside your Xcode
ios-xcode skills install --all                     # copies them for Claude; an Xcode update renews the copies by itself
```

A copied skill's folder holds the file `.xcode-skills`. A folder of the same name without that file is your own skill, and is never changed.

Xcode may ask once whether this program may use it. Do not install this plugin for the Claude inside Xcode: it has the same tools already.

## What happens by itself

- At the start of a session your project is opened in Xcode's background service, which has no window.
- In a folder with an Xcode project, Claude and each of its subagents are given the text that Apple gives its own agent in Xcode, in Apple's words:
  to look up Apple's documentation, to build and check with Xcode's tools, to change only what was asked, and Apple's code style. It is read from
  the selected Xcode, so it follows an Xcode update. The two sections that hold only in Xcode's window are left out. `ios-xcode prompt --print` shows it.
- Claude does not have to say which project it means. A call that names another project is refused.
- When Claude first reads or writes a Swift file that imports SwiftUI, App Intents or Foundation Models, one sentence names Apple's skill for
  it, if you installed that skill.
- Before the first preview, simulator interaction or call that changes the project, and when a call is refused or finds no file, Claude
  loads the plugin's skill, `xcode-tools`.
- Apple's tools that only read run without a question to you. A rule of yours that denies one, or asks, still holds.

**A project that is open in Xcode's window is refused**, so that Claude never changes your scheme or your simulator. Close that window, or have Claude work
in another checkout (a Git worktree). `xcodebuild` in the shell works either way.

## What to ask Claude

| You want | Say, for example |
|---|---|
| To see a screen without running the app | "Show me the preview of ItemPage, dark and at the largest text size." |
| The tests run | "Run the tests of the Stock package." |
| A question answered by running code | "Run a snippet that prints what this formatter gives for zero." |
| The app run under the debugger | "Run it and stop where the total is computed." |

## From a terminal

| To | Run |
|---|---|
| See what is set up | `ios-xcode status` |
| Open the project in the background service, or close it there | `ios-xcode open`, `ios-xcode close` |
| Start the service afresh | `ios-xcode restart` |
| See Apple's tools, and what an Xcode update changed in them | `ios-xcode tools` |
| See Apple's text for its agent, as a session is given it | `ios-xcode prompt --print` |
| Read one of Apple's skills | `ios-xcode skills path swiftui-specialist` prints where it is |
| Take a copied skill away again | `ios-xcode skills remove localization` |
| Copy the installed skills again from the selected Xcode | `ios-xcode skills refresh` |

`open`, `close` and `restart` take `--workspace PATH`. `open` and `restart` take `--timeout SECONDS`. `open --detach` returns at once and
opens in the background.

## Which project is meant

The one `.xcworkspace` at the root of the repository, else the one `.xcodeproj` there, else the same in the working directory and each folder above it,
else a Swift package at the root. With two of a kind the plugin does not
guess: name one in `IOS_XCODE_WORKSPACE`, for example in the `env` of the project's `.claude/settings.local.json`.

## Settings

| Setting | What it does |
|---|---|
| Name Apple's skills (`apple_skills`) | On. Off: the sentence about Apple's skill is not given |
| `IOS_XCODE_WORKSPACE` in the environment | This project's workspace |
| `IOS_XCODE_GUARD=0` | Lets a call go to another project, for when you want that |
| `IOS_XCODE_WARM=0` | Does not open the project at the start of a session |
| `IOS_XCODE_HOME` | Keeps the plugin's state in another folder than `~/Library/Application Support/ios-dev-tools/xcode` |

## When something goes wrong

| What you see | What to do |
|---|---|
| A call is refused because the project is still being opened | Claude tries again after about 40 seconds. Still refused: `ios-xcode open` says why |
| "isn't approved to use Xcode" | `ios-xcode open`, and answer Xcode's question |
| "File not found in project structure" | The path is the one in Xcode's navigator, not on the disk. If all files of a package are missing: `ios-xcode restart` |
| Nothing answers after the project's folder was removed and made again | `ios-xcode close`, then `ios-xcode open` |
| A preview is blank | Its data had often not arrived yet. Claude draws it in the "interactive" mode, which waits |

## What it does not do

- It adds no tool of its own, and builds no program of yours by itself.
- The chat in the Claude desktop app has no hooks. There each call has to name its project, and nothing keeps it away from your window in Xcode.
