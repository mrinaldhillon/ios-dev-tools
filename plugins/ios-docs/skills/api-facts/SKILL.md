---
name: api-facts
description: "Where to look up what Apple documents: the installed SDK for names, signatures and availability, Apple's guides for behaviour, release notes, samples, SF Symbols, the Style Guide, and Swift's own guides. Load before writing code against an API you have not looked up."
---

# Facts about Apple's APIs

The tools are an MCP server and the shell command `ios-docs <tool>`; if it does not resolve,
`${CLAUDE_PLUGIN_ROOT}/bin/ios-docs`.

Look things up yourself with the tools below, while you write, fix or plan.

For the agent `ios-docs:researcher`, write full questions and say what they are for. Claude Code's own `Plan` agent cannot start
another agent: start the researcher yourself, and give the `Plan` agent its answers.

| Question | Look in |
|---|---|
| A question, before anything else | `look-up` with the question in Apple's words and the names of APIs as code: it gives their records, reads the page that fits best and lists the next |
| Does it exist? Its signature, availability, deprecation | `show-api UIImage.Orientation`, `show-api View/padding` |
| What can be called on it | `list-members Gauge`; with `includeInherited`, also what protocols give it |
| I have words and no name | `search-apis`, with `framework` when it is known |
| What a release added | `list-new-apis SwiftUI`; without a framework, a count for each |
| Which framework is there for this | `search-frameworks barcode` |
| Which new or deprecated types my change uses | `check-changes`, before the change is called finished; with `base` for a branch |
| How it is meant to be used | `list-sections /documentation/Vision` lists a framework's guides; `read-guide` with an address reads one |
| Which guide covers a question | `search-guides` with one to three phrases, each a different guess at Apple's wording; `framework` for one, or `higOnly` for the Human Interface Guidelines |
| The Human Interface Guidelines, a build setting | `read-guide /design/Human-Interface-Guidelines/buttons`, `read-guide /documentation/Xcode/build-settings-reference` with `section`: `swift language version` |
| The Swift language: a feature, a compiler error, what a release changed | `search-guides` with `framework`: `swift.org`, or `read-guide` with the address the compiler printed; `list-sections /swift.org` lists the guides |
| How to name an API of your own | `read-guide /swift.org/api-design-guidelines` with `section`: `strive for fluent usage` |
| It looks right and fails, or a release changed how it behaves | `search-release-notes` with words, `framework`, or `kind`: `known` |
| A whole project of Apple's that does this | `search-samples camera capture` |
| The words of a title, a button or an error | `read-guide /design/Human-Interface-Guidelines/writing`, then its kind's section, such as `…/alerts#Content` or `…/buttons#Content`; for capitals, marks and terms `search-style-guide capitalization` |
| A symbol for a button | `search-sf-symbols warning`; with a name, whether it exists and since when. After a change `check-sf-symbols` checks every name in the code |

- Where a guide, an Apple skill or a web page shows another signature, the SDK is right: it is what
  the compiler reads.
- `[iOS 26.0+]` in an answer is since when. Compare it with the project's deployment target: a newer
  API needs `if #available`.
- A short page comes whole: do not then ask for its sections. A long one gives its opening and a list of
  sections. `section` takes words of a title; do not guess an address.
- `search-apis` matches words in names and comments, not meaning. After a miss, try the word Apple would
  use, once, and then `search-guides`. A type's own page says things its record leaves
  out, such as "not available in Simulator": `read-guide Vision/OCRTool`.
- Where the session has Xcode's `DocumentationSearch`, ask that in place of `look-up`: this plugin merges its own search
  into the answer and shortens it, and the two together find more than either. Do not ask both. Where that search
  is refused, as in plan mode when the server is not `xcode-bridge`, use `look-up`.
- In a shell an option has dashes: `--include-inherited`, `--hig-only`. `ios-docs` works inside the sandbox: do not run it with
  the sandbox disabled.
- The index holds Swift names: `UIImage`, not `initWithCGImage:`.
- After an Xcode update an answer ends with a note that it is from an earlier SDK: run
  `ios-docs update-data` (about half a minute). Release notes, the list of samples, the Style Guide and Swift's guides come with
  `ios-docs download-data`, which uses the network.
