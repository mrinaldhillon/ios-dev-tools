# The `swift-language-server` plugin: design

Asked for by the owner on 2026-12-29 and built that day, with the program `ios-lsp`. It is a rewrite in Swift of
`ios-kit`'s `bin/ios-kit-sourcekit-lsp` (648 lines of Python).

## The gap it fills

Claude Code's `LSP` tool answers questions about code: where a symbol is defined, who uses it, what type
it has. For Swift it needs a language server, and Xcode ships one, `sourcekit-lsp`. Used bare, that server fails a
session in four ways. Each was seen on 2026-12-29, with Claude Code 2.1.358 and Xcode 27.3 (`scripts/live-lsp --with
'xcrun sourcekit-lsp'` fails ten of the twelve steps about the `LSP` tool):

| With a bare `sourcekit-lsp` | What this plugin does |
|---|---|
| Claude Code names one folder, the project's root. A package below it is found only when one of its files is opened, and after the first answer the file has "No language service" | Names every package of the project to the server at the start |
| Claude Code does not tell the server which files changed on disk, so after an edit by the shell or git the answers are old | Watches the packages' Swift files, tells the server what changed, and has the next request wait until the server has read it |
| The server knows a package's files by their real paths. Asked about one through a symbolic link (`/tmp/…` for `/private/tmp/…`), it answers that nothing uses a symbol that is used | Names each folder and file by its real path |
| The server indexes a package for the Mac, so code inside `#if os(iOS)` has no uses, no types and no errors | In a project for the iPhone, asks for the iPhone's SDK |

## What is built

`ios-lsp serve` starts `xcrun sourcekit-lsp` and stands between it and Claude Code. Every message passes unchanged both ways,
but for these:

- **The first message, `initialize`**, gains the folders that hold a `Package.swift`: in a git repository those that
  git tracks, in submodules too, or would offer to add; elsewhere those a walk finds, eight folders deep and for five seconds at
  most. At most 64 folders are named, and the log says how many were left out.
- **`initialize` also gains `swiftPM.triple` and `swiftPM.sdk`** for an iPhone, where the project's root holds an
  `.xcodeproj` that names an iPhone SDK, unless the client set either. `IOS_LSP_PLATFORM` (`iphone`, `simulator`, `mac`)
  decides instead when it is set.
- **`initialize` gains `backgroundPreparationMode: noLazy`**, unless the client set it. By default the server prepares a module for the files
  that import it with part of the type checking left out, and then reports as missing what a macro made in another module, such as the
  conformance to `PersistentModel` that `@Model` writes. It wins over the same key in a person's own `sourcekit-lsp` configuration. On a package of 126 files the first index took 29.5 s against 29.4 s.
- **Before each request, after each save, and every two seconds while the client is silent**, the program compares the time, size
  and file number of each `.swift` file with the last look. One notice says what was created, changed or deleted. A file the
  client has open whose text on disk is another is sent whole. The next request then waits, five seconds at most, until the
  server says that it has indexed the change (`workspace/synchronize`, the server's own request; its answer is kept from
  the client).

- **A message about a file named through a link** gets the file's real path. A file opened a second time under another name with
  another text is sent whole, since the server passes over a second open.

- **An error report of the server's about a file outside every package** is emptied. The server has no build settings for such a file, an
  app target's for one, and reports modules it cannot find that the build finds. The nearest marker above the file decides: a package
  keeps the errors, an `.xcodeproj` or `.xcworkspace` clears them, none keeps them. `initialize` loses the client's ability to ask for
  errors (`textDocument.diagnostic`), if it says it has one, since the server would then not send them. `IOS_LSP_DIAGNOSTICS=all` keeps
  everything. The plugin's manifest sets `diagnostics` to `false`, so today Claude Code shows none of the server's errors, and this part
  has an effect only where that is set to `true`: with it, a package's real errors arrive and an app file's false ones do not.

Once the client has gone, the server has ten seconds to end by itself, and is then stopped, also when it reads nothing any more.

## Asking for errors

`ios-lsp issues FILE ...`, and the same as the MCP tool `issues` (`ios-lsp mcp`), give the compiler's errors and warnings in files of a
package. Claude Code's `LSP` tool has no such operation, though the server answers it (`textDocument/diagnostic`). Each question starts a
server of its own on the package's index, waits until the index is ready, asks for one file after the other, and ends the server.

- **It reaches only the agent that asks**, and tells only of the files it names, so another agent's half-written change shows only where it
  breaks one of them. `swift build` tells of the whole package, and on the Mac does not check code inside `#if os(iOS)`.
