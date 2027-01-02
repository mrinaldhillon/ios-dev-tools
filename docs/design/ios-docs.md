# The `ios-docs` plugin: design

How to use it: [../ios-docs.md](../ios-docs.md).

Accepted by the owner on 2026-12-25 in this form; what is built is listed below. It takes over the
SDK half of an earlier tool, `apple-docs`. The plugin is named `ios-docs`, and not `apple-docs`, because
"Apple" is Apple's trademark; the name is the builder's choice and is easy to change.

## The gap it fills

Xcode's MCP server has one documentation tool, `DocumentationSearch`. It returns about 20 ranked
passages for a question, found by meaning, and is good at that (measured below). It cannot say whether a symbol
exists, give a signature with its availability, list a type's members, or say what an iOS release added. A model that
answers those from memory states APIs that do not exist or are deprecated.

This plugin answers them from the iOS SDK installed on the Mac, with no network and no running Xcode.

`DocumentationSearch` also cannot open a page: it returns ranked passages of many, about 29,000 characters for a
question. `search-guides` gives the addresses of the pages on a subject in about 3,200, and `read-guide` reads one, or
one section of it. Each finds some pages that the other misses, so where a session has both, a hook merges the two into one
answer ("One question through every look-up").

The plugin is to be complete in itself (the owner, 2026-12-29): a project that has only `ios-docs`, inside
Xcode or outside, should need no other source for what Apple documents.

## Three decisions, and why

1. **Guides are found by words, and the caller supplies the words.** The plugin has no embeddings and needs
   no language model of its own: its caller is one. `search-guides` takes up to three phrases, asking for three different
   guesses at the page's title or wording in Apple's terms, and merges what they find. Measured below, that finds nearly as much as a search by meaning, in a
   ninth of the text.
2. **Facts from the SDK are built first**, and are the whole of the first release. They come from
   `xcrun swift symbolgraph-extract`, a documented tool with a documented format, so the release
   keeps the suite's rule of public interfaces only.
3. **Guides are read from the database Xcode keeps**, since 0.7.0 (accepted by the owner on
   2026-12-29). The first release left them out, to see whether sessions manage with
   `DocumentationSearch`. The comparison below showed what was missing: 505 of 841 real lookups
   read a guide by its address, which `DocumentationSearch` cannot do. The only offline source is a database under
   `/System/Library/AssetsV2/com_apple_MobileAsset_AppleDeveloperDocumentation`, whose place and form
   Apple does not document, so it is an exception to the suite's rule of public interfaces only.
   Everything assumed about it is in `Sources/DocsKit/Guides.swift`. It is opened read-only, its form
   is checked at each answer, and an answer is refused, naming what to use instead, when it is missing
   or has changed. Nothing else in the plugin fails with it.

Release notes, Apple's sample projects, its Style Guide and SF Symbols are here since 0.13.0, and Swift's own guides since 0.25.0. All but the symbols are not
on a Mac until they are downloaded, and only two commands use the network, `download-data` and `download-sample`. No
MCP tool does, so a question never leaves the Mac. Not here yet: what an Xcode update changed in the SDK.

## What is built

One program, `ios-docs`, as a command and as the MCP server `ios-docs`.

