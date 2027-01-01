# The `swift-language-server` plugin: design

How to use it: [../swift-language-server.md](../swift-language-server.md).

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
  and file number of each `.swift` file with the last look. It tells the server first which files were made or removed, and once that is
  read, which changed: a changed file is read at once, and what it uses of a file the server does not know yet would be missing. A file the
  client has open whose text on disk is another is sent whole. The next request then waits until the server says that it has indexed
  the change (`workspace/synchronize`, the server's own request; its answer is kept from the client). Each of these waits is five seconds at most.
- **The first request of a session waits in the same way**, for the index and for what changed since the last session: without that it was answered
  with no uses at all, or with those from before (seen on 2026-12-30). While a package's first index is built, each request waits
  its five seconds. `documentSymbol` needs no index and never waits.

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
- **With the files of app targets switched on, it answers for those too**, and for the packages their project uses, from the project's index.
  Where Xcode did not describe the project, or a module was not built, the answer says so.
- **A file that was not checked is never called clean.** An app target's file, a file no target compiles, a package that does not load, a file
  that is gone: each is named with the reason. `swift package describe` says what a target compiles, since the server guesses settings for
  any file in a target's folder. An index that is not ready in 120 seconds, and a server that does not answer, end the question with an error.
- **A target that runs on the Mac is checked for the Mac**, also in an iPhone's project: an executable, a macro, a plugin. The answer says
  which platform was checked.
- **The tool answers only for the session's project and the worktrees of its repository.** A package can name a program that the server starts
  (`buildServer.json`), so a question about a stranger's package would run it. The command takes any file, as whoever types it decides.
- **A call of the tool needs no permission, except in a project that names a program for the server.** The plugin's hook allows `issues`, since
  this session's language server runs the same for the project. Where a folder around a file holds `buildServer.json`, `.bsp` or
  `.sourcekit-lsp`, the hook says nothing, and the user's own rules decide.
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

## Files of an app target

Off unless `IOS_LSP_APP_FILES=1` is set for the session. By itself Apple's server knows Swift packages only: for a file of an app target it
answers `documentSymbol` and no more. It can be told of other files by a *build server*, a program that it starts and asks which targets
there are, which files they hold and how each is compiled. Xcode ships none for its own projects, so the plugin has one,
`ios-build-server`, and `ios-lsp` names it to Apple's server.

**Where the facts come from.** `xcodebuild -dumpPIF` writes down what the project and its packages hold, in Xcode's own words, whichever
of its two project formats is used. Xcode's own build service, the one inside the installed Xcode, then answers for the compiler's arguments, and
builds the modules that files import. The plugin speaks to it with `swift-build`, the library Apple publishes for that. It is the suite's
one package dependency, and is pinned to the release that has the number of Xcode's Swift.

**One index holds the app, the packages it uses and their tests**, so a package's function shows its uses in the app. Xcode leaves a
package's tests out unless the package is listed beside the project. So the program writes a list of its own, `all.xcworkspace` in
its own folder, with the project and the local packages Xcode says it uses, and nothing else. The project's own workspace is never read.

**What is kept, and where.** In `~/Library/Application Support/ios-dev-tools/lsp` (`IOS_LSP_HOME` names another place): a folder for
each checkout and platform, and Apple's modules compiled once for all of them. Nothing is written into the project, its packages or Xcode's
DerivedData, and a build in Xcode or by `xcodebuild` can run at the same time. A checkout's folder can be deleted when no session is open in it.

**It runs the project's macros and build plugins**, as a build does. Switch it on only for a project that you would build.

### The index is kept up to date, and other programs may read it

Claude Code starts the language server only when something in a session asks it, and often nothing does. So `ios-lsp mcp`, which runs in every
session with this plugin, keeps the project's index up to date when app files are switched on (`Keeper.swift`): a language server without a
client, told of each change on disk as macOS reports it. One process keeps a checkout, and the next takes over when that one ends. After five
minutes without a change the server is ended, and started again at the next one. When it cannot be kept, because the project is gone, Xcode cannot
read it or the server dies, that is tried again after 1 second, then 2, 4 and so on up to 300, and at once when the project's file changes. Not
kept are worktrees of the project other than the one the session was started in, and packages in its folder that the project does not use.

A program that wants to know who uses what can then read the index and needs no language server, no build and no macro of the project run
by itself. What it may rely on is this, and no more. In `state.json` of the checkout's folder, which is replaced as a whole and never
half written:

| Key | What it says |
|---|---|
| `format` | `1`. With another number the rest means something else: do not use the file |
| `project` | The `.xcodeproj` by its real path. It tells which folder is a project's; the names of the folders are not to be worked out. Of two folders for one project (two platforms), the one with a living keeper is meant, else the one whose `state.json` is newer |
| `indexStorePath` | The index, in the format of Apple's `libIndexStore` |
| `keeper` | `pid`, and `since`, that process's own start in seconds since 1970 as the kernel has it (`p_starttime`). It lives when a process with both runs. Missing when nobody keeps the index, also while its process waits to try again |
| `owed` | The files that the language server still has to read, by their real paths, with the time each last changed (`st_ctime`). A file stands here before the server is told of it, and until a reading that began after its last change has ended in every target that holds it; also a file that is read again because what it calls was made after it. Missing when there is none. Without a living keeper it says nothing |

The other keys are this program's own. For who reads it:

- A file that had to be read again without a change of its own gets a new entry ("unit") beside the old one: `Old.o`, `Old~1.o`, `Old~2.o`. Of
  entries with the same main file, whose output paths differ only in `~` and a number before the extension, only the one with the latest date
  counts. The others can hold old text and still be newer than the file. The highest number says nothing: two sessions can use two of them.
- An entry that is older than its file holds the file's text from before.
- A file can be newer than its entry and not yet in `owed`: until the keeper has seen the change, and while its server starts. With a living
  keeper it is worth waiting for either, three seconds at most.
- Only read. Nothing in the folder is another program's to write.

Measured on the project below: an edited file is in the index 0.18 s after it was written, and thirty that changed at once after 1.1 s, unless one of
them takes longer to compile by itself. A reader, `xcsym`, that was asked once right after the change had its right answer after 0.35 s, and after 1.3 s
for the thirty. The keeper's four processes hold 160 to 200 MB while the server runs.

### What had to be added

Each for a fault that was seen:

| Fault | What the program does |
|---|---|
| Apple's server reads a file into the index again only when that file is newer than its entry. A call written before the function it calls stays missing, and so does what was written while the compiler read the file. Where two sessions share a checkout, one takes the other's failed reading for a good one | Notes such readings where all sessions of the checkout see them, and has those files read again once the server has read all else (`Stale.swift`) |
| A file is in two targets, and was written while both read it. Read well for the one, it was taken as read for the other too, whose entry kept the old text | Keeps such readings by file and target |
| It goes by a file's date. A file put back with its older date, as `mv` and `cp -p` do, kept the entry of the text it no longer has, in later sessions too | Compares when the file came to its place with when its entry was written, and gives such a file a new entry |
| For a file it does not know yet, Apple's server started the package manager, which built the whole package a second time, into the project. After a change of branch that took 42 s | Does not name the project's folder to the server. The same change now takes 8 s |
| Up to 25 files of a target are read in one run of the compiler, on one core. One such run held up a first index for 21 s | Tells a target in parts of 8 files |
| The compiler's driver of Xcode 27.3 crashes on several files at once from a target with an Objective-C bridging header, and none of them is in the index | Passes `-disable-bridging-pch` |

Measured on one app project with 165 Swift files in 13 targets, Xcode 27.3:

| | |
|---|---|
| First index of a checkout | 11 to 13 s, and 17 s for the first one on a Mac |
| A later session, until it answers | 1 to 3 s |
| A change to a package and to the app file that uses it, until the answer | 1.3 to 1.7 s |
| Memory of all processes | 185 to 300 MB, and steady over 30 changes |
| Disk | 120 to 210 MB a checkout, and 314 MB that all share |

Limits:

- A project whose packages from elsewhere were never resolved is not read. `status` and `issues` say so, with the command that resolves them.
- Packages from elsewhere are fetched into a checkout's folder, at the versions the project has recorded, before the first session there gets
  its first answer. How long that takes with many or large ones was not measured.
- A changed build setting is used for every new question about a file, but files that are in the index already stay there as they were
  read until they change: with another compilation condition, uses inside its `#if` are missing until then.
- Where another session changes files at the moment of a question, the first answer can lack a use. It is there 2 to 5 seconds later.
- Only Swift files are watched, as for packages. A changed Objective-C file is read again at the next start.
- A `Package.swift` of a package that the project uses gets `documentSymbol` alone.
- The configuration is `Debug` where the project has one, else its default one.
- An `.xcworkspace` without an `.xcodeproj` beside it is not read.
- For Swift packages without an app project, a call written before its function stays missing until its file changes, as described above:
  there Apple's server has no build server that could ask for it again.

## Limits

- Files of an app's own target, where the above is not switched on: the server has no build settings for them, so `documentSymbol` is the one
  reliable answer. Naming the app's folder to the server does not change that.
- One side of each `#if` is indexed. A library for the Mac alone inside an iPhone project is indexed for an iPhone too.
- An `.xcodeproj` below the project's root, or an `.xcworkspace` alone, does not make it an iPhone project: set `IOS_LSP_PLATFORM`.
- Only `.swift` files are watched. A changed C or Objective-C file of a package is not told to the server.
- A package made while the session runs is not named to the server.
- The server ignores a project's own `.sourcekit-lsp/config.json`. It has an option, `--bypass-workspace-trust`, that loads it; the
  plugin does not pass it, since such a file can come from someone else's repository.
- One server serves `.swift` in a session. Where the official `swift-lsp` plugin, or `ios-kit` before it depends on this plugin, is on
  too, one of the two is not used.

## Cost

In context: the tool `issues` (about 90 words), the server's instructions (about 90 words) and the skill's description (about 35 words) in every session, and its 400 words when it is loaded. In time: a look at 127 files
takes under a millisecond, and at 59 files not looked at before 31 ms. A look takes at most a twentieth of the time while a session is silent.

## Tests

`swift test --filter LanguageServerKitTests`: 39 tests against a made-up project, with stand-ins for Apple's server, for `xcodebuild` and for Xcode's build service. They hold the
cases of the Python program's tests, and four faults that a real session and a review found on 2026-12-29: files named through a link (the
Python program and Apple's server have that fault too), a client that goes while the server hangs, what could not be found out and was
not said, and a file that begins with a byte order mark.
`scripts/live-lsp`: the built programs with Apple's server and a real Xcode project, in about a minute. After an Xcode update run it also with
`--with 'xcrun sourcekit-lsp'`, which leaves out the steps about `issues`: a step that then passes is a part this program no longer needs.
