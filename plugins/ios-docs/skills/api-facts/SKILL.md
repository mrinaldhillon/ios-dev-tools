---
name: api-facts
description: "Where to look up a fact about an Apple API: the installed SDK for names, signatures and availability, Apple's guides for behaviour. Load before writing code against an API you have not looked up."
---

# Facts about Apple's APIs

The tools are an MCP server and the shell command `ios-docs <tool>`; if it does not resolve,
`${CLAUDE_PLUGIN_ROOT}/bin/ios-docs`.

| Question | Look in |
|---|---|
| Does it exist? Its signature, availability, deprecation | `show UIImage.Orientation`, `show View/padding` |
| What can be called on it | `members`; with `inherited`, also what protocols give it |
| I have words and no name | `search`, with `module` when the framework is known |
| What a release added | `new` with the release, then with `module` |
| Which framework is there for this | `modules` with words: `modules barcode` |
| Which new or deprecated types my change uses | `owed`, before the change is called finished; with `base` for a branch |
| How it is meant to be used | `guide /documentation/Vision` with `contents` lists a framework's guides; `guide` with an address reads one |
| Which guide covers a question | `guides` with three phrases, each a different guess at Apple's wording; `under` for one framework, or `design` for the Human Interface Guidelines |
| The Human Interface Guidelines, a build setting | `guide /design/Human-Interface-Guidelines/buttons`, `guide "/documentation/Xcode/build-settings-reference#swift language version"` |

- Where a guide, an Apple skill or a web page shows another signature, the SDK is right: it is what
  the compiler reads.
- `[iOS 26.0+]` in an answer is since when. Compare it with the project's deployment target: a newer
  API needs `if #available`.
- A short page comes whole: do not then ask for its sections. A long one gives its opening and a list of
  sections. Words after the `#` find a section whose address you do not know; do not guess an address.
- `search` matches words in names and comments, not meaning. After a miss, try the word Apple would
  use, once, and then `guides`. A type's own page says things its record leaves
  out, such as "not available in Simulator": `guide Vision/OCRTool`.
- The index holds Swift names: `UIImage`, not `initWithCGImage:`.
- After an Xcode update an answer ends with a note that it is from an earlier SDK: run
  `ios-docs build` (about half a minute).
