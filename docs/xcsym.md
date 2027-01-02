# Using `xcsym`

It answers two questions about Swift and Objective-C code that a text search cannot: who uses this symbol, by its meaning and not its spelling, and
what does the compiler say of the file I just edited. It reads the project's symbol index, and keeps that index up to date while Claude works. It also connects Xcode's
Swift language server to Claude Code's own `LSP` tool.

Why it is built as it is, and what the index leaves out: [design/xcsym.md](design/xcsym.md).

## Set it up

```
claude plugin install xcsym@ios-dev-tools
claude plugin disable swift-lsp@claude-plugins-official      # if you have it: only one server can answer for Swift
```

Nothing has to be built first. For an Xcode project the plugin makes an index of its own, which takes minutes the first time, and reads the one Xcode writes
while the project is open there and on a build. For its own it asks Xcode for the targets' build settings and builds the modules
they import, which runs the project's macros and build plugins as a build does, and keeps about 120 MB a checkout and 300 MB
that all share. Of Swift packages without an Xcode project it keeps the index too, for the session's folder and the packages below it in the
repository, each from the first question about it on: that index Apple's language server writes, into the package's `.build/index-build`. The first
one takes seconds for a small package, and minutes and gigabytes for one with large dependencies. Disable the plugin in a project you would not build.
## What to ask Claude

- "Where is `UserService` used?", "What calls `fetchUser`?"
- "What depends on `NetworkClient.swift`, and which tests cover it?"
- "Rename `fetchUser` to `loadUser`."
- "Does what you just edited compile?"

## What happens by itself

- Claude asks the plugin's MCP tools where something is declared and who uses it, in place of searching the text. Before it reads a large Swift file it asks
  for the file's outline, and then reads the lines it needs. It asks Claude Code's own `LSP` tool for the type at a position.
- At the start of a session and of each subagent, a note says what the tools are for and how many Swift files are newer than the index. It says nothing
  where there is no Xcode project and no package. Of a package without an index it says that the first question starts one. An agent in a git
  worktree is told of that worktree's index.
- Before a text search for a symbol in the project's Swift or Objective-C (`grep`, `rg`, `git grep`), a note names the tools that answer it, once for each
  session and each subagent. It never holds a search back.
- The index and the language server hear of every change on disk, by whatever program.
- In a project for the iPhone, packages are read as iPhone code, so what stands inside `#if os(iOS)` is found.
- **Compiler errors do not arrive by themselves.** They would reach every agent in the project, also while another one is still in the middle of an edit. The agent
  that made the edit asks for them: the tool `get_diagnostics`, for the files it names.
- Claude loads the skill `swift-symbols` before a rename, a deletion or a signature change, and `swift-lsp-tool` before its first `LSP` call on a Swift file.
- `get_diagnostics` runs without a question to you. Where a folder around a file holds `buildServer.json`, `.bsp` or `.sourcekit-lsp`, your own
  rules decide.

## From a terminal