| Tool | Answers |
|---|---|
| `look-up` | A question, taken through the look-ups a reader would make one after another: the SDK's record of each API it names, the page that fits best read, the next pages by address, and release notes on those APIs (see "One question through every look-up") |
| `show-api` | One type or member: whether it exists, its declaration, since which iOS, its deprecation and replacement, its documentation comment. A name may be in any case, without argument labels, with dots (`UIImage.Orientation`), with its module in front, or an address of Apple's documentation. A member a protocol gives the type is found on the type and shown where it is declared. A miss is an error that says the SDK has no such declaration, with the nearest names of the same type |
| `list-members` | What can be called on a type: its own members, and on request those its protocols give it. For a name that two frameworks have, such as `Attachment`, it lists the types and picks none |
| `search-guides` | Which guides cover a subject, best first, each with its address and the line that has most of the words: articles, tutorials, the Human Interface Guidelines, and the openings of frameworks and collections. Of everything, of one framework or of the design guidelines. Under them, up to three pages of types that have the words |
| `read-guide` | A page of Apple's documentation by its address, or one section of it: articles, framework overviews, the Human Interface Guidelines, Xcode's documentation. The address may be the web's, a link's from another guide, or without its beginning (`Vision/recognizing-text-in-images`). A page of up to 16,000 characters comes whole, which nine in ten do; a longer one gives its opening and its sections. `section`, or words after a `#` in the address, finds a section by its title. A declaration that has no page here is answered with its record from the SDK, and any other page that is not there with articles whose titles hold its words. No answer is longer than 60,000 characters; one that is cut says with which `offset` to read on |
| `list-sections` | A page's sections and what they link to, which for a framework is its table of contents |
| `search-apis` | Declarations by name or by words, best match first, optionally in one module or of one kind |
| `list-new-apis` | What an iOS release added: a count for each module, or one module's declarations |
| `list-deprecated-apis` | What a module deprecates, each with what replaces it. A deprecation Apple has announced for no release yet reads "to be deprecated" |
| `check-changes` | The look-ups a change owes: the types in the Swift lines added since a commit that one of the last two iOS releases added, or that are deprecated, each with its declaration and where it is first used |
| `search-frameworks` | The modules of the iOS SDK; with words, those whose name or description holds them, each with what Apple says it is for. When none does, the overviews are searched, so `barcode` finds Vision. Subjects Apple documents that are no module of the SDK (SiriKit) are listed apart |
| `search-release-notes` | Apple's release notes of Xcode and of iOS, for the installed major release and the one before: new, deprecated, known and resolved, by words, by framework or by kind. Notes that hold every word come newest first |
| `search-samples` | Apple's sample projects by words or by framework, each with where its code can be read: on its page, in a folder where it was downloaded, or with `download-sample` |
| `search-style-guide` | Apple's Style Guide. A term gives its entry, in any spelling of its spaces and as a plural too; other words, the entries that hold them, each with the line that has most of the words |
| `search-sf-symbols` | For a symbol's name, since which iOS it exists, its filled or outlined form, an old name's new one, and Apple's words when its use is restricted. For words, the symbols that show it. For a name that does not exist, the five nearest |
| `status` | Which SDK the index was built from, whether that is the installed one, which documentation the guides come from, and what was downloaded and when |

`ios-docs update-data` makes the index. It is a command and not an MCP tool, because it runs longer than
a tool call should; a tool that finds no index says how to build one. `search-guides` needs no such command: it
makes its own index, in about half a second, when it finds none for the documentation on this Mac.

The plugin has a hook that allows its own MCP tools and Xcode's `DocumentationSearch`, so that a session does not ask about each
look-up. They read what is on the Mac and change nothing there but the plugin's own index. A rule that denies them still wins.

### What is downloaded

| Command | What it gets | From |
|---|---|---|
| `download-data` | 23 pages of release notes, the list of 656 samples, and the Style Guide's PDF, about 10 MB in 5 seconds; and 145 pages of Swift's guides, 11 MB in 26 seconds, kept as 1.8 MB | `developer.apple.com`, `help.apple.com`, `docs.swift.org`, `www.swift.org` |
| `download-sample <address>` | One sample's zip, of which code and text are kept | `developer.apple.com`, `docs-assets.developer.apple.com` |

- Only https, only from the hosts above, which holds for a redirect too, with a limit on size and on time. What is sent
  is the address, the name `ios-docs`, and that English is wanted.
- A new file replaces the old one whole. A download that fails, or whose form is not the one expected, leaves the old one
  and says so. An answer from release notes that were downloaded for another SDK says so.
- A sample whose code and text say they are over 256 MB is refused, and a file over 2 MB is left out and named. It is unpacked by the system's `bsdtar`, which writes nothing outside the folder it is given. Links are removed, no
  file is left executable, and nothing of it is built or run.
