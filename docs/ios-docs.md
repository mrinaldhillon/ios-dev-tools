# The `ios-docs` plugin: design

Accepted by the owner on 2026-12-25 in this form, and its first part is built. It takes over the
SDK half of `ios-kit`'s `apple-docs`. The plugin is named `ios-docs`, and not `apple-docs`, because
"Apple" is Apple's trademark; the name is the builder's choice and is easy to change.

## The gap it fills

Xcode's MCP server has one documentation tool, `DocumentationSearch`. It returns about 20 ranked
passages for a question, found by meaning. It cannot say whether a symbol exists, give a signature
with its availability, list a type's members, or say what an iOS release added. A model that
answers those from memory states APIs that do not exist or are deprecated.

This plugin answers them from the iOS SDK installed on the Mac, with no network and no running Xcode.

## Three decisions, and why

1. **Search by meaning is not built.** `DocumentationSearch` already does it, so this plugin has no
   embeddings and needs no model. In `ios-kit`'s log of a month's 1,000 lookups, 6 in 100 were such
   searches, and its benchmark of 107 labelled lookups (2026-11-12) found no measurable gain from
   the meaning leg over full-text search: 0.57 combined against 0.61 full-text alone (nDCG@8).
2. **Facts from the SDK are built first**, and are the whole of the first release. They come from
   `xcrun swift symbolgraph-extract`, a documented tool with a documented format, so the release
   keeps the suite's rule of public interfaces only.
3. **Reading guides and the Human Interface Guidelines is decided later.** It was the most used
   command in `ios-kit` (56 in 100 lookups read a page by its address, which `DocumentationSearch`
   cannot do). But the only offline source is a database Apple installs under
   `/System/Library/AssetsV2/com_apple_MobileAsset_AppleDeveloperDocumentation`, whose location and
   tables Apple does not document. Once the first release is in use, the question is whether
   sessions manage with `DocumentationSearch` for prose. If they do not, page reading is built,
   behind one reader that checks the shape it expects. The same holds for SF Symbols, which are
   read from `CoreGlyphs.bundle`.

Left in `ios-kit` for good: Apple's Style Guide, release notes and sample downloads, which need
the network, and the parts that steer a session (`owed`, `seen`, the query log).

## What is built (2026-12-25)

One program, `ios-docs`, as a command and as the MCP server `ios-docs`.

| Tool | Answers |
|---|---|
| `show` | One type or member: whether it exists, its declaration, since which iOS, its deprecation and replacement, its documentation comment. A name may be in any case, without argument labels, with dots (`UIImage.Orientation`), with its module in front, or an address of Apple's documentation. A member a protocol gives the type is found on the type and shown where it is declared. A miss is an error that says the SDK has no such declaration, with the nearest names of the same type |
| `members` | What can be called on a type: its own members, and on request those its protocols give it |
| `search` | Declarations by name or by words, best match first, optionally in one module or of one kind |
| `new` | What an iOS release added: a count for each module, or one module's declarations |
| `deprecated` | What a module deprecates, each with what replaces it. A deprecation Apple has announced for no release yet reads "to be deprecated" |
| `modules` | The modules the index holds |
| `status` | Which SDK the index was built from, and whether that is the installed one |

`ios-docs build` makes the index. It is a command and not an MCP tool, because it runs longer than
a tool call should; a tool that finds no index says how to build one.

### The index

- One SQLite file for each SDK build, in `~/Library/Application Support/ios-dev-tools/docs/`,
  shared by every project and client on the Mac. It uses SQLite's own full-text index, through the
  library macOS ships. Nothing of Apple's is in the repository: the index is built on the user's Mac.
- A member that a protocol's extension gives to every conforming type is stored once, where it is
  declared, and the type points at it. The SDK's SwiftUI module alone holds about 80,000 such
  copies of 4,000 members.
- A declaration unavailable on iOS is left out. Other platforms' availability is not stored.
- An index of another SDK still answers, and ends its answer by saying so. A new index replaces it.

### Measured, on Xcode 27.3 and an Apple silicon Mac

| | |
|---|---|
| Building the index of the whole SDK | 31 seconds, 352 modules, four at a time |
| What it holds | 221,520 declarations of 335 modules; 17 modules hold no public declaration; none failed |
| The same SDK in `ios-kit`'s index | 221,520 declarations of 335 modules |
| The file | 222 MB |
| One lookup, from the command line | 35 to 70 milliseconds |
| Cost in a session's context | 7 tools: about 3,100 characters of definitions and 90 words of instructions; and the skill `api-facts`, about 250 words when it is loaded |

### Tests

16 tests on a made-up SDK of three modules: what the index keeps and leaves out, each tool's answer,
a module that cannot be read, an index of another SDK, and no index at all. Three more cover the
command line the suite's programs share.

### Compared with `ios-kit`'s `apple-docs` on real use (2026-12-29)

The log of one app project's 841 lookups, most of them in one long session that worked with Apple's
language models, was replayed.

| What was asked | Lookups | Here |
|---|---|---|
| A type or member (`show`) | 174 | All 122 different names `apple-docs` found are found, as they were typed. Before 0.5.2 it missed 44 of them, written with dots or with the module in front |
| A type's members | 52 | All 28 different types it found (26 before 0.5.2), and 12 it did not |
| Declarations by words | 6 | An answer to each of the 6; for 3 another declaration comes first |
| A guide or one section of it (`page`) | 505 | Not here. `DocumentationSearch` returned 128 of the 136 sections of guides when asked by title, and the whole of 16 of the 35 guides. Its answer has about 34,000 characters, where the section alone has about 1,800 (medians) |
| Guides by words, or a question | 47 | `DocumentationSearch` returned one of `apple-docs`' first five pages for 42 |
| Release notes | 27 | Not here, and `DocumentationSearch` did not return them for three questions tried |
| The HIG, the Style Guide, samples, SF Symbols | 0 | Not here |

## Still open

- Reading a guide by its address. By the third decision above, the comparison speaks for building it.
- The ranking of `search` on `ios-kit`'s benchmark: `apple-docs-bench` needs a leg that calls it.
- `ios-kit`'s `changed` (what an Xcode update changed in the SDK) is not ported.
- Whether the index should hold Objective-C names as well as Swift's. It holds Swift's.
- The HIG, SF Symbols and release notes.