In a plain terminal the command is not on your PATH: see [Running the programs](../README.md#running-the-programs).

| To | Run |
|---|---|
| See which packages and targets are known, for which platform, which index answers and how fresh it is | `xcsym status` |
| Get the compiler's errors and warnings in some files, without a build | `xcsym get_diagnostics Sources/Kit/Store.swift Sources/Kit/Item.swift` |
| See what a Swift file declares, and at which lines | `xcsym file_outline Sources/Kit/Store.swift` |

`get_diagnostics` answers for one file in one to two seconds. It looks only at the files you name, so build once at the end of a change.

## Settings, in the environment

| Setting | What it does |
|---|---|
| `XCSYM_PLATFORM` | `iphone`, `simulator` or `mac`, where the plugin does not find it out by itself |
| `XCSYM_DISABLE_GET_DIAGNOSTICS=1` | Takes the tool `get_diagnostics` away |
| `XCSYM_DISABLE_PLAN_RENAME=1` | Has `plan_rename` refuse every request |
| `XCSYM_HOME` | Keeps its folders elsewhere than `~/Library/Application Support/ios-dev-tools/xcsym` |
| `XCSYM_DB_DIR` | Keeps the databases the symbol tools look up in elsewhere than the temporary folder |

`XCSYM_WATCH=0`, `XCSYM_FOLDERS=0` and `XCSYM_DIAGNOSTICS=all` switch off parts of it, to find out whether a fault is this program's or Apple's server's.

## When something goes wrong

Run `xcsym status` first: it says which program answers, which project it found, which index and what that lacks.

| What you see | What to do |
|---|---|
| "No index of … yet" at a session's start | The first index is being made. Ask again in some minutes |
| "… is not indexed yet: the first question about it … starts that" | Ask Claude where something is used: packages are indexed once somebody asks |
| "… had no index, and one is being built", or "The first index of … is still being built" | Claude asks again. An answer without such a note is from the whole index |
| "No Xcode index found", or "No index of …", "… not indexed yet" or "No DerivedData folder found" from a tool | There is no index yet. Where the session was not started in the project's folder, none is being made either: open the project in Xcode, or build it; a package, with `swift build` |
| "Changed since the index last read them" | The answer's lines in those files may be off. The note says what reads them again |
| A function in the source is not found | What is declared inside a function is in no index. Of a function with labels the whole name or the bare one finds it (`fetchUser(id:)`, `fetchUser`), the beginning of a name does not; an Objective-C method goes by its whole selector |
| A use is missing | The other side of an `#if` is not read, nor is text in strings. Search the text too before you delete or rename |
| Empty `LSP` answers in an app's own file | `xcsym status` says whether the project was read, and why not |
| "not checked", with a `swift package` command | The package's dependencies are not fetched: run that command |
| `get_diagnostics` waits a long time | It answers one question after another: another, on many files, is before it |
| It takes too much disk | Delete a checkout's folder in `~/Library/Application Support/ios-dev-tools/xcsym` when no session is open in it |

## What it does not do

- Only Swift files are watched and checked for errors. For the files of an app target a project needs an `.xcodeproj`: of an `.xcworkspace` by itself no index is kept.
- Of a Swift package whose dependencies are not resolved it keeps no index, since that would write its `Package.resolved`: `xcsym status` names the command to run.
- It edits nothing: `plan_rename` says what to edit.
- A package made while a session runs is known to the language server from the next session on.

## The tools

Each is marked as one that only reads, so that plan mode has it. Beside `get_diagnostics` and `file_outline`, each answers about one project: the one in the folder the session works in, also once the session has entered a git worktree, unless the call
names another in one of two ways:

- `projectPath`: the absolute path of an `.xcodeproj`, an `.xcworkspace`, or a folder that holds one or is a package's; a workspace is preferred. An
  agent in a worktree of its own passes that one's, for the server is not told of it. Any project can be named.
- `indexStorePath`: the absolute path of an index's `DataStore` folder. It overrides `projectPath`, and serves for what `swift build` wrote
  (`.build/<triple>/debug/index/store`).

The session's project is the one in its folder, else one up to two levels below it or in the folder directly above. Where there are several, the answer is
an error that names them, for the next call to pass: the tool does not guess. Every answer is plain text, but for `plan_rename`'s plan. The examples below use made-up names.

### `get_diagnostics`

The compiler's errors and warnings in the files it is given, as they are on disk now.

**Input**
- `files: [string]` (required) — absolute paths of Swift files of a package or of an app target, in the session's project or a worktree of it.

**Output** — example:
```text
Sources/Kit/Store.swift: 1 issue
  12:31 error: Incorrect argument label in call (have 'element:at:', expected 'item:at:')
    fix: replace `element` with `item` at 12:32
Checked for arm64-apple-ios27.3
Code for another platform inside #if was not checked.
```

Under an issue stands the compiler's own fix, where it has one; where it offers a choice, `; or` stands between the ways. A fix that puts in a `try!`, an `as!` or a `!` that unwraps is left out. Code of several lines is put on one. A
file that could not be checked is named with the reason, never called clean.

### `file_outline`

What one Swift file declares, with the lines of each declaration, so that a large file need not be read whole. It reads the source alone: no index, no
language server and no build, and a file that does not compile has an outline too.

**Input**
- `file: string` (required) — a Swift file in the session's project or a worktree of it: an absolute path, or one from the session's folder. Of
  another language Claude Code's `LSP` tool gives the outline (`documentSymbol`).

**Output** — example:
```text
Sources/UserService.swift, 40 lines
3-38 class UserService
  5 let client
  7-9 init(client:)
  14-20 func fetchUser(id:)
40 typealias Users
```

Each line has the first and the last line of a declaration, or the one it is on, then its kind and its name with argument labels. The first line is that of an
attribute where there is one, and a comment before the declaration is not counted. Left out are imports, operators and the variables inside a function.
Both sides of an `#if` are listed.

### `find_symbol`

Look up candidate symbols by name. Use this **first** when multiple
symbols might share the name (overloads, types in different modules,
methods with the same base name on different types).

**Input**
- `symbolName: string` (required) — the whole name, case-sensitive. A bare
  name (`fetchUser`) matches every symbol of that name, and the project's
  functions and enum cases of that name whatever their labels. The SDK's
  functions of that name (`append` for Array's `append(_:)`) are left out, and
  the answer says how many and names one. `find_symbol` lists no symbol of the
  SDK, by any name; `find_references` answers their uses by a full name. With
  labels (`fetchUser(id:)`), it matches only what has those labels.

**Output** — example:
```text
Found 1 symbol(s) named 'UserService':

  Name: UserService
  USR:  s:9MyApp11UserServiceC
  Kind: class  Language: swift
  Defined at: /Users/me/MyApp/Sources/UserService.swift:3-38
```

After the line of the name comes the declaration's last line, in a Swift file that still has the declaration there. It is left out
where it is the same line, and past the first 100 symbols.

The `usr` is the input for every other tool in this list. Symbols named
exactly as asked come first, all of them. Of those a bare name matches by
their labels, the answer shows the first 100 and says how many there are: a
bare `init` matches every initializer of the project.

### `find_references`

Find the occurrences of a symbol: definitions, declarations,
references, calls, reads, writes, and overrides.

The precise path is `find_symbol` → `usr` → the rest: `find_references`,
`find_definition`, `find_overrides`, `find_conformances` and `plan_rename`
all take a `usr`. A `symbolName` matches every symbol of that name, in any
type or module, and a function by its bare name: when they are several, the
answer opens with "N symbols named 'X'; pass usr for one." and groups the rows
under each symbol (kind, name, definition file:line, USR). When `maxResults`
cuts the rows, the counts are still of them all, the rows of the symbols named
exactly as asked come first, and the answer says how many symbols have no row
shown. A bare name adds the project's functions only, as in `find_symbol`, and
says how many of the SDK's it left out; a full name (`append(_:)`) answers the
SDK's uses too. A row with the role `implicit` is generated by the compiler (a
macro expansion, an implied call), is not written there, and is not a separate
use; the header says so once, and counts them among all the references, shown or
not.

**Input**
- `usr: string` — one symbol, from `find_symbol`. Takes precedence.
- `symbolName: string` — same shape as `find_symbol`. One of the two is
  required.
- `maxResults: int` (default 100; the schema declares 1 to 500) — cap on
  returned occurrences. For very common symbols, raise only if you genuinely
  need the full picture.

**Output** — example:
```text
Found 2 reference(s) for 'fetchUser(id:)':

  /Users/me/MyApp/Sources/AppDelegate.swift:9:22  [reference, call]
  /Users/me/MyApp/Sources/UserService.swift:14:10  [definition]
```

Rows are deduplicated by `(path, line, column)` and sorted by `path`, then
`line`, then `column`; the rows of symbols named exactly as asked come before
the others, and several symbols are grouped by symbol. For one symbol, a note
lists the places in files the index has read where the source has the name and
the index no symbol of it: uses the compiler left out, or another symbol of
that name.

### `find_definition`

Given a USR, return the single canonical definition site. Falls back
to a declaration if no non-system definition exists.

**Input**
- `usr: string` (required) — from `find_symbol` or `find_references`.

**Output** — example:
```text
fetchUser(id:) defined at:
  /Users/me/MyApp/Sources/UserService.swift:14:10  (to line 20)
```

Without one: `No definition found for USR '…'.`

### `find_overrides`

Given the USR of a method or property, find every override of it, at every
level, or every implementation of a protocol's requirement, each where it is
written and with its own USR. A type that conforms with an implementation it
inherits is answered with that implementation. The answer also lists what the
symbol itself overrides or implements, and which of those the project does not
declare. They all change together in a rename or a signature change.

**Input**
- `usr: string` (required) — USR of the method or property.

**Output** — example:
```text
Found 1 override(s) or implementation(s), at every level:

  /Users/me/MyApp/Sources/CachedUserService.swift:8  (fetchUser(id:))  s:…

The symbol itself overrides or implements 1:

  /Users/me/MyApp/Sources/UserFetching.swift:4  (fetchUser(id:))  s:…
```

A symbol the project does not declare shows `not declared in the project (the
SDK's, or a dependency's)` in place of the path.

Files that mention the name and that changed after the index last read them, or
that the index has no unit for, are named, also when nothing is found.

### `find_conformances`

Given a protocol's USR, find the types declared to conform to it, or to a
protocol that refines it (`protocol R: P`, or `where Self: P`): in their own
declaration, in an extension, through a type alias or by a macro. A subclass that only inherits the conformance is left
out, and so are the SDK's types.

**Input**
- `usr: string` (required) — USR of the protocol.
- `maxResults: int` (default 100; the schema declares 1 to 500) — cap on
  the types listed. A longer answer says how many there are.

**Output** — each at the conforming type's definition, or where the
conformance is written for a type the project does not define
(`extension Array: P`, or an extension of a dependency's type). Example:
```text
Found 1 conformance(s):

  UserService  at /Users/me/MyApp/Sources/UserService.swift:3
```

Files that mention the protocol and that changed after the index last read them,
or that the index has no unit for, are named, also when no type is found.

### `blast_radius`

Given a source file, return the minimal set of other files that
depend on it:

- **Direct dependents.** Files that import or call symbols defined
  in the target.
- **Transitive callers.** One hop — files that call into direct
  dependents.
- **Covering tests.** The affected files that hold an XCTest method, a
  `@Test` or a `@Suite`, or whose names contain `Test` or `Spec`.

Use before editing a shared utility to know which tests to run and
which files to re-read.

**Input**
- `filePath: string` (required) — absolute path to the Swift/ObjC
  source file.

**Output** — example:
```text
Blast radius for 'UserService.swift': 3 affected file(s)

Direct dependents:
  /Users/me/MyApp/Sources/AppDelegate.swift
  /Users/me/MyApp/Tests/UserServiceTests.swift

Covering tests:
  /Users/me/MyApp/Tests/UserServiceTests.swift

Transitive dependents (1):
  /Users/me/MyApp/Sources/Launcher.swift
```

Covering tests are among the affected files. Transitive dependents are those
that are neither direct dependents nor tests; the first 20 are listed.

The answer differs for a path with no file, a file with no index unit and a
file with no dependents that changed after the index last read it: their
dependents are unknown, not absent. A file in another checkout or folder than
the indexed project gets a warning first.

### `status`

Report index freshness, when you suspect that the index is behind. `xcsym status` says the same in a terminal.

**Input** — only the location fields (`projectPath` or
`indexStorePath`).

**Output** — example:
```text
Answers come from: Xcode's own index, a package's own index
Index store: /Users/me/Library/Developer/Xcode/DerivedData/MyApp-abc/Index.noindex/DataStore
Last updated: 2026-04-19T09:22:31Z
Also read: /Users/me/MyApp/Packages/Core/.build/index-build/arm64-apple-macosx/debug/index/store (last updated 2026-04-19T09:20:02Z)

No indexed source file has changed since the index last read it.

Swift files with no index unit (1); answers cannot include uses in them:
  Packages/Core/Tests/CoreTests (1)
They are outside every target that is indexed, or not indexed yet (new files); a word search finds uses there.
```

A [kept index](design/xcsym.md#the-index-is-kept-up-to-date-and-read-by-other-processes)'s line ends in `kept up
to date by a language server` or `no language server keeps it now`.

The stale files are those that changed after the newest unit that answers for
them: their count, and the first 20. Those only a local package's own index
holds are marked `(package's own index)`. `Also read:` names the other stores
read beside the first. The files with no unit are counted by folder; the
project root comes from `projectPath`, else from the DerivedData folder's
`WorkspacePath`, and without either they are not checked.

Every answer whose name also appears in such a file says so, naming the
files; `blast_radius` says its dependents and covering tests may be missing
when any exist.

Files whose [code for another platform](design/xcsym.md#code-for-another-platform)
the index has not read since they changed are listed too, the first 20;
answers whose name appears in one name it.

### `plan_rename`

Build a semantic rename plan for a symbol identified by USR. Returns
every reference site, with those of its overrides at every level and of
what it overrides or implements, a stored property's labels at the calls of
its struct's memberwise initializer, a parameter's uses in the body and, where its name
is its label too, at the calls and in its overrides, a property's coding key, and the `$name` and
`_name` a macro such as `@State` makes of it, grouped by confidence tier
so the caller can decide what to auto-apply versus flag for review.
**Never mutates files** — the JSON plan is an input for subsequent
`Edit` calls.

**Input**
```json
{
  "usr": "s:7MyApp11UserServiceC",
  "newName": "AccountService",
  "projectPath": "/Users/me/MyApp/MyApp.xcodeproj"
}
```

`indexStorePath` also accepted. Pass `projectPath` with it: the project's sources
are read for uses the index does not hold.

**Output** — a pretty-printed JSON plan wrapped in a ```json code fence:

```json
{
  "usr": "s:7MyApp11UserServiceC",
  "oldName": "UserService",
  "newName": "AccountService",
  "generatedAt": "2026-04-20T06:13:12Z",
  "indexFreshness": { "staleFiles": 0 },
  "ranges": [
    {
      "path": "/Users/…/UserService.swift",
      "line": 10,
      "column": 7,
      "endColumn": 18,
      "tier": "green-indexstore",
      "reasons": ["direct_reference"],
      "source": "indexstore"
    }
  ],
  "summary": {
    "green_indexstore": 7,
    "yellow_disagreement": 1,
    "red_stale": 0
  },
  "warnings": [],
  "truncated": false
}
```

`refusal` is present only when there is no plan.

`ranges` is capped by the `maxRanges` argument (default 500; the schema
declares 1 to 5000). When capped, `truncated` is `true` and `summary` still
reflects the full counts — re-invoke with a larger `maxRanges` to see the
rest.

After the code fence, text notes can follow: the truncation, a name that is
also stored data, a new name already in use, stale files, and files where uses
may be missing.

#### Column encoding

`column` and `endColumn` are 1-indexed **UTF-8 byte columns**. The range
covers a name's backticks, so the new name replaces it whole.

#### Tiers

| Tier                  | Meaning                                                      |
| --------------------- | ------------------------------------------------------------ |
| `green-indexstore`    | The index has the use, and the old name was read at the range. |
| `yellow-disagreement` | The name could not be checked there, or the use is not in the index, is also stored data, or has the other language's name (see its reasons). Read it before editing. |
| `red-stale`           | The old name is not at the range, or the file changed after the index last read it. Do not apply as is. |

#### When `plan_rename` refuses

When the request can't produce a safe plan, `refusal` is populated
with `{reason, message, remediation}`. Known reasons:

- `disabled_by_env` — `XCSYM_DISABLE_PLAN_RENAME=1` is set.
- `invalid_identifier` — `newName` is empty, a Swift keyword, or
  contains non-identifier characters.
- `synthesized_symbol_not_renameable` — the USR resolves to a
  compiler-synthesized member with no source range.
- `sdk_symbol_rename` — the declaration lives in an SDK, or in a
  dependency's checkout.
- `overrides_symbol_outside_project` — the symbol, or one renamed with it,
  overrides or implements a symbol the project does not declare (the SDK's or
  a dependency's), whose name cannot change.
- `not_a_plain_identifier` — an operator, or `init`, `deinit` or `subscript`,
  whose uses are written without the name.
- `name_known_to_compiler` — a name the compiler looks for itself, such as
  `wrappedValue`, `buildBlock`, `callAsFunction` or `CodingKeys`. Without its
  `CodingKeys` a type still builds, and is encoded under other names.
- `local_symbol` — a parameter of an operator, an enum case, a macro or, where its name is its label, of a function inside another or one that
  Objective-C code calls; or a label that two parameters of a function share.
- `generated_source` — declared in a file the build or a build plugin writes.
- `usr_not_found` — the USR has no definition in this index.
  Rebuild or re-resolve with `find_symbol`.

#### Range reasons

Each range carries one or more `reasons` tagging how the occurrence
was classified. Known codes:

- `direct_reference` — plain declaration, call, or read/write site.
- `override` — subclass override of a class method.
- `conformance_witness` — witness declaration for a protocol
  requirement (IndexStoreDB records both witnesses and subclass
  overrides with `.overrideOf`; we disambiguate via the enclosing
  type's kind).
- `extension_member` — occurrence of the extended type at an
  `extension` header; renaming this site requires touching the
  extension too.
- `file_newer_than_unit` — the file changed after the index last read it.
- `name_not_at_range` — the old name does not stand at this line and
  column of the file as it is now (an older build's line, or a reference
  written another way, such as `Self`). A row the compiler generated is
  left out of the plan instead, since nothing is written there.
- `name_not_checked` — the file cannot be read to compare the name. The range
  is yellow.
- `memberwise_label` — a stored property's label at a call of the struct's
  memberwise initializer, read in the source: the index does not always hold it.
- `name_is_stored` — the declaration of a name that is also data: a property
  without `CodingKeys` of a type that is Codable, itself or through a protocol,
  a Codable case or one of a text raw type without a raw value, a SwiftData or
  Core Data class or its property. Renamed alone, the code builds and
  older data no longer reads; keep the old name as a raw value, a coding key or
  `@Attribute(originalName:)`.
- `not_in_index` — found by reading the project's Swift sources, at a place
  where the index has no symbol of that name (`source` is `text`): the compiler
  leaves some uses out, such as a typed error in a function type, and holds none
  under an `#if` that was not compiled or in a file of no target. It can also lack
  one in a file it read before it knew the symbol, or in a file that changed since
  and had no use before. For a type,
  every such word in code; for a member, only one after a dot in code the index
  has not read. It can be another symbol of the same name.
- `generated_source` — a use in a file the build generates. Red: an edit there
  does not last.
- `objc_bridge` — the site has the other language's name for the symbol (Swift
  imports `fetchWithID:` as `fetch(withID:)`), or declares an Objective-C enum,
  whose name Swift leaves out of its cases' names: renaming it renames those.
- `range_end_computed_unverified` — identifier byte length could
  not be verified (operators, subscripts, labels).

#### Warnings

`warnings` says where the plan may be incomplete, or collide with another name:

- `call_labels_not_read` — a call of a memberwise initializer could not be
  read to its end; a label there may be missing.
- `uses_outside_index` — the old name also appears in Swift files the index
  has no unit for, or whose code for another platform it has not read since
  they changed (listed after the plan); uses there may not be in it.
- `new_name_in_use` — the new name already stands in a file the plan edits. If
  it is another symbol or a local name there, the renamed one can be taken for
  it, and the code may still build.