- The release notes and the list of samples are read from the JSON that Apple's own web pages load, which Apple does not
  document. The Style Guide's web pages refuse programs, and its PDF is what Apple offers for download.
- The PDF has no entries, only lines at places on pages. A line's part is read from its font and its place beside the
  commonest ones. All 1,762 entries are, to the letter, those of the earlier tool's converter, which was checked against the PDF.
- SF Symbols need no download: the list is in the newest iOS simulator, or else in macOS.

### Swift's own guides

`/swift.org` lists them. An address begins with that, so that it is never one of Apple's: `/documentation/Swift` is Apple's page on the standard library.
The web's addresses are taken too, as the compiler prints them for its diagnostics.

| Here | What | Read from |
|---|---|---|
| `/swift.org/book/…` | The Swift Programming Language, with its reference and its revision history, 44 pages | The JSON that its web pages, made by DocC, load |
| `/swift.org/migration/…` | The Swift 6 migration guide, 10 pages | The same |
| `/swift.org/diagnostics/…` | What the compiler's diagnostics mean, 89 pages. Xcode's toolchain has 76 of them in `share/doc/swift/diagnostics`; the web's were taken since one reader does for all three | The same |
| `/swift.org/api-design-guidelines` | The API Design Guidelines. The page tells good examples from bad by colour; here a word says it | HTML |
| `/swift.org/swift-6.4-released` | swift.org's post on the release of the installed Swift, by its first two numbers | HTML |

- Evolution proposals are left out: the post and the book link to those that matter.
- The book says in its title which Swift it is for. On 2027-01-02 that was "6.4 beta", and its newest revision "Updated for Swift 6.4", with Swift 6.4.4 installed.
  The first two numbers are compared, since a third one seldom changes the language. An answer with a page of Swift's says so when the book is for an older Swift, or when it is not known.
- **One search over both.** Swift's pages are rows of the same index as Apple's. Of 531 of Apple's articles, each asked for by its own first sentence, 488 came first before
  Swift's pages were added and 489 after; 520 and 530 were among the first 3 and 8 both times, and no page of Swift's came first. For "typed throws", "Sendable closure" and "sending risks
  causing data races" a page of Swift's comes first; for "actor isolation" and "nonisolated(nonsending)" the second to the eighth page are, mostly, after Xcode's build setting of that name.
  "naming a method" alone does not find the API Design Guidelines among the first 8, and with two more phrases they come first: so the instructions name their address.

Each tool and each option has one name, which says what it does, and an option means the same in every tool
(since 0.12.0). Two models that saw only a list of 22 tasks, and no name, were asked for the command lines they expected:
they agreed on every command but one, and on most options, and the names here are theirs. A command or an option that is not there is
answered with the ones that are.

### The index

- One SQLite file for each SDK build, in `~/Library/Caches/ios-dev-tools/ios-docs/`,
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
  and marks as moved out of it, which tells less. `search-apis`, `list-new-apis` and `list-deprecated-apis` with a framework's name
  cover its parts, and so does a name with the framework in front (`SwiftUI.View`). A framework that does not
  have the name at all is only a hint: `XCTest.XCUIElement` is found, with a line that says
  XCUIAutomation declares it.
