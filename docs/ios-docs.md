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

`DocumentationSearch` also cannot open a page: it returns ranked passages of many. `guide` reads one
page, or one section of it, by its address.

## Three decisions, and why

1. **Search by meaning is not built.** `DocumentationSearch` already does it, so this plugin has no
   embeddings and needs no model. In `ios-kit`'s log of a month's 1,000 lookups, 6 in 100 were such
   searches, and its benchmark of 107 labelled lookups (2026-11-12) found no measurable gain from
   the meaning leg over full-text search: 0.57 combined against 0.61 full-text alone (nDCG@8).
2. **Facts from the SDK are built first**, and are the whole of the first release. They come from
   `xcrun swift symbolgraph-extract`, a documented tool with a documented format, so the release
   keeps the suite's rule of public interfaces only.
3. **Guides are read from the database Xcode keeps**, since 0.7.0 (accepted by the owner on
   2026-12-29). The first release left them out, to see whether sessions manage with
   `DocumentationSearch`. The comparison below showed that they would not: 505 of 841 real lookups
   read a guide by its address. The only offline source is a database under
   `/System/Library/AssetsV2/com_apple_MobileAsset_AppleDeveloperDocumentation`, whose place and form
   Apple does not document, so it is an exception to the suite's rule of public interfaces only.
   Everything assumed about it is in `Sources/DocsKit/Guides.swift`. It is opened read-only, its form
   is checked at each answer, and an answer is refused, naming what to use instead, when it is missing
   or has changed. Nothing else in the plugin fails with it.

Left in `ios-kit` for good: Apple's Style Guide, release notes and sample downloads, which need
the network; and SF Symbols.

## What is built

One program, `ios-docs`, as a command and as the MCP server `ios-docs`.

| Tool | Answers |
|---|---|
| `show` | One type or member: whether it exists, its declaration, since which iOS, its deprecation and replacement, its documentation comment. A name may be in any case, without argument labels, with dots (`UIImage.Orientation`), with its module in front, or an address of Apple's documentation. A member a protocol gives the type is found on the type and shown where it is declared. A miss is an error that says the SDK has no such declaration, with the nearest names of the same type |
| `members` | What can be called on a type: its own members, and on request those its protocols give it |
| `guide` | A page of Apple's documentation by its address, or one section of it: articles, framework overviews, the Human Interface Guidelines, Xcode's documentation. The address may be the web's, a link's from another guide, or without its beginning (`Vision/recognizing-text-in-images`). A page of up to 16,000 characters comes whole, which nine in ten do; a longer one gives its opening and its sections. `contents` lists a page's sections and what they link to, which for a framework is its table of contents. Words after the `#` find a section by its title. A page that is not there is answered with articles whose titles hold its words. No answer is longer than 60,000 characters; one that is cut says with which `from` to read on |
| `search` | Declarations by name or by words, best match first, optionally in one module or of one kind |
| `new` | What an iOS release added: a count for each module, or one module's declarations |
| `deprecated` | What a module deprecates, each with what replaces it. A deprecation Apple has announced for no release yet reads "to be deprecated" |
| `owed` | The look-ups a change owes: the types in the Swift lines added since a commit that one of the last two iOS releases added, or that are deprecated, each with its declaration and where it is first used |
| `modules` | The modules of the iOS SDK; with words, those whose name or description holds them, each with what Apple says it is for. When none does, the overviews are searched, so `barcode` finds Vision. Subjects Apple documents that are no module of the SDK (SiriKit) are listed apart |
| `status` | Which SDK the index was built from, whether that is the installed one, and which documentation the guides come from |

`ios-docs build` makes the index. It is a command and not an MCP tool, because it runs longer than
a tool call should; a tool that finds no index says how to build one.

### The index

- One SQLite file for each SDK build, in `~/Library/Application Support/ios-dev-tools/docs/`,
  shared by every project and client on the Mac. It uses SQLite's own full-text index, through the
  library macOS ships. Nothing of Apple's is in the repository: the index is built on the user's Mac.
- A member that a protocol's extension gives to every conforming type is stored once, where it is
  declared, and the type points at it. The SDK's SwiftUI module alone holds about 80,000 such
  copies of 4,000 members.
- Apple splits a framework over modules: SwiftUI's `View` is declared in `SwiftUICore`, and CoreLocation's
  `CLLocation` in `_LocationEssentials`. No list of these is kept here: Apple's documentation shows it. A
  module that has no page of its own is a part of the framework that more than half of its types are
  documented under, which for the 30 frameworks that have parts is nearly every type. On a Mac without that
  documentation, a part is a module that the framework's Swift interface passes on (`@_exported import`)
  and marks as moved out of it, which tells less. `search`, `new` and `deprecated` with a framework's name
  cover its parts, and so does a name with the framework in front (`SwiftUI.View`). A framework that does not
  have the name at all is only a hint: `XCTest.XCUIElement` is found, with a line that says
  XCUIAutomation declares it.
