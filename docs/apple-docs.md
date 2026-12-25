# The `apple-docs` plugin: design

For the owner to accept before anything is written. Nothing of it exists here yet.
Read for this page: `ios-kit`'s `bin/apple-docs` and its help, `apple-docs-build`, `apple-docs-sync`,
`apple-docs-bench` and its recorded baseline, and the `lib/apple_doc*.py` modules: about 9,300
lines of Python in all.

## The gap it fills

Xcode's MCP server has one documentation tool, `DocumentationSearch`. It returns up to 20 ranked
passages for a query. It cannot say whether a symbol exists, list a type's members, give a
signature with its availability, or say what an iOS release added, and it needs Xcode's service
running. A model that answers those from memory states APIs that do not exist or are deprecated.

This plugin answers them from files on the Mac, with no network and no running Xcode:

| Question | Answered from |
|---|---|
| Does this type or member exist; its signature, availability, deprecation and replacement | The installed iOS SDK |
| What can be called on a type; what a release added; what a module deprecates | The installed iOS SDK |
| How a framework is meant to be used: guides and articles | Xcode's documentation on this Mac |
| What the Human Interface Guidelines say about a component | The same |
| Whether an SF Symbol exists, and its variants | The symbol set on this Mac |

## Where the facts come from

| Source | How it is read | A public interface? |
|---|---|---|
| The iOS SDK's symbols | `xcrun swift symbolgraph-extract`, one module at a time | Yes: a documented tool, a documented JSON format |
| Xcode's documentation and the HIG | A SQLite database Apple installs under `/System/Library/AssetsV2/com_apple_MobileAsset_AppleDeveloperDocumentation` (1.7 GB), opened read-only | **No.** The location and the tables are not documented, and an Xcode update can change them |
| SF Symbols | The property lists in `CoreGlyphs.bundle`, of the newest simulator runtime or of macOS | **No**, for the same reason |

The two undocumented sources break the suite's rule "public interfaces only" (PLAN.md, section 3).
There is no public way to read Apple's documentation offline, so the choice is to accept them here,
each behind one small reader that checks the shape it expects and says plainly when it has changed,
or to leave prose and the HIG to Xcode's `DocumentationSearch`. This page proposes to accept them,
and asks the owner.

Nothing of Apple's is committed to the repository: every index is built on the user's Mac from
their own Xcode. The tests use small made-up symbol graphs and a made-up store.

## What is built, and what is left behind

| Part of `ios-kit`'s tool | Here |
|---|---|
| SDK records: `show`, `members`, `search`, `new`, `deprecated`, `modules` | Yes, first |
| Docs and HIG: `page`, `frameworks`, `hig`, and their full-text search | Yes, second |
| `ask`, which queries all three and groups the answers | Yes, third |
| `symbol` for SF Symbols | Yes, last |
| Search by meaning, through Ollama and numpy | **No.** See below |
| Apple's Style Guide, fetched as a PDF and converted | No: it needs the network and a fragile conversion. Stays in `ios-kit` |
| Release notes and sample-code download | No: both need the network. Stay in `ios-kit` |
| `owed`, `seen`, `queries`, `forms`, `check`, the query log | No: they steer a session, which is `ios-kit`'s job |

### Search by meaning is dropped, on `ios-kit`'s own measurements

`ios-kit`'s benchmark recorded, on 2026-11-12, 107 real prose lookups scored by relevance labels
(nDCG@8, where 1.0 is a perfect ranking of the first eight results):

| Search | Score |
|---|---|
| Full-text alone | 0.61 |
| `apple-docs` as shipped, full-text and meaning combined | 0.57 |
| Meaning alone (Ollama) | 0.45 |
| Xcode's `DocumentationSearch` | 0.42 |

Full-text alone was the best of the four, and the meaning leg cost 113 MB of vectors, a
third-party model server and a thirty-minute build. So the suite ships full-text search only.
The baseline is from a beta Xcode and one set of queries; it is rerun before this is final.

## How it is built

- **One SQLite database for each SDK build**, with SQLite's own full-text index (FTS5, which the
  macOS system library includes). It replaces `ios-kit`'s 97 MB of JSON lines searched with
  `ripgrep`, which is a third-party program, and its 128 MB of separate index files. Swift reads
  it through the system's SQLite library: no package.
- **Where:** `~/Library/Application Support/ios-dev-tools/apple-docs/<SDK build>/`. One copy for
  the Mac, shared by the terminal, Xcode's agent and the desktop app. An older build's folder is
  removed when a newer one is complete.
- **When:** `ios-docs build`, run by the user or by a model when a tool says the index is absent
  or was built for another SDK. It takes a few minutes; a tool never starts it by itself and never
  answers from a stale index without saying so. The plugin has no hook.
- **One program, `ios-docs`**, as a command and as the MCP server `apple-docs`.

## The tools

| Tool | Answers |
|---|---|
| `status` | Which SDK and documentation the index was built from, and whether it is current |
| `show` | One type or member: declaration, availability, deprecation, its documentation comment |
| `members` | What can be called on a type |
| `search` | Declarations by words, optionally in one module |
| `new` | What an iOS release added, by module |
| `deprecated` | What a module deprecates, each with its replacement |
| `page` | One documentation page or section, or a full-text search of the prose |
| `hig` | One HIG page or section, or a search of the HIG |
| `ask` | A question with no API name: SDK records, then documentation, then HIG |
| `symbol` | One SF Symbol: whether it exists, its variants |

Every answer is capped in length and names the command that reads further, so a session never
loads a whole page or a whole type by accident.

## Depends on

Xcode. No other plugin, and nothing from Homebrew.

## Cost in a session's context

One MCP server with ten tools, estimated at 500 words of definitions and three sentences of
instructions that say what to look up before stating an API fact. No skill, no hook. Measured
when built.

## Tests and the benchmark

- About ten tests a group (SDK records, prose, the HIG, symbols, the build), on made-up fixtures.
- The benchmark's queries come from the owner's own session transcripts, so they stay in the
  private `ios-kit`. `ios-docs` gets a JSON output for its searches, and `ios-kit`'s
  `apple-docs-bench` gets a leg that calls it. The port is accepted when it scores no lower than
  the Python full-text leg on the same queries.

## Size and order

The largest port in the suite. In order, each a release that works by itself:
1. The build and the SDK records. 2. Documentation and the HIG. 3. `ask`. 4. `symbol`.

## What the owner decides

1. Reading Apple's two undocumented sources, behind readers that check their shape: accept, or
   leave prose and the HIG to Xcode's `DocumentationSearch`?
2. Dropping search by meaning for good, given the measurements.
3. Leaving the Style Guide, release notes and sample download in `ios-kit`.
4. The name. "Apple" is Apple's trademark; `apple-docs` describes what it reads, and a public
   plugin may be safer as `ios-docs` or `sdk-docs`.