- What an overlay declares (`_MapKit_SwiftUI`'s `Map`) Apple's extractor gives twice, under the overlay and
  under the framework. It is kept once, and found under both names.
- A declaration unavailable on iOS is left out. Other platforms' availability is not stored.
- An index of another SDK still answers, and ends its answer by saying so. A new index replaces it.
- An index built by a version of `ios-docs` that wrote other tables is refused, with the command that
  builds it again. 0.7.0 is such a version.

### How `search-guides` finds a page

- The index is SQLite's full-text index, English word endings removed, one file for each release of Apple's
  documentation, beside the SDK's: 112 MB, made in one to two seconds. It has 26,900 pages and sections of guides.
  The pages of single declarations are nine in ten of Apple's, and among the guides they crowd them out: the right
  guide then comes first for 29 of 50 questions, against 42. So the pages of types are a table of their own, and an
  answer ends with the three best. They say what the SDK's comments leave out: that `OCRTool` does not
  work in Simulator is on its page and not in `show-api`.
- Sections that hold only a title or only links are left out: many of the design guidelines' do, and their short
  text would put them first.
- A phrase finds every page that has any of its words. SQLite's ranking (BM25) puts rare words before common ones,
  and a word in the title counts five times one in the text. Looking first for the whole phrase, then for all its
  words, a list of common words to leave out, and splitting names at their capitals were each tried: none changed
  the result by more than two questions, so none is there.
- The phrases' lists are merged by rank (reciprocal rank fusion), so a section that several phrases find comes first.
  A page is listed once, by its best piece. Adding the ranks up for each page was tried, and put the right one first less often.
- Where the index cannot be written, as in a sandbox or on a full disk, it is made in memory for the one answer. One that
  cannot be read is made again.

Measured on the earlier tool's 25 questions that have one known article, each asked of everything and within its framework.
The phrases were written by a model that had not seen the answers. How many of the 50 have the article among the
first 1, 3 and 8 pages:

| Search | 1 | 3 | 8 |
|---|---|---|---|
| `search-guides`, three phrases | 41 | 48 | 50 |
| `search-guides`, the second and third phrase alone | 33 | 44 | 49 |
| `search-guides`, the question as it was asked | 22 | 32 | 38 |
| The earlier tool: words fused with meanings from a model that Ollama runs, the question as asked | 21 | 34 | 41 |
| Xcode's `DocumentationSearch`, the same three phrases, merged | 21 | 40 | 48 |
| Xcode's `DocumentationSearch`, the question as asked | 13 | 23 | 31 |

Until 0.13.0 this page compared `DocumentationSearch` only by the last row, with the question as asked, against
`search-guides` with three phrases. That was unfair.

These articles are well known, and a phrase is sometimes the article's exact title. So the same was done with all 71
different searches that agents had really made. For each search, a model that saw only that tool's own
instructions wrote what to ask. Graders, not told which search had found what, judged the first six pages of each, four for
the earlier tool and `search-guides`, and four again with `DocumentationSearch`. 50 of the 71 had a page that answers. How many of
the 50 each search has one for:

| Search | First page | First 3 | First 6 | The whole answer | Its length |
|---|---|---|---|---|---|
| Xcode's `DocumentationSearch`, one call, written from Apple's instructions to agents | 27 | 39 | 45 | 48 | 29,300 characters, median |
| The same with a guide like the skill `api-facts`, up to three calls | 23 | 39 | 44 | 48 | 64,000 to 81,000 |
| The earlier tool's search with Ollama | 31 | 40 | 45 | 45 | |
| `search-guides`, one call | 29 | 36 | 38 | 42 | about 3,200, and the page to read about 7,600 |

- `DocumentationSearch` finds most, and needs no guide of ours to do so. Its passages are Apple's text itself, where
  `search-guides` gives addresses.
- Of the seven that only it finds, three are one question, about running an iOS app's tests on a Mac, where the phrases came
  limited to another framework than the guide's; and four are pages of APIs, two of them of members, whose names
  `show-api` and `search-apis` take.
- `search-guides` lists the pages of types after its guides, so its first six pages say less than its whole answer. That list
  was added after the first of the two gradings, on the same searches.

### One question through every look-up

`look-up`, and the hook on Xcode's `DocumentationSearch`, do in one step what a reader does in several:

1. The words of the question that are written as code or stand in backticks are looked up in the SDK, up to six, each with its whole comment where that has at most 2,000 characters. A type of one word (`List`) needs the backticks. A member is found by its
   bare name when few have it, all of one framework. A name the SDK does not have is passed over without a word.
2. The question goes to the index of guides as it is. In the hook, that list is merged by rank with the pages `DocumentationSearch` found.
3. The first page is read: whole up to 16,000 characters, as `read-guide` does, else the sections that were found and the one that holds most of the
   question's words, with a list of the others.
4. The next nine pages come as an address and one line, the own page of a type that the question names before the others (since 0.15.0). A sample project is marked as one.
5. Up to two release notes that name one of the APIs and hold two more of the question's words.

The line above that list says what to do when none of them fits: three guesses at Apple's wording for `search-guides`, which on 50 questions with a
known article had it among the first 8 pages for all 50, where the question as it was asked had it for 38.

It stops there. To go on into the page's sections or the next page until the question is answered takes a judgement that
the program cannot make; that is for the model that asked, or for the agent below.

The hook runs after the tool, in Claude Code only, and also for the calls of subagents. It shows the model its own text in place of Xcode's
(`updatedToolOutput`). On an answer it cannot read, a question it finds nothing for, a text that would not be shorter, or any
failure, it prints nothing, and the model gets Xcode's answer as it came. `IOS_DOCS_REFINE=0` switches it off. It takes about a
quarter of a second.

On the same 71 searches, each with the one query that a model wrote from Apple's instructions, run through the built command. Of the
50 that a page answers:

| | It is the first page | It is among those given | Characters, median |
|---|---|---|---|
| `DocumentationSearch` | 27 | 48 | 29,300 |
| `search-guides` with that query | 33 | 46 | about 3,200, and the page to read |
| The hook | 35 | 47 | 11,100, with that page read |

That was before 0.15.0, when a record held the first paragraph of its comment alone. On 269 past questions that name an API, the whole
comment took the median answer from 8,900 to 9,200 characters, and nine in ten stay under 15,500. The page that is read is the same.

The guides' index was asked here with one full question, not three phrases, and did better by it than with the phrases
of the table above (33 against 29 first). The pages that only this run put first were not graded, so the numbers can be a little low.

### The agent `researcher`

The plugin's agent `ios-docs:researcher` reads on Sonnet, in a context of its own, and returns for each question the answer, Apple's
words with their address, the declarations, and what it did not find. The session that asks gets that and none of the pages.

It is an ordinary subagent. Any session or subagent that has the `Agent` tool can start it, and can send it a follow-up by the ID it
came back with, in which it still has what it read; both were tried. A teammate needs an experimental setting of Claude Code
and does not work in `claude -p`.

**Does the agent answer better when it reads Apple's whole passages?** No. It was given 48 of the searches above, once with
`DocumentationSearch`'s passages as they come and without `look-up`, and once with both. Graders on Opus, not told which was which, checked
each answer against the SDK and the guides:

| The agent reads | Right | Incomplete | Wrong | Cost of 24 questions |
|---|---|---|---|---|
| The passages in full | 60 of 72 | 8 | 4 | $2.81 |
| The hook's answer and `look-up` | 74 of 90 | 13 | 3 | $2.00 |

Some questions were run twice, so the totals differ. A third way, the passages in full with the records and pages that only `ios-docs`
has added to them, was right for 41 of 48, as both others were on the same questions, and cost most. It was left out.

**Should a session look things up itself or ask the agent?** Six questions, asked of a session on Fable:

| | Right | Cost | Added to the session's context |
|---|---|---|---|
| Itself, passages in full | 10 of 12 | $1.43 | 51,000 tokens |
| Itself, with the hook | 12 of 12 | $1.49 | 61,000 |
| Through the agent | 19 of 24, one wrong | $0.83 | 4,600 |
| One declaration, itself | right | $0.32, 5 seconds | 1,200 |
| One declaration, through the agent | right | $0.39, 23 seconds | 1,400 |

- The agent is for questions that take reading. For a name it only costs more and takes longer.
- It takes 72 to 85 seconds for the six, where the session itself takes 28 to 36. The look-ups are one or two of those seconds; the
  rest is the model reading, choosing the next look-up and writing. So the skill says to look things up directly, while planning
  too, and the agent's description says to give it many questions, such as those of a large plan, all at once and in the background. What it gains is the session's context.
- It is a little less complete than the larger model that reads for itself. Its answer has the addresses, so what a decision hangs on can
  be read again.
- In a session's own context the hook saved nothing here. With pages cut to 6,000 characters it did ($1.17), and 8 of 12 answers
  were right.
- These are few questions, and two runs of the same thing differ by as much as the ways do in the first table.

**Which model, and which brief?** Both tables above are of the agent's first text. It asked for one to three sentences and said nothing of
covering every part of a question, nor of where to look before calling something missing. The text since 0.14.1 does. Tried on 24 of the
searches, as they were typed, twice for each row:

| | Right | Incomplete | Wrong | Six questions, median |
|---|---|---|---|---|
| Haiku, first text | 11 of 48 | 27 | 10 | 45 seconds |
| Haiku, new text | 14 of 48 | 17 | 17 | 63 |
| Sonnet, first text | 38 of 48 | 9 | 1 | 61 |
| Sonnet, new text | 43 of 48 | 4 | 1 | 113 |

- Haiku costs a fifteenth to a twentieth, and says too often that something is not there which is. The agent stays on Sonnet, at medium effort.
- The new text takes longer with bare search words only. With six questions written out it took 43 seconds against 42 (three runs each, not graded).
- Low effort, and checking all names in one round, saved no time (one run each).
- A session run as this agent (`claude -p --agent`) is asked by Claude Code for a line on its progress, and sometimes ends with it. A
  subagent is not, so measure it as one.

### Who is told how to word a question

This plugin's search matches words, so a question does best in the words of Apple's documentation, with the names of APIs as in code. That is said where
a caller reads it, before it asks where that is possible:

- In the parameters of `look-up` and `search-guides`, which nobody can call without having read them.
- In the server's instructions. A session has them from its start; a subagent is given them only after its first round of tool calls, as Claude Code 2.1.358
  records it, so its first search is written without them.
- In the answer: the line above, which also stands in the answer that the hook gives in place of `DocumentationSearch`'s. Xcode describes that tool's
  `query` as "The search query" and no more.

### In plan mode

Claude Code refuses a tool in plan mode unless its server lists it with `readOnlyHint`, and a hook that allows the call does not change
that. Until 0.14.2 no tool here had the mark: the agent `researcher`, started in plan mode, was refused seven look-ups and gave up, and the session read
the SDK's interface files with `grep`. All of them have it now (the one file they may write is this plugin's own search index).
Xcode's `DocumentationSearch` has no such mark from Apple. The plugin `xcode-bridge` adds it since 0.15.0; from any other server, Xcode's own plugin among
them, plan mode refuses it, and the agent asks `look-up`.

