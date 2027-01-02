---
name: swift-lsp-tool
description: "What Claude Code's LSP tool answers about Swift, and what it cannot. Load before the first LSP call on a .swift file, and when an answer is empty or looks wrong."
allowed-tools: Bash(xcsym status)
---

# The LSP tool on Swift

Ask it for the type at a position and for a file's outline. Who uses a symbol, and what overrides it or
conforms to it, ask this plugin's MCP tools first, starting with `find_symbol`.

| File | What `LSP` answers |
|---|---|
| In a Swift package | everything: `documentSymbol`, `hover`, `goToDefinition`, `findReferences`, calls |
| In an app's own target | the same. `issues` answers for it too |
| The same, where `xcsym status` has no line `app files: the targets of …` | `documentSymbol` only. The server has no build settings for it: other answers are empty or wrong |

- **Compiler errors do not arrive by themselves**, since they would reach every session and agent while
  another is still editing. The agent that made the edit asks: this plugin's MCP tool `issues` for
  the files edited (Xcode's `XcodeRefreshCodeIssuesInFile` for an app target's where the table's last row holds), and
  `BuildProject` when the change is done, since both look only at the files they are given. From a shell: `${CLAUDE_PLUGIN_ROOT}/bin/xcsym issues FILE ...`.
  A package whose dependencies are not resolved is not checked: run the `swift package` command that it names.
- `character` has to be on the name itself. On a word before it, such as `public` or `class`, the answer is empty.
- An answer follows every change on disk, by an edit, the shell or git. Nothing has to be reopened.
- One side of each `#if` is read. In a project with an iPhone app at its root that is the iPhone's:
  uses inside `#if os(macOS)` or `#if targetEnvironment(simulator)` are missing. Search for those by text.
- An empty `findReferences` is no proof that nothing uses a symbol. Search the text too before a rename or a deletion.
- The first answers about a large package can be incomplete until its first index is built.
- A package made after the session started can lose its answers after the first one, until the next session.
- `${CLAUDE_PLUGIN_ROOT}/bin/xcsym status` says which packages the server is told of, for which platform, and how fresh the index is.
- One server serves `.swift`: where another Swift language plugin (`swift-lsp`) is on, turn it off.
