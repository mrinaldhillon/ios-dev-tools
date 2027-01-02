# The `xcsym` plugin: design

How to use it: [../xcsym.md](../xcsym.md).

It has two halves with one program. One speaks to Apple's Swift language server, for Claude Code's `LSP` tool and for `get_diagnostics`, and keeps a
project's index up to date. The other reads that index, and Xcode's, and answers who uses what. Until 0.23.2 they were two plugins,
`swift-language-server` here, with the programs `ios-lsp` and `ios-build-server`, and `xcsym` 1.4.1 in a repository of its own, whose server was built on the MCP Swift
SDK. Since 0.24.0 they are one: a session runs one server in place of two, and both halves use one definition of the record by which a
reader finds the index.

| Part | Where |
|---|---|
| The relay to Apple's server, `get_diagnostics`, the keeper, the build server's answers | `Sources/LanguageServerKit` |
| Reading the index, the queries, the rename planner, the notes of the hooks | `Sources/SymbolKit` |
| `xcsym`: `mcp`, `lsp`, `get_diagnostics`, `status`, `hook` | `Sources/xcsym` |
| `xcsym-bsp`, the build server, with a version number of its own | `Sources/xcsym-bsp` |

# The language server

## The gap it fills

Claude Code's `LSP` tool answers questions about code: where a symbol is defined, who uses it, what type
it has. For Swift it needs a language server, and Xcode ships one, `sourcekit-lsp`. Used bare, that server fails a
session in four ways. Each was seen on 2026-12-29, with Claude Code 2.1.358 and Xcode 27.3 (`scripts/live-lsp --with
'xcrun sourcekit-lsp'` fails ten of the twelve steps about the `LSP` tool):

| With a bare `sourcekit-lsp` | What `xcsym lsp` does |
|---|---|
| Claude Code names one folder, the project's root. A package below it is found only when one of its files is opened, and after the first answer the file has "No language service" | Names every package of the project to the server at the start |
| Claude Code does not tell the server which files changed on disk, so after an edit by the shell or git the answers are old | Watches the packages' Swift files, tells the server what changed, and has the next request wait until the server has read it |
| The server knows a package's files by their real paths. Asked about one through a symbolic link (`/tmp/…` for `/private/tmp/…`), it answers that nothing uses a symbol that is used | Names each folder and file by its real path |
| The server indexes a package for the Mac, so code inside `#if os(iOS)` has no uses, no types and no errors | In a project for the iPhone, asks for the iPhone's SDK |

## What is built

`xcsym lsp` starts `xcrun sourcekit-lsp` and stands between it and Claude Code. Every message passes unchanged both ways,
but for these:

- **The first message, `initialize`**, gains the folders that hold a `Package.swift`: in a git repository those that
  git tracks, in submodules too, or would offer to add; elsewhere those a walk finds, eight folders deep and for five seconds at
  most. At most 64 folders are named, and the log says how many were left out.
- **`initialize` also gains `swiftPM.triple` and `swiftPM.sdk`** for an iPhone, where the project's root holds an
  `.xcodeproj` that names an iPhone SDK, unless the client set either. `XCSYM_PLATFORM` (`iphone`, `simulator`, `mac`)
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
  errors (`textDocument.diagnostic`), if it says it has one, since the server would then not send them. `XCSYM_DIAGNOSTICS=all` keeps
  everything. The plugin's manifest sets `diagnostics` to `false`, so today Claude Code shows none of the server's errors, and this part
  has an effect only where that is set to `true`: with it, a package's real errors arrive and an app file's false ones do not.

Once the client has gone, the server has ten seconds to end by itself, and is then stopped, also when it reads nothing any more.

## Asking for errors