- What an overlay declares (`_MapKit_SwiftUI`'s `Map`) Apple's extractor gives twice, under the overlay and
  under the framework. It is kept once, and found under both names.
- A declaration unavailable on iOS is left out. Other platforms' availability is not stored.
- An index of another SDK still answers, and ends its answer by saying so. A new index replaces it.
- An index built by a version of `ios-docs` that wrote other tables is refused, with the command that
  builds it again. 0.7.0 is such a version.

### What `owed` counts

A model writes the newest types from memory with the least to go on, so these are the ones to read before a
change is called finished.

- The change is what the working tree adds to the commit where the branch left `base`: tracked and untracked
  Swift files, but for ignored ones. A line that only moved, in its file or to another, is no addition. Links
  and submodules are left out.
- A type counts when its file imports its module, and the module declares no older type or macro of that name:
  `#Preview` has a new form beside its old one, and a use does not say which it is. Names in comments,
  texts and regular expressions do not count; code that `\( )` puts into a text does.
- A type of the project's own can have an SDK type's name. Where the project declares one, the answer says so and
  where, and which one a use means is the reader's to see.
- Not seen: a new member of an older type, a type inside another, and a type that comes only through a module
  the file does not import. Look those up with `show`.
- It keeps no record of what a session has looked up, so it lists a type that was.
- `git` gives it only names and stored texts, and the comparison is its own. `git diff` would start the
  programs that a repository's own settings name, which a question must not.

### Measured, on Xcode 27.3 and an Apple silicon Mac

| | |
|---|---|
| Building the index of the whole SDK | 30 to 37 seconds, 352 modules, four at a time |
| What it holds | 218,341 declarations of 335 modules, each once; 17 modules hold no public declaration; none failed |
| The same SDK in `ios-kit`'s index | 221,520 declarations of 335 modules, 3,179 of them twice |
| The file | 221 MB |
| One lookup, from the command line | 35 to 70 milliseconds; a guide 28 (median); `modules` with words 100; `owed` over 200 commits of an app 1.3 seconds |
| Cost in a session's context | 9 tools: about 4,800 characters of definitions and 125 words of instructions; and the skill `api-facts`, about 330 words when it is loaded |

### Tests

31 tests on a made-up SDK and made-up pages: what the index keeps and leaves out, each tool's answer, a
module that cannot be read, a change in a made-up git repository, an index of another SDK, no index at all, and documentation that is missing
or has another form. `scripts/live-docs` runs the built program on the real SDK and reads every fifth
article of the real documentation; run it after an Xcode update.

### Compared with `ios-kit`'s `apple-docs` on real use (2026-12-29)

The log of one app project's 841 lookups, most of them in one long session that worked with Apple's
language models, was replayed on 0.5.2, and its page reads again on 0.7.0.

| What was asked | Lookups | Here |
|---|---|---|
| A type or member (`show`) | 174 | All 122 different names `apple-docs` found are found, as they were typed. Before 0.5.2 it missed 44 of them, written with dots or with the module in front |
| A type's members | 52 | All 28 different types it found (26 before 0.5.2), and 12 it did not |
| Declarations by words | 6 | An answer to each of the 6; for 3 another declaration comes first |
| A guide or one section of it (`page`) | 505 | With `guide`, every page and section `apple-docs` found, with no word of Apple's text lost, and 2 pages it did not find. 5 guessed addresses of sections that do not exist are refused with the page's real sections, where `apple-docs` gave the page. Before 0.7.0 the only way was `DocumentationSearch`, which returned 128 of the 136 sections of guides when asked by title, and the whole of 16 of the 35 guides. Its answer has about 34,000 characters, where the section alone has about 1,800 (medians) |
| Guides by words, or a question | 47 | `DocumentationSearch` returned one of `apple-docs`' first five pages for 42 |
| Release notes | 27 | Not here, and `DocumentationSearch` did not return them for three questions tried |
| The HIG | 0 | `guide` reads it |
| The Style Guide, samples, SF Symbols | 0 | Not here |

For the last 60, 200 and 400 commits of that project `owed` names 20, 30 and 31 types. `ios-kit`'s own named two
more, in files that had only moved.

### Search by meaning stays out, and what that costs

Xcode's `DocumentationSearch` covers the same articles. On 50 questions with one known article, it had the
article among its first 8 pages for 32, and `ios-kit`'s search for 41: that one fuses SQLite's full text with
meanings from a model that Ollama runs. On 53 searches agents had really made, graded blind, the two were level
(25 and 26 with an answering page among the first 6). The suite takes nothing from Homebrew, so the second is
left to `ios-kit`.

### Release notes stay out

Xcode's documentation (367 pages) comes with the guides at no cost, and is about the developer's
setup and tools: 1 of the 505 page reads above was one of it. Release notes are not in the database and
need the network. Xcode's are about tools too. iOS's are not: they list the known and fixed faults of the
frameworks an app uses, and the app project above looked those up for Foundation Models. `ios-kit`
fetches and searches both.

### The order of a page's sections

Apple's store does not say in what order a page has its sections. The program takes the order they were
written in, prose before lists of links and `See Also` last. Compared with 682 pages as Apple renders them,
that is right on all 512 pages written in one go. Pages Apple changed in parts are marked in the
answer, and there about half are wrong.

## Still open

- `ios-kit`'s `changed` (what an Xcode update changed in the SDK) is not ported.
- Whether the index should hold Objective-C names as well as Swift's. It holds Swift's.
- How a Mac comes by Apple's documentation: here it was present, and the advice to open Xcode's
  Developer Documentation window when it is not was not tried on a Mac without it.