- **A file that was not checked is never called clean.** An app target's file, a file no target compiles, a package that does not load, a file
  that is gone: each is named with the reason. `swift package describe` says what a target compiles, since the server guesses settings for
  any file in a target's folder. An index that is not ready in 120 seconds, and a server that does not answer, end the question with an error.
- **A target that runs on the Mac is checked for the Mac**, also in an iPhone's project: an executable, a macro, a plugin. The answer says
  which platform was checked.
- **The tool answers only for the session's project and the worktrees of its repository.** A package can name a program that the server starts
  (`buildServer.json`), so a question about a stranger's package would run it. The command takes any file, as whoever types it decides.
- **One file is open at a time.** With 126 files opened at once Apple's server of Xcode 27.3 stopped answering; with 66 it did not.
- **`IOS_LSP_ISSUES=0` switches it off**: the command refuses, and the MCP server offers no tool.

Measured on a package of 126 files: 1 to 2 seconds for one file, 46 for all of them, about 30 more for a package's first index.
A question that is under way is not stopped when the client cancels it or goes away: it ends by itself, and the next one waits for it.
It does not take the place of a build at the end of a change: a file that was not named is not looked at.

`ios-lsp status [DIRECTORY]` prints what the server would be told of a project.

`IOS_LSP_WATCH=0` and `IOS_LSP_FOLDERS=0` switch the two parts off, to see whether a fault is the server's or this program's.

Left out of the Python program: only its check for Apple silicon, since this program is built for it alone.

**Why errors are not pushed.** Checked with two sessions that made the same faulty edit: with `diagnostics` set to `true` the error was put into
the session, with `false` it was not. Claude Code gives a language server's errors to every session and agent in the project, also those of
a half-written change that another agent is working on (the owner's decision, kept from `ios-kit`). The agent that made an edit asks for
errors itself: `issues` for a package's file, Xcode's `XcodeRefreshCodeIssuesInFile` for an app target's, `BuildProject` for the whole.

`issues` is marked as a tool that only reads, so that plan mode has it (since 0.15.0). Its index in `.build/index-build` is all it
writes in a package. Apple's server also resolves a package's dependencies, and writes `Package.resolved` when that file is missing or
behind the manifest; no setting stops it. So the package manager is asked first (`swift package --disable-automatic-resolution resolve`,
about 0.2 seconds), and where it would have to write the file, the answer is "not checked" with the command that resolves them.

## Limits

- Files of an app's own target: the server has no build settings for them, so `documentSymbol` is the one reliable answer. Naming the app's
  folder to the server does not change that. A `compile_commands.json` made from `xcodebuild -showBuildSettingsForIndex` after a
  build did, for the one file tried; it is not built in.
- One side of each `#if` is indexed. A library for the Mac alone inside an iPhone project is indexed for an iPhone too.
- An `.xcodeproj` below the project's root, or an `.xcworkspace` alone, does not make it an iPhone project: set `IOS_LSP_PLATFORM`.
- Only `.swift` files are watched. A changed C or Objective-C file of a package is not told to the server.
- A package made while the session runs is not named to the server.
- The server ignores a project's own `.sourcekit-lsp/config.json`. It has an option, `--bypass-workspace-trust`, that loads it; the
  plugin does not pass it, since such a file can come from someone else's repository.
- One server serves `.swift` in a session. Where the official `swift-lsp` plugin, or `ios-kit` before it depends on this plugin, is on
  too, one of the two is not used.

## Cost

In context: the tool `issues` (about 90 words), the server's instructions (about 90 words) and the skill's description (about 35 words) in every session, and its 320 words when it is loaded. In time: a look at 127 files
takes under a millisecond, and at 59 files not looked at before 31 ms. A look takes at most a twentieth of the time while a session is silent.

## Tests

`swift test --filter LanguageServerKitTests`: 26 tests against a made-up project and a server that stands in for Apple's. They hold the
cases of the Python program's tests, and four faults that a real session and a review found on 2026-12-29: files named through a link (the
Python program and Apple's server have that fault too), a client that goes while the server hangs, what could not be found out and was
not said, and a file that begins with a byte order mark.
`scripts/live-lsp`: the built program with Apple's server, in about 20 seconds. After an Xcode update run it also with
`--with 'xcrun sourcekit-lsp'`, which leaves out the steps about `issues`: a step that then passes is a part this program no longer needs.