`xcsym get_diagnostics FILE ...`, and the same as the MCP tool `get_diagnostics` (`xcsym mcp`), give the compiler's errors and warnings in files of a
package. Claude Code's `LSP` tool has no such operation, though the server answers it (`textDocument/diagnostic`). A question starts a
server of its own on the package's index, waits until the index is ready, asks for one file after the other, and ends the server. Only where
this `xcsym mcp` [keeps the project's index](#the-index-is-kept-up-to-date-and-read-by-other-processes) and its server runs does that one
answer: its keeper, which alone speaks to it, first tells it of what changed on disk and waits until it has read that, before each file. It is
started with the same words, so the answer is the same. A file is closed again before the next is opened.

- **It reaches only the agent that asks**, and tells only of the files it names, so another agent's half-written change shows only where it
  breaks one of them. `swift build` tells of the whole package, and on the Mac does not check code inside `#if os(iOS)`.
- **It answers for the files of app targets too**, and for the packages their project uses, from the project's index.
  Where Xcode did not describe the project, or a module was not built, the answer says so.
- **A file that was not checked is never called clean.** An app target's file, a file no target compiles, a package that does not load, a file
  that is gone: each is named with the reason. `swift package describe` says what a target compiles, since the server guesses settings for
  any file in a target's folder. An index that is not ready in 120 seconds, and a server that does not answer, end the question with an error.
- **A target that runs on the Mac is checked for the Mac**, also in an iPhone's project: an executable, a macro, a plugin. The answer says
  which platform was checked.
- **The tool answers only for the session's project and the worktrees of its repository.** A package can name a program that the server starts
  (`buildServer.json`), so a question about a stranger's package would run it. The command takes any file, as whoever types it decides.
- **A call of the tool needs no permission, except in a project that names a program for the server.** The plugin's hook allows `get_diagnostics`, since
  this session's language server runs the same for the project. Where a folder around a file holds `buildServer.json`, `.bsp` or
  `.sourcekit-lsp`, the hook says nothing, and the user's own rules decide.
- **One file is open at a time.** With 126 files opened at once Apple's server of Xcode 27.3 stopped answering; with 66 it did not.
- **`XCSYM_DISABLE_GET_DIAGNOSTICS=1` switches it off**: the command refuses, and the MCP server does not offer the tool.

Measured on a package of 126 files: 1 to 2 seconds for one file, 46 for all of them, about 30 more for a package's first index.
The MCP server answers calls side by side, so a symbol tool does not wait for this one. Two calls of `get_diagnostics` go one after the other: two servers on a
package would write one index. When the client cancels a question or goes away, the server started for it
is ended; the keeper's finishes the file it is at, and is asked no other.
It does not take the place of a build at the end of a change: a file that was not named is not looked at.

`xcsym status [DIRECTORY]` prints what the server would be told of a project and, below it, what the MCP tool `status` says of its index.

`XCSYM_WATCH=0` and `XCSYM_FOLDERS=0` switch the two parts off, to see whether a fault is the server's or this program's.

Left out of the Python program: only its check for Apple silicon, since this program is built for it alone.

**Why errors are not pushed.** Checked with two sessions that made the same faulty edit: with `diagnostics` set to `true` the error was put into
the session, with `false` it was not. Claude Code gives a language server's errors to every session and agent in the project, also those of
a half-written change that another agent is working on (the owner's decision, kept from the earlier Python version). The agent that made an edit asks for
errors itself: `get_diagnostics` for a Swift file, Xcode's `XcodeRefreshCodeIssuesInFile` for another language's or a particular scheme, a build for the whole.

**The compiler's fixes** are in the server's answer already, in an issue or in its notes, so they cost no second request. Of 18 errors in 21 small files
with an agent's usual mistakes 14 had one, and of 4 warnings 3 (Xcode 27.3). None: a name that is not found, a missing import, a wrong return type, a missing `return`.

`get_diagnostics` is marked as a tool that only reads, so that plan mode has it (since 0.15.0). Its index in `.build/index-build` is all it
writes in a package. Apple's server also resolves a package's dependencies, and writes `Package.resolved` when that file is missing or
behind the manifest; no setting stops it. So the package manager is asked first (`swift package --disable-automatic-resolution resolve`,
about 0.2 seconds), and where it would have to write the file, the answer is "not checked" with the command that resolves them.

## Files of an app target

Where the session's folder holds an `.xcodeproj`. By itself Apple's server knows Swift packages only: for a file of an app target it
answers `documentSymbol` and no more. It can be told of other files by a *build server*, a program that it starts and asks which targets
there are, which files they hold and how each is compiled. Xcode ships none for its own projects, so the plugin has one,
`xcsym-bsp`, and `xcsym` names it to Apple's server.

**Where the facts come from.** `xcodebuild -dumpPIF` writes down what the project and its packages hold, in Xcode's own words, whichever
of its two project formats is used. Xcode's own build service, the one inside the installed Xcode, then answers for the compiler's arguments, and
builds the modules that files import. The plugin speaks to it with `swift-build`, the library Apple publishes for that, pinned to the
release that has the number of Xcode's Swift.

**One index holds the app, the packages it uses and their tests**, so a package's function shows its uses in the app. Xcode leaves a
package's tests out unless the package is listed beside the project. So the program writes a list of its own, `all.xcworkspace` in
its own folder, with the project and the local packages Xcode says it uses, and nothing else. The project's own workspace is never read.

**What is kept, and where.** In `~/Library/Caches/ios-dev-tools/xcsym` (`XCSYM_HOME` names another place): a folder for
each checkout and platform, and Apple's modules compiled once for all of them. Nothing is written into the project, its packages or Xcode's
DerivedData, and a build in Xcode or by `xcodebuild` can run at the same time. A checkout's folder can be deleted when no session is open in it.
At the first start after the Mac restarts all of it goes, Apple's compiled modules too, and is made again when asked for. At any start the
folders of checkouts that are gone go (`tidy`).

**It runs the project's macros and build plugins**, as a build does.

### The index is kept up to date, and read by other processes

Claude Code starts the language server only when something in a session asks it, and often nothing does. So `xcsym mcp`, which runs in every
session with this plugin, keeps the project's index up to date (`Keeper.swift`): a language server without a
client, told of each change on disk as macOS reports it. One process keeps a checkout, and the next takes over when that one ends. After five
minutes without a change the server is ended, and started again at the next one. When it cannot be kept, because the project is gone, Xcode cannot
read it or the server dies, that is tried again after 1 second, then 2, 4 and so on up to 300, and at once when the project's file changes. Not
kept are worktrees of the project other than the one the session was started in, and packages in its folder that the project does not use.

**Where the session's folder holds no Xcode project, its Swift packages are kept the same way**: the folder's own and, in a git repository, those
below it, by one language server together. Outside a repository only the folder's own, since such a folder can hold every project on a Mac. Apple's
server indexes a package by itself, into the package's `.build/index-build`, and nothing else is written there. A package whose
dependencies are not resolved is left out until they are, since Apple's server would write its `Package.resolved`. They are read for an iPhone where
they belong to a project for one, or where `XCSYM_PLATFORM` says so, else for this Mac.

**A package's first index waits for the first question.** That of this repository took 193 s and 2.15 GB, most of it for its dependencies, in every checkout
in which a session was started, also where nobody asked. So a package is kept from the first call of a symbol tool about it or about a folder above
it; `status`, `get_diagnostics` and the `LSP` tool start nothing. One whose index is on disk is kept from the session's start: it costs what changed since, or what a first index that was broken off still lacks.
The first call waits for the index as any answer waits for a changed file, 3 seconds at most, which is enough for a small package (1.5 to 1.8 s for one
of one file). After that it is answered from what is there, with a note that the index is being built and that the call is to be repeated, and where
there is nothing yet, with the files that have the word. Each call until the index is whole does the same. One process keeps each package, so that a session can have one
indexed while another session of the folder keeps its neighbour. An `.xcodeproj` is kept from the start, since its index takes seconds.

The symbol tools then read the index, in this session's process or another's, and start no language server and no build for it. In the process
that keeps it they take where it is and what is owed from the keeper in memory (`KeptHere`), and wait for its word that a file was read. What a
reader in another process may rely on is this, and no more (`KeptRecord` in `Kept.swift`, which the keeper writes through and the reader reads through). In `state.json` of the
folder of a checkout, or of a package, which is replaced as a whole and never half written:

| Key | What it says |
|---|---|
| `format` | `1`. With another number the rest means something else: do not use the file |
| `project` | The `.xcodeproj` by its real path, or of a package its `Package.swift`. It lies in the folder that the index is of; the names of the folders are not to be worked out. Of two folders for one project (two platforms), the one with a living keeper is meant, else the one whose `state.json` is newer |
| `indexStorePath` | The index, in the format of Apple's `libIndexStore` |
| `keeper` | `pid`, and `since`, that process's own start in seconds since 1970 as the kernel has it (`p_starttime`). It lives when a process with both runs. Missing when nobody keeps the index, also while its process waits to try again |
| `owed` | The files that the language server still has to read, by their real paths, with the time each last changed (`st_ctime`). A file stands here before the server is told of it, and until a reading that began after its last change has ended in every target that holds it; also a file that is read again because what it calls was made after it. Missing when there is none. Without a living keeper it says nothing |

The other keys are the build server's and the keeper's own. For who reads it:

- A file that had to be read again without a change of its own gets a new entry ("unit") beside the old one: `Old.o`, `Old~1.o`, `Old~2.o`. Of
  entries with the same main file, whose output paths differ only in `~` and a number before the extension, only the one with the latest date
  counts. The others can hold old text and still be newer than the file. The highest number says nothing: two sessions can use two of them.
- An entry that is older than its file holds the file's text from before.
- A file can be newer than its entry and not yet in `owed`: until the keeper has seen the change, and while its server starts. With a living
  keeper it is worth waiting for either, three seconds at most.
- Only read. Nothing in the folder is a reader's to write.

For the symbol tools it is one more store under the [rule for entries](#which-entries-answer):

- It is found by the project's folder, and those of packages by the folders of the packages in the one asked about. Where the folder holds several `.xcodeproj` bundles, `projectPath` must name the kept one.
- Where Xcode has no index of the project, as in a new worktree, it answers alone. So do packages' own indexes together
  where there is no Xcode project, whoever wrote them.
- While its keeper lives, an answer other than `status` waits for the files that are still to be read, 3 seconds at most. A file not read by then is named as
  changed, and not waited for again until it changes. The note on a stale file it holds names Xcode, as for Xcode's own.
- `status` says which indexes answer, and whether a language server keeps one now.

Measured on the project below: an edited file is in the index 0.18 s after it was written, and thirty that changed at once after 1.1 s, unless one of
them takes longer to compile by itself. A symbol tool that was asked once right after the change had its right answer after 0.35 s, and after 1.3 s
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

Measured on an app with 165 Swift files in 13 targets, Xcode 27.3:

| | |
|---|---|
| First index of a checkout | 11 to 13 s, and 17 s for the first one on a Mac |
| A later session, until it answers | 1 to 3 s |
| A change to a package and to the app file that uses it, until the answer | 1.3 to 1.7 s |
| Memory of all processes | 185 to 300 MB, and steady over 30 changes |
| Disk | 120 to 210 MB a checkout, and 314 MB that all share |

Limits:

- A project whose packages from elsewhere were never resolved is not read. `status` and `get_diagnostics` say so, with the command that resolves them.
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

## Limits of the language server

- Files of an app's own target whose `.xcodeproj` is in none of the session's folders: the server has no build settings for them, so `documentSymbol` is the one
  reliable answer. Naming the app's folder to the server does not change that.
- One side of each `#if` is indexed. A library for the Mac alone inside an iPhone project is indexed for an iPhone too.
- An `.xcodeproj` below the project's root, or an `.xcworkspace` alone, does not make it an iPhone project: set `XCSYM_PLATFORM`.
- Only `.swift` files are watched. A changed C or Objective-C file of a package is not told to the server.
- A package made while the session runs is not named to the server.
- The server ignores a project's own `.sourcekit-lsp/config.json`. It has an option, `--bypass-workspace-trust`, that loads it; the
  plugin does not pass it, since such a file can come from someone else's repository.
- One server serves `.swift` in a session. Where the official `swift-lsp` plugin is on too, one of the two is not used.

# The symbol tools

Xcode writes a full semantic index of a project to disk, while the project is open and on a build, under
`~/Library/Developer/Xcode/DerivedData/<Project>-<hash>/Index.noindex/DataStore/`. It knows a class from a variable and a string,
and Swift's own relations: witnesses of a protocol, extensions, `@objc` names, overrides, conformances.

The symbol tools build nothing. They read indexes others write, with Apple's [`indexstore-db`](https://github.com/swiftlang/indexstore-db), the
library SourceKit-LSP uses: Xcode's, [local packages' own](#what-the-index-does-not-cover), and [the one the keeper
writes](#the-index-is-kept-up-to-date-and-read-by-other-processes). Where an index is behind the source, the answer says so.

Most tools take a USR, the identifier by which the compiler knows a symbol across modules: `find_symbol` gives it for a name, and two modules
that both declare `User` are then told apart.

## Which entries answer

The index is made of *units*, or entries: one per compilation of a source file. A store
keeps every unit it was given — one per platform variant and target a file
was compiled for (simulator, device, macOS), and older ones beside newer
ones — and IndexStoreDB answers from every unit it has loaded. Left alone,
an edited file answers twice, once at its stale lines, and a file that was
moved away keeps answering at a path that no longer exists.

So `xcsym` chooses the units that answer. It reads each unit's main file,
module, output file and write time (indexstore-db's `IndexStore` library),
and per main file and module registers every unit at least as new as the
source; when none is, the newest; for a source that no longer exists, none.
Units without a main file (modules, precompiled headers) always answer. The
database is opened with only those units registered.

Before each query it checks the store's unit directory and the sources, and
registers, drops or re-imports the units that changed, so units Xcode writes
while a session runs are seen at the next query. One loss is accepted: code
under `#if` that only one variant compiles is missing when that variant's
unit predates the file's last edit. It is named instead of hidden (see
[Code for another platform](#code-for-another-platform)).

## Freshness

Xcode re-indexes edited files on its own while the project is open, and on
a build, in the app or with `xcodebuild` (which writes the same store,
following the same DerivedData location). A local package's own index is
re-indexed by `swift build --build-tests` in the package, or by a language
server (sourcekit-lsp): when it starts, and while it runs, for each file its
client tells it has changed. A [kept
index](#the-index-is-kept-up-to-date-and-read-by-other-processes) is brought up to date by its
language server. Until then, the
index holds a file's older lines. An answer says which files are behind, and
what re-indexes each.

A file can also be current and lack a use: it was read before the symbol it
uses was declared. `find_references` and `plan_rename` therefore read the source
of the files that the index read before it knew the symbol, and name the places
where it has no symbol of that name.

**Per file, from the index's own dates.** A file is *stale* when it changed
after the newest unit that answers for it. That holds whoever changed the
file (Claude, you, a `git checkout`), and clears as soon as Xcode writes a
newer unit, with nothing to reset between sessions.

- Every answer names the stale files it mentions:

  > ⚠️  Changed since the index last read them: UserService.swift. Their
  > lines in this answer may be off until Xcode re-indexes them (on its own
  > while the project is open, or on a build in Xcode or with xcodebuild).

  For a file only a package's own index holds (its tests, in a project
  whose Xcode scheme does not build them), the note says instead: "until
  a language server or `swift build --build-tests` in that package updates
  its index". `status` marks
  those files `(package's own index)`.

- `status` counts the stale files the index answers for and lists the first 20.
- `plan_rename` marks a range red when its file is stale
  (`file_newer_than_unit`) or when the old name no longer stands at its line
  and column (`name_not_at_range`). A row the compiler generated where the
  name is not written (a macro expansion, an implied call) is left out. A
  green range always had the old name read at it. A name that is also stored
  data is yellow at its declaration (`name_is_stored`).
- A hook (`xcsym hook start`) prints a cheap whole-project note at the start of a session
  (`SessionStart`) and of each subagent (`SubagentStart`): what the tools are
  for, and how many Swift files are newer than the newest write to Xcode's
  index or the kept one.

## Clones and worktrees

Each checkout is its own project to the index. A session answers from the
index of the project it resolved (the `projectPath` passed, or else the one in
the folder the session works in): that checkout's DerivedData store, its local packages' stores and its
kept index.

- A session started in a git worktree uses that worktree's own index once
  Xcode has one for it, or a [language server keeps
  one](#the-index-is-kept-up-to-date-and-read-by-other-processes); until then it says no index was
  found. It never borrows another checkout's index, because a
  DerivedData folder records the workspace it belongs to.
- A session that enters a worktree later (`EnterWorktree`) is answered about that one. Claude Code leaves the server, its working directory and
  `CLAUDE_PROJECT_DIR` in the checkout the session was started in, and gives the folder only where it is asked: so each call that names no project asks the client for
  its roots, and takes the first if it is a worktree of the same repository. The keeper stays with the checkout it was started in: a worktree without an index is answered
  with what makes one, and with the checkout to name instead.
- MCP has deprecated roots, and may drop them from 2027-07-28 on. A client that declares none is answered about the folder the session was started in.
- An agent with a worktree of its own shares the session's server, and its calls give the session's folder (Claude Code 2.1.358): it has to pass `projectPath`.
- `blast_radius` on a file in another checkout says so; pass that
  checkout's `projectPath` to ask its own index.

## The lookup database

IndexStoreDB builds a lookup database (LMDB) from each store: for an index the program keeps, in `lookup-database` in the checkout's folder,
and for any other store, a project's DerivedData or a package's `.build`, in `databases/<hash of the store's full path>`, which goes when the store is gone.
The hash keeps clones and worktrees of one project apart: their package
stores all end in `.build/index-build/<triple>/debug/index/store`. Each
process works in a folder of its own, `p<pid>-<random>`, named after
its operating-system process ID, so two sessions' servers never write to one
database. When a server shuts down (Claude Code closes its input, or it gets
SIGINT or SIGTERM), it closes its databases and IndexStoreDB moves each to
`saved`. The next server takes `saved` over and imports only the units that
changed, instead of building it again from the whole store. The server opens
the session's project when it starts, when there is an index to open. Folders
of processes that are no longer running are removed by IndexStoreDB at the next
open. Which units answer is decided anew by every process, so a saved database never
answers from a unit the current one did not choose.

**Why not the language server's own database,** which lies beside the store. Tried with Xcode 27.3: while the server runs, its database
is in `p<pid>-…`, and opening it read-only from another process fails ("No such file or directory"), since that looks in `saved` alone. Once the
server has ended it opens, but answers nothing for a choice of units: a read-only database takes none, and the tools need one.

**Its size.** `data.mdb` says 64 MB, which IndexStoreDB's interface gives no way to change, but it is a sparse file: a small store's takes about 3 MB of the disk.

**A package's index stays in its `.build/index-build`.** The language server's option `swiftPM.scratchPath` moves it, but one folder then serves every
package of that server: of two packages with a module of one name, the second lost its uses and was told "Cannot find 'beta' in scope".

## The outline of a file

`file_outline`, and the last line of a definition in `find_symbol` and `find_definition`, come from Apple's `swift-syntax`, which `plan_rename` reads the source with. The index
holds the place of a name only, and the language server would have to be started. Measured on the largest Swift file here, 1012 lines: 0.1 s and an
answer of 2.1 KB. The longest answer seen was 53 KB, for a file of 3062 lines that holds nearly 1400 constants: at three bytes a token, an estimate, that is some 18,000 of the 25,000 tokens that
Claude Code takes, so there is no limit and no filter to set. A definition has no last line where the parser had to guess in its declaration, or where the file has another name at that line.

## What the index does not cover

Xcode indexes what its schemes build. A Swift file outside every target it
builds has no unit: a local package's test targets, which run only under
`swift test`, are the common case. Answers cannot include uses in those
files, so `xcsym` says where they are:

- `status` lists the Swift files under the project with no unit, by
  directory.
- An answer whose name also appears in such files names them, for example
  "Uses may be missing: 'Reading' also appears in 11 Swift files the index
  has no unit for: …". A word search finds the uses there.
- `plan_rename` adds the `uses_outside_index` warning, and `blast_radius`
  says its dependents and covering tests may be missing.

### Code for another platform

A file can have a current unit for one platform and only older ones for
another: a package indexed for the Mac, then edited, then indexed for the
iPhone (a language server can do this), or an app's simulator
unit older than its device one. The older units are dropped, so code under
`#if` that only the other platform compiles is missing from answers, while
the file reads as current.

`xcsym` names such a file when a dropped platform differs from every
current one in what the file's `#if` and `#elseif` lines test: `os(…)` and
`canImport(…)` the system, `targetEnvironment(…)` simulator or device,
`arch(…)` the CPU (the `arm64e` variants count as `arm64`). A file branching
only on `os(macOS)` loses nothing when an older simulator unit is dropped
beside a current device one; a file testing `targetEnvironment(simulator)`
does. Only the project's own sources are named, not files Xcode generates
into DerivedData.

- `status` lists them: "Files whose code for another platform the index has
  not read since they changed".
- An answer whose name appears in one says "Uses may be missing: 'X' also
  appears in 1 Swift file whose code for another platform (under #if) the
  index has not read since it changed: …". A word search finds the uses.
- `plan_rename` adds the `uses_outside_index` warning.

The project's files come from `git ls-files` (tracked and unignored), or a
walk that skips hidden and vendored trees and follows no links to folders:
outside a git checkout, and in a folder that the checkout around it ignores.

**A local package's own stores are read too.** A package keeps index stores
of its own under `.build`: sourcekit-lsp's background index
(`.build/index-build/…/index/store`) and `swift build`'s. Its test targets
are indexed there. With a project root known (`projectPath`, or the
DerivedData folder's `WorkspacePath`), `xcsym` reads every such store
beside Xcode's, and applies the unit rule above across all of them: per
source file and module, the units at least as new as the file answer
whichever store holds them, so one store's older unit never answers beside
another's current one. `status` names each store it read. Xcode and SwiftPM
give the same symbol IDs (USRs) for the same module, so answers merge.

## DerivedData resolution

Finding the right `Index.noindex/DataStore` from a project path:

1. If the caller passed `indexStorePath` explicitly, use it.
2. A directory `projectPath` resolves to the `.xcworkspace` (preferred)
   or `.xcodeproj` inside it.
3. Scan Xcode's `IDECustomDerivedDataLocation`, if set, and the default
   `~/Library/Developer/Xcode/DerivedData/`. A relative custom location
   resolves, as Xcode and `xcodebuild` do, against the folder holding the
   `.xcworkspace` or `.xcodeproj`, or against a package folder itself when
   the project is a package opened without one, and holds
   an unhashed `<ProjectName>` folder; other locations hold hashed
   `<ProjectName>-*` folders. Both forms are matched.
4. Check each candidate's `info.plist` `WorkspacePath`, with symlinks
   resolved. A folder recorded for this project wins over a newer one
   recorded for another checkout (worktrees and clones share a project
   name). A folder with no record is used only if no folder matches.
   If every folder belongs to another checkout, nothing is returned
   rather than another checkout's index.
5. Among the remaining folders, pick the most recently modified.
6. If this yields no index store, use the
   [kept index](#the-index-is-kept-up-to-date-and-read-by-other-processes) of the project's folder,
   when there is one.

## What else is not in the index

- **Edits not indexed yet** — until Xcode, a package build or a language
  server has read a changed file, the index holds its older lines (see
  [Freshness](#freshness)).
- **SwiftPM packages you haven't built from their own root** — if your
  project is a workspace that references a package, make sure you've
  built *the workspace scheme* so the package's sources get indexed
  into the same DataStore.
- **Platforms you haven't built for** — if your project builds for iOS
  but you ran `swift build` from the command line (which targets
  macOS), the symbols for iOS-only code paths won't be in the index.
- **Generated code that `xcodebuild` doesn't see** — tools like SwiftGen
  and Sourcery must run before the build so their output is on disk
  when SourceKit indexes.

## The Swift patterns `plan_rename` is tested on

`Tests/SymbolKitTests/Fixtures/RenamePatterns` is one package that writes a name in
every way listed here. `RenamePatternsTests` plans a rename of each symbol it
declares, applies all the plans at once to a copy, and builds the copy with its
tests. It also checks what is refused and what is not green, with the reasons.

Of a parameter's uses the index holds only those of a name that is its label too, so its plan is read from the source (`Parameters.swift`). For the 758
such parameters of this repository both give the same 1,994 places.

The list comes from the Swift compiler's own tests of renaming
(`test/refactoring`) and of indexing (`test/Index`), its release notes, the
names it looks for (`include/swift/AST/KnownIdentifiers.def`), and faults found
in real projects. When a real project breaks a rename, its pattern goes into the
package first, and is fixed after.

### Renamed (green)

| Pattern | File |
| --- | --- |
| Nested, generic, constrained and composed types; type aliases, extensions, metatypes, casts, `some` and `any` | `Types.swift` |
| Typed throws, noncopyable types, global actors, `Self.Nested` | `Types.swift` |
| Module-qualified names (`Kit.Remote`), scoped imports | `Types.swift` |
| Module selectors (`Kit::Remote`, `x.Kit::member`) | `Text.swift` |
| Overloads, references with and without labels, curried and unbound methods, `async let`, `defer` | `Functions.swift` |
| Default arguments, variadics, several trailing closures, autoclosures, result builders | `Functions.swift`, `Wrappers.swift` |
| Parameters of functions, initializers and subscripts: in the body, past what hides the name there; as the label at calls, in references and in the family; `$name` of a wrapped one | `Parameters.swift` |
| Names in backticks, non-ASCII names, string interpolation at any depth | `Functions.swift`, `Properties.swift` |
| Memberwise initializer labels, in calls, `.init(…)`, `Type.init(a:b:)`, trailing closures and attributes | `Properties.swift`, `Text.swift` |
| `if let name`, `guard let name`, `[name]` captures, shadowing, `inout`, tuples | `Properties.swift` |
| Key paths, `#keyPath`, `#selector`, `@dynamicMemberLookup` | `Properties.swift` |
| `$name` and `_name` of a property wrapper or macro (`@State`, `@Binding`, `@TaskLocal`, `@Observable`, a wrapper of the project's own) | `Wrappers.swift` |
| `@Entry`, `#Predicate`, `#Preview`, `SortDescriptor`, Swift Testing's macros | `Wrappers.swift`, `AppTests.swift` |
| Enum cases in every kind of pattern, with labels, `indirect`, as functions | `Enums.swift` |
| A coding key with its property or case, also through `typealias CodingKeys` | `Enums.swift`, `StoredNamesTests` |
| Overrides, requirements, witnesses, defaults, associated types, a class that satisfies a requirement by inheritance, optional Objective-C requirements | `Conformances.swift` |
| C functions, Objective-C classes, methods and properties, from both languages | `Bridged.swift`, `CBridge` |

### Shown, but not green

| Pattern | Reason in the plan |
| --- | --- |
| Codable properties and cases (also through a protocol of the project's own), cases of a `String` or other text raw type without a raw value, SwiftData models and properties, Core Data classes and `@NSManaged` properties | `name_is_stored` |
| Code under an `#if` that was not built or in a file of no target, a typed error in a function type, a parameter's `_name`, a label in the attribute of a parameter | `not_in_index` |
| A use in a file the build or a build plugin writes | `generated_source` (red) |
| A name Swift gives differently from C or Objective-C; an Objective-C enum, whose name decides its cases' | `objc_bridge` |

`not_in_index` places are found by name, so one can be another symbol of the
same name: read each before editing it. A generic parameter, or a type declared
inside a function, of that name is told apart and left out.

### Refused

| Pattern | Reason |
| --- | --- |
| Operators, `init`, `subscript`, raw identifiers (`` `two words` ``) | `not_a_plain_identifier` |
| `wrappedValue`, `projectedValue`, `buildBlock` and the like, `appendInterpolation`, `dynamicallyCall`, `callAsFunction`, `main`, `CodingKeys`, and a case's `RoundCodingKeys` with their cases | `name_known_to_compiler` |
| Implementations of an SDK's or a dependency's requirement (`body`, `id`, `hash(into:)`) | `overrides_symbol_outside_project` |
| What a dependency declares, in its checkout | `sdk_symbol_rename` |
| What the build or a build plugin writes | `generated_source` |
| Parameters of operators and enum cases; the label of a function inside another, or of one that Objective-C calls | `local_symbol` |
| The label of `buildEither(first:)`, `init(wrappedValue:)` and the like | `name_known_to_compiler` |

### Not covered

- An argument label apart from the parameter's name: the `by` of `by amount`. Renaming `amount` changes the body alone.
- A label in code the index has not read, at a call of the initializer by the name of a subclass, or of a type that implements the protocol's.
- Local variables, and what is declared inside a function: the index leaves
  them out.
- Names in comments and strings: `@available(renamed:)`, `Selector("name")`,
  the type name in `#externalMacro`, asset and localization keys.
- Uses in Objective-C, C and C++ files that no indexed build compiled.
- The names of files.
- Names in storyboards, xibs, Core Data models and `Info.plist`.
- Whether the new name is free. A file of the plan that already has it is
  reported (`new_name_in_use`), not judged.
- A macro declared in the project, and C++: not tested.

# The hooks

- **The note at a start** (`StartNote.swift`) is worded as facts, since text that reads like an instruction to the system can be taken for a prompt injection. It
  says in one sentence what the tools are for: a subagent is given the server's instructions only after its first call, and in six
  trial sessions each Claude made 21 calls of the tools with that sentence and 10 without it (Claude Code 2.1.358, 2026-12-30).
- **The note before a text search** (`SearchNote.swift`, `xcsym hook search`) starts before every `grep` of a session, and passes over most of these
  after one look at the text, 8 ms with the program's start. It speaks only for a search of the project's Swift or Objective-C whose pattern is a symbol by its form. The forms
  come from some 1,200 searches Claude made in Swift projects, of which about half looked for a symbol. The note at the start leaves a mark for it
  where there is an index, and the note uses the mark up.

# Cost

In context, for every session: the server's instructions, the note at the start and the two skills' descriptions; the tools' descriptions once one is looked for.
`Tests/PluginTests/WordLimitTests.swift` holds the limits. In time: a look at 127 files for changes takes under a millisecond, and at 59 files not looked at
before 31 ms. A look takes at most a twentieth of the time while a session is silent.

# Tests

- `swift test --filter LanguageServerKitTests`: a made-up project, with stand-ins for Apple's server, for `xcodebuild` and for Xcode's build service.
- `swift test --filter SymbolKitTests`: real indexes, which the tests have the compiler write for small packages of their own. Two suites use a
  public project, swift-log and the Composable Architecture, and are skipped where it is not in `~/Library/Caches/xcsym`.
- `scripts/live-lsp`: the built programs with Apple's server and a real Xcode project, in about a minute. After an Xcode update run it also with
  `--with 'xcrun sourcekit-lsp'`, which leaves out the steps about `get_diagnostics`: a step that then passes is a part this program no longer needs.