Who can start the agent there: the session can. Claude Code's `Plan` agent cannot start any agent, and uses these tools itself.

Six sessions were given a task and no word on where to look. None loaded the skill: what steered them was the server's
instructions, so the rule on when to use the agent was put there too. Since 0.22.0 it stands in the agent's description alone. One plan for a whole feature, on Opus, once each: 21 seconds and $0.49 when the session looked things up
itself, 151 seconds and $0.93 through the agent, which made 111 look-ups. The two plans were not graded.

**One agent for several askers?** Two agents sent a question each to one running researcher (`claude -p`, once). It answered both in one report,
which went to the main session, and neither asker got anything. So each agent that needs one starts its own.

### Checking a quoted sentence was tried and left out

Agents read again the pages that another agent took a fact from. A tool that confirms a quoted sentence, with the
paragraph around it, was built to spare them that, and worked: it found 845 of 846 sentences copied from 300 pages. Then six
checkers ruled on the same sixteen facts that agents had written down, two without it and four with it, under two
wordings of the instruction. All six gave the same rulings, and read about 128,000 tokens each without it, 132,000 and
108,000 with it, where the two without it differ by 50,000 between themselves. To judge whether a fact says more than Apple does,
they opened the pages anyway.

### What `check-changes` counts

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
  the file does not import. Look those up with `show-api`.
