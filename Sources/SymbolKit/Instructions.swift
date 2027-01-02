public import LanguageServerKit

/// What Claude reads of the server before its first call: Claude Code loads only this and the tools' names at the start.
public func serverInstructions(settings: Settings) -> String {
    let app = settings.appFiles
    return """
        To find where a Swift or Objective-C symbol is declared, who uses it, what overrides it or conforms to it, or what a change \
        to a file affects, use these tools first, before a text search. Start with `find_symbol`: the other tools take the usr it \
        returns, and `blast_radius` a file. An answer says which files the index misses or has an old version of. Before a rename, a \
        deletion or a signature change, load the skill `xcsym:swift-symbols`: the name also needs a word search then.

        """ + (settings.issues ? """

        The compiler's errors never arrive by themselves. After an edit, ask `issues` for the files you edited, all of them in one \
        call\(app ? "" : ", when they are a Swift package's, and Xcode's `XcodeRefreshCodeIssuesInFile` for an app target's file"), and \
        build when the change is done.

        """ : "") + """

        What type something is at a position, and a file's outline, ask Claude Code's `LSP` tool\
        \(app ? "" : "; for an app target's file it answers `documentSymbol` alone"). Load the skill `xcsym:swift-lsp-tool` before \
        its first call on a Swift file.
        """
}
