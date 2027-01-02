# Using `swift-language-server`

A language server is the program behind "jump to definition" and "show the type" in an editor. Claude Code can ask one through its `LSP` tool, and Xcode
ships one for Swift. This plugin connects the two, and keeps the server up to date while Claude edits.

Why it is built as it is: [design/swift-language-server.md](design/swift-language-server.md).

## Set it up

```
claude plugin install swift-language-server@ios-dev-tools
claude plugin disable swift-lsp@claude-plugins-official      # if you have it: only one server can answer for Swift
```

It answers for the files of your app's own targets as well as for Swift packages. For that it asks Xcode for their build settings and builds
the modules they import, which runs the project's macros and build plugins as a build does, and keeps about 120 MB a checkout and 300 MB
that all share. To switch that off for a project you would not build, set this in the `env` of the project's `.claude/settings.local.json`:

```
"IOS_LSP_APP_FILES": "0"
```

The plugin then asks Xcode how each file of the project is built, and builds the modules they import into a folder of its own: about 120 MB for each
checkout and 300 MB that all share. It runs your project's macros and build plugins, as a build does, so switch it on only for a project that you would build.

## What happens by itself

- Claude asks the server where something is declared, what type it has and who uses it, in place of searching the text.
- The server hears of every change on disk, by whatever program.
- In a project for the iPhone, packages are read as iPhone code, so what stands inside `#if os(iOS)` is found.
- **Compiler errors do not arrive by themselves.** They would reach every agent in the project, also while another one is still in the middle of an edit. The agent
  that made the edit asks for them: the tool `issues`, for the files it names.
- Before its first `LSP` call on a Swift file, and when an answer is empty or looks wrong, Claude loads the plugin's skill, `swift-lsp-tool`.
- `issues` runs without a question to you. Where a folder around a file holds `buildServer.json`, `.bsp` or `.sourcekit-lsp`, your own
  rules decide.

## From a terminal

In a plain terminal the command is not on your PATH: see [Running the programs](../README.md#running-the-programs).

| To | Run |
|---|---|
| See which packages and targets the server knows, and for which platform | `ios-lsp status` |
| Get the compiler's errors and warnings in some files, without a build | `ios-lsp issues Sources/Kit/Store.swift Sources/Kit/Item.swift` |

`issues` answers for one file in one to two seconds. It looks only at the files you name, so build once at the end of a change.

## Together with `xcsym`

`xcsym` is a separate plugin that answers questions about the whole project's symbols, such as what a rename touches. For an Xcode project this plugin
keeps the project's symbol index fresh, and `xcsym` reads it, so its answers follow an edit within a second or two. Each works without the other.

## Settings, in the environment

| Setting | What it does |
|---|---|
| `IOS_LSP_APP_FILES=0` | Answers for Swift packages only, as above |
| `IOS_LSP_PLATFORM` | `iphone`, `simulator` or `mac`, where the plugin does not find it out by itself |
| `IOS_LSP_ISSUES=0` | Takes the tool `issues` away |
| `IOS_LSP_HOME` | Keeps its folders elsewhere than `~/Library/Application Support/ios-dev-tools/lsp` |

`IOS_LSP_WATCH=0`, `IOS_LSP_FOLDERS=0` and `IOS_LSP_DIAGNOSTICS=all` switch off parts of it, to find out whether a fault is this program's or Apple's server's.

## When something goes wrong

| What you see | What to do |
|---|---|
| Empty answers in an app's own file | Run `ios-lsp status`: it says whether the project was read, and why not |
| "not checked", with a `swift package` command | The package's dependencies are not fetched: run that command |
| A use is missing | The other side of an `#if` is not read, nor is text in strings. Search the text too before you delete or rename |
| Incomplete answers in the first minute | The first index of a large package is being built |
| It takes too much disk | Delete a checkout's folder in `~/Library/Application Support/ios-dev-tools/lsp` when no session is open in it |

## What it does not do

- It reads Swift files only. For the files of an app target a project needs an `.xcodeproj`: an `.xcworkspace` by itself is not read.
- A package made while a session runs is known from the next session on.