- It keeps no record of what a session has looked up, so it lists a type that was.
- `git` gives it only names and stored texts, and the comparison is its own. `git diff` would start the
  programs that a repository's own settings name, which a question must not.

### Measured, on Xcode 27.3 and an Apple silicon Mac

| | |
|---|---|
| Building the index of the whole SDK | 30 to 37 seconds, 352 modules, four at a time |
| What it holds | 218,341 declarations of 335 modules, each once; 17 modules hold no public declaration; none failed |
| The same SDK in the earlier tool's index | 221,520 declarations of 335 modules, 3,179 of them twice |
| The file | 221 MB |
| One lookup, from the command line | 35 to 70 milliseconds; a guide 28 (median); `search-frameworks` with words 100; `check-changes` over 200 commits of an app 1.3 seconds |
| Cost in a session's context | 17 tools: about 10,000 characters of definitions and 254 words of instructions; and the skill `api-facts`, about 690 words when it is loaded |

### Tests

Tests on a made-up SDK, made-up pages and a made-up PDF: what the index keeps and leaves out, each tool's answer, a
module that cannot be read, a change in a made-up git repository, an index of another SDK, no index at all, and documentation that is missing
or has another form. `scripts/live-docs` runs the built program on the real SDK and reads every fifth
article of the real documentation, and downloads the release notes, the list of samples, the Style Guide and Swift's guides; run it after an
Xcode update. The tests ask nothing of the network.

### Compared with the earlier `apple-docs` on real use (2026-12-29)

A log of 841 real lookups, most of them in one long session that worked with Apple's
language models, was replayed on 0.5.2, and its page reads again on 0.7.0.

| What was asked | Lookups | Here |
|---|---|---|
| A type or member (`show`) | 174 | All 122 different names `apple-docs` found are found, as they were typed. Before 0.5.2 it missed 44 of them, written with dots or with the module in front |
| A type's members | 52 | All 28 different types it found (26 before 0.5.2), and 12 it did not |
| Declarations by words | 6 | An answer to each of the 6; for 3 another declaration comes first |
| A guide or one section of it (`page`) | 505 | With `read-guide`, every page and section `apple-docs` found, with no word of Apple's text lost, and 2 pages it did not find. 5 guessed addresses of sections that do not exist are refused with the page's real sections, where `apple-docs` gave the page. Before 0.7.0 the only way was `DocumentationSearch`, which returned 128 of the 136 sections of guides when asked by title, and the whole of 16 of the 35 guides. Its answer has about 34,000 characters, where the section alone has about 1,800 (medians) |
| Guides by words, or a question | 47 | `DocumentationSearch` returned one of `apple-docs`' first five pages for 42 |
| Release notes | 27 | `search-release-notes` since 0.13.0; `DocumentationSearch` did not return them for three questions tried |
| The HIG | 0 | `read-guide` reads it |
| The Style Guide, samples, SF Symbols | 0 | Each has its search since 0.13.0 |

For the last 60, 200 and 400 commits of the app those lookups were made for, `check-changes` names 20, 30 and 31 types. The earlier tool's own named two
more, in files that had only moved.

### Search by meaning stays out

The earlier tool's search fused SQLite's full text with meanings from a model that Ollama ran, and the suite takes nothing
from Homebrew. Apple's own on-device model for meanings (`NLContextualEmbedding`), fused with words, had the article
among the first 8 pages for 31 of the 50 questions above. What a caller's phrases do in place of a model is measured
under "How `search-guides` finds a page".

### Why release notes are here

Xcode's documentation (367 pages) comes with the guides at no cost, and is about the developer's
setup and tools: 1 of the 505 page reads above was one of it. Release notes are not in the database and
need the network. Xcode's are about tools too. iOS's are not: they list the known and fixed faults of the
frameworks an app uses, and the lookups above looked those up for Foundation Models.

### The order of a page's sections

Apple's store does not say in what order a page has its sections. The program takes the order they were
written in, prose before lists of links and `See Also` last. Compared with 682 pages as Apple renders them,
that is right on all 512 pages written in one go. Pages Apple changed in parts are marked in the
answer, and there about half are wrong.

## Still open

- The earlier tool's `changed` (what an Xcode update changed in the SDK) is not ported.
- Whether the index should hold Objective-C names as well as Swift's. It holds Swift's.
- How a Mac comes by Apple's documentation: here it was present, and the advice to open Xcode's
  Developer Documentation window when it is not was not tried on a Mac without it.
