public import Foundation
import LanguageServerKit

/// What the hook before a text search adds to the conversation: the tools that answer when Claude is about to search a project's Swift
/// or Objective-C source for a symbol, and when a word search is needed all the same. Never a decision: the search goes ahead either way.
///
/// It speaks once for each session and each subagent, and again after a compaction, and only where the project has an index: `startNote`
/// leaves a mark for that, which the note uses up. And only when both hold:
/// - the search covers the project's Swift or Objective-C files: by a glob, a file type, a wildcard, or a Sources or Tests folder. Not
///   inside a file already chosen, where a text search is the right tool, not as a filter on a pipe (a build log), and not in a past
///   commit, which the index does not hold;
/// - what it looks for is a symbol by its form: a declaration word with a name (`func refresh`), or a name that mixes capitals and small
///   letters (`UnitReader`, `.fetchUser(`), alone or as at least half of a list. A plain lowercase word can be a function or just text,
///   and gets no note, nor does an English phrase such as `let the user`.
///
/// These forms come from some 1,200 searches Claude made in Swift projects: about half looked for a symbol.
///
/// `tool` is `grep`, `rg` or `git-grep`, the one command of a shell line that this start is for: hooks.json starts the hook once for each.
/// Without it the event is the Grep tool's, which Claude Code has on macOS only when a session asks for it.
public func searchNote(_ event: [String: Any], for tool: String? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) -> [String: Any]? {
    guard let mark = markFolder(event, Settings.read(environment).settings), isDirectory(mark), let input = event["tool_input"] as? [String: Any] else { return nil }
    /// Each byte as one character: a pattern need not be text, and a line's end after a return stays a character of its own.
    func field(_ name: String) -> String {
        let bytes = (input[name] as? String ?? "").utf8.reversed().drop { $0 == UInt8(ascii: "\n") }.reversed()
        return String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) }))
    }
    var search = TextSearch()
    let names = if let tool { search.names(inShell: field("command"), for: tool) } else {
        search.names(pattern: field("pattern"), glob: field("glob"), type: field("type"), folder: field("path"))
    }
    // Of two searches at the same time, one removes the mark and speaks.
    guard !names.isEmpty, rmdir(mark) == 0 else { return nil }
    return ["hookEventName": "PreToolUse", "additionalContext": searchText(of: names)]
}

/// Whether the event's text can hold a search of Swift or Objective-C at all. Most searches end here.
public func mayBeSearch(_ event: Data) -> Bool {
    let text = String(decoding: event, as: UTF8.self).lowercased()
    return ["swift", "objc", ".m", "sources", "tests"].contains(where: text.contains)
}

func searchText(of names: String) -> String {
    "[xcsym] This text search looks for a symbol (\(names)). xcsym's find_symbol says where the project declares it, and find_references, with that usr "
        + "or the name of an Apple API, who uses it, without comments, strings and namesakes; a rename, a deletion or a signature change needs both searches."
}

private func isDirectory(_ path: String) -> Bool {
    var state = stat()
    return stat(path, &state) == 0 && state.st_mode & S_IFMT == S_IFDIR
}

/// One text search: what it looks for, and whether that is in Swift or Objective-C files.
private struct TextSearch {
    /// An option named files, and some of them are Swift or Objective-C.
    private var isTyped = false, isSwift = false
    /// A folder or a wildcard of the command stands for such files.
    private var hasFolder = false
    /// In the pattern a bare parenthesis groups.
    private var isExtended = false
    private var tool = "", answer = ""

    /// Of the Grep tool's own fields: the symbols it looks for, or nothing.
    mutating func names(pattern: String, glob: String, type: String, folder: String) -> String {
        isExtended = true
        if !glob.isEmpty { choose("--glob", glob) }
        if !type.isEmpty { choose("--type", type) }
        return isSwift || !isTyped && isFolder(folder) ? symbols(pattern) : ""
    }

    /// Of the first such search by `tool` in a shell line.
    mutating func names(inShell line: String, for tool: String) -> String {
        self.tool = tool
        for command in commands(of: line) where answer.isEmpty { read(command) }
        return answer
    }

    // MARK: What the search looks for

    /// A name of capitals and small letters, or several joined by dots; not a file name.
    private func isSymbol(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count > 1, ["swift", "m", "mm", "h", "md", "json", "yml", "yaml", "txt", "plist", "sh", "py"].contains(parts.last) { return false }
        return parts.allSatisfy { $0.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil } && parts.contains { $0.contains(/[a-z]/) && $0.contains(/[A-Z]/) }
    }

    private let declaration = /(?:^|[^A-Za-z0-9_.])(func|class|struct|enum|protocol|actor|extension|typealias|associatedtype|macro|var|let|case) +([A-Za-z_][A-Za-z0-9_][A-Za-z0-9_]+)/
        .matchingSemantics(.unicodeScalar)
    private let modifiers = /[^A-Za-z]*((public|private|internal|fileprivate|open|package|static|final|class|override|lazy|weak|unowned|nonisolated|indirect|if|guard|while|for|else)[^A-Za-z]+)*[a-z]?/
        .matchingSemantics(.unicodeScalar)

    /// The name after a declaration word, or nothing. A lowercase name is one only where the words around it are code: "let user =", not
    /// "let the user".
    private func declared(_ text: String) -> String {
        var text = text
        while let found = text.firstMatch(of: declaration) {
            let word = found.1, name = found.2, scalars = text.unicodeScalars
            let before = String(text[..<scalars.index(after: found.range.lowerBound)]), after = String(text[found.range.upperBound...])
            if ["func", "class", "struct", "enum", "protocol", "actor", "extension", "var", "let", "case", "static", "final", "init", "some", "any"].contains(name) {
                text = name + after
                continue
            }
            if after.unicodeScalars.first == TextSearch.open { return "" }
            if word == "func" { return String(name) }
            let hasCapital = name.contains(/[A-Z]/)
            if !["var", "let", "case"].contains(word) {
                if hasCapital { return String(name) }
            } else if hasCapital || after.prefixMatch(of: /\ *([:=({,<\u{2}]|\z)/.matchingSemantics(.unicodeScalar)) != nil, before.wholeMatch(of: modifiers) != nil {
                return String(name)
            }
            text = after
        }
        return ""
    }

    /// Stands for characters that a pattern leaves open: "\w*Reader" is no name.
    private static let open = Unicode.Scalar(1)
    /// Stand for a parenthesis that groups nothing, so that it stays one.
    private static let left = UInt8(2), right = UInt8(3)

    /// A pattern with its groups written out: "(load|save)User" is "loadUser|saveUser".
    private func writtenOut(_ pattern: String) -> String {
        func has(_ bytes: some Collection<UInt8>, _ start: String) -> Bool { bytes.starts(with: start.utf8) }
        let bar = UInt8(ascii: "|"), opening = UInt8(ascii: "("), closing = UInt8(ascii: ")"), repeats = Array("?*+".utf8)
        var p = pattern.unicodeScalars.map { UInt8($0.value) }, rounds = 0
        while let first = p.lastIndex(of: opening) {
            rounds += 1
            if rounds > 40 || p.count > 4000 { return "" }
            let before = p[..<first]
            guard let last = p[first...].firstIndex(of: closing) else { p[first] = Self.left; continue }
            var body = p[(first + 1)..<last], rest = p[(last + 1)...]
            if ["?=", "?!", "?<=", "?<!"].contains(where: { has(body, $0) }) { p = Array(before + rest); continue }
            let isRepeated = rest.first.map(repeats.contains) ?? false
            if !body.contains(bar), !has(body, "?:"), !isRepeated {
                (p[first], p[last]) = (Self.left, Self.right)
                continue
            }
            if has(body, "?:") { body = body.dropFirst(2) }
            if isRepeated { rest = rest.dropFirst() }
            // The branch the group stands in: back to a "|" or "(" of its own level.
            var depth = 0, from = first
            while from > 0 {
                let c = p[from - 1]
                if c == closing { depth += 1 } else if depth > 0, c == opening { depth -= 1 } else if depth == 0, c == opening || c == bar { break }
                from -= 1
            }
            let to = rest.firstIndex { $0 == bar || $0 == closing } ?? rest.endIndex
            let choices = body.isEmpty ? [] : body.split(separator: bar, omittingEmptySubsequences: false)
            let all = choices.map { p[from..<first] + $0 + rest[..<to] }.joined(separator: [bar])
            p = Array(p[..<from] + all + rest[to...])
        }
        return String(String.UnicodeScalarView(p.map { Unicode.Scalar($0) }))
    }

    /// The symbols of a pattern joined by ", ", when they are at least half of it.
    private func symbols(_ pattern: String) -> String {
        if pattern.contains(/TODO|FIXME|MARK:/) { return "" }
        var p = pattern
        func replace(_ found: Regex<Substring>, with text: String) { p = p.replacing(found.matchingSemantics(.unicodeScalar), with: text) }
        replace(/\\s|\[\[:(?:space|blank):\]\]/, with: " ")
        replace(/\\[bB<>]/, with: "")
        replace(/\\[wWdDS]/, with: "\u{1}")
        replace(/\\[\]\[]/, with: " ")
        replace(/\[\^[^\]]*\]|\[[^\]A-Za-z0-9]*\]/, with: " ")
        replace(/\[[^\]]*-[^\]]*\]/, with: "\u{1}")
        if isExtended {
            replace(/\\\(/, with: "\u{2}")
            replace(/\\\)/, with: "\u{3}")
        }
        replace(/\\/, with: "")
        replace(/\ [*+?]/, with: " ")
        replace(/\u{1}[*+?]/, with: "\u{1}")
        p = writtenOut(p)
        let parts = p.split(separator: "|", omittingEmptySubsequences: false)
        var found = 0, names: [String] = []
        for part in parts {
            let text = part.replacing(/\ \ +/.matchingSemantics(.unicodeScalar), with: " ").unicodeScalars.drop { $0 == "^" || $0 == " " }
            var name = String(text)
            if name.hasPrefix("@") || name.hasPrefix("import ") { continue }
            let declared = declared(name)
            if !declared.isEmpty { name = declared } else {
                // A call with its first label: fetchUser(id:
                if name.prefixMatch(of: /[\ .]*[A-Za-z_][A-Za-z0-9_.]*\u{2}[A-Za-z_][A-Za-z0-9_]*:/) != nil { name = String(text.prefix { $0 != "\u{2}" }) }
                let front = "] .:<>({[\u{2}\u{3}-".unicodeScalars, back = "] .:<>(){}?!=,$*+\u{2}\u{3}[".unicodeScalars
                let bare = name.unicodeScalars.drop(while: front.contains).reversed().drop(while: back.contains).reversed()
                name = String(String.UnicodeScalarView(bare))
                guard isSymbol(name) else { continue }
            }
            found += 1
            if !names.contains(name) { names.append(name) }
        }
        return found > 0 && found * 2 >= parts.count ? names.prefix(3).joined(separator: ", ") : ""
    }

    // MARK: Where it looks

    /// A file name or a glob, also a list, as *.{h,m} or *.swift,*.md.
    private func isSwift(_ text: String) -> Bool { text.lowercased().contains(/\.(swift|mm?)([,}\ ]|\z)|[{,](swift|mm?)[,}]/.matchingSemantics(.unicodeScalar)) }
    private func isFolder(_ text: String) -> Bool { text.contains(/(^|\/)(Sources|Tests)(\/|\z)/) && !text.contains(/\.[A-Za-z0-9]+\z/) }

    /// An option that says which files are searched.
    private mutating func choose(_ option: String, _ value: String) {
        if value.hasPrefix("!") { return }
        isTyped = true
        if ["-t", "--type"].contains(option) ? ["swift", "objc", "objcpp"].contains(value.lowercased()) : isSwift(value) { isSwift = true }
    }

    // MARK: The shell command

    private struct Word { var text = "", isQuoted = false }

    /// Reads one simple command, and sets the answer when it is the search.
    private mutating func read(_ words: [Word]) {
        func text(_ at: Int) -> String { at < words.count ? words[at].text : "" }
        var i = 0
        while i < words.count, text(i).prefixMatch(of: /[A-Za-z_][A-Za-z0-9_]*=/) != nil || ["command", "time", "do", "then", "else", "if", "while", "!"].contains(text(i)) { i += 1 }
        var name = String(text(i).split(separator: "/", omittingEmptySubsequences: false).last ?? "")
        if name == "git", text(i + 1) == "grep" { name = "git-grep"; i += 1 }
        guard name == tool else { return }
        (isTyped, isSwift, hasFolder, isExtended) = (false, false, false, name == "rg")
        var pattern: String?, hasEnded = false, places = 0
        i += 1
        while i < words.count {
            defer { i += 1 }
            let word = text(i)
            func next() -> String { i += 1; return text(i) }
            if !words[i].isQuoted, word.prefixMatch(of: /[&0-9]?[<>]/) != nil {
                if word.hasSuffix(">") || word.hasSuffix("<") { i += 1 }
            } else if !hasEnded, word == "--" {
                hasEnded = true
                if name == "git-grep", places > 0 { return }
            } else if !hasEnded, word.hasPrefix("-"), word != "-" {
                if word.contains(/^--files\z|^-[A-Za-z]*[vf]\z|^--(invert-match|file)/) { return }
                if word.contains(/^-[A-Za-z]*[EP]|^--(extended|perl)-regexp\z/) { isExtended = true }
                if word.contains(/^-[A-Za-z]*e\z|^--regexp\z/) {
                    pattern = (pattern.map { $0 + "|" } ?? "") + next()
                } else if ["-g", "-t", "--glob", "--iglob", "--type", "--include"].contains(word) {
                    choose(word, next())
                } else if let option = word.prefixMatch(of: /(--(?:glob|iglob|type|include))=/) {
                    choose(String(option.1), String(word[option.range.upperBound...]))
                } else if name == "rg", word.contains(/^-[gt]./.dotMatchesNewlines()) {
                    choose(String(word.unicodeScalars.prefix(2)), String(word.unicodeScalars.dropFirst(2)))
                } else if takesValue(word) { i += 1 }
            } else if pattern == nil {
                pattern = word
            } else {
                // git grep takes commits before the folders, or before a "--".
                if name == "git-grep", !hasEnded {
                    if word.contains(/^(HEAD|main|master|[0-9a-f]+|v?[0-9]+\.[0-9.]+.*|origin\/.*)\z|[~^]|@\{/.dotMatchesNewlines()), word.wholeMatch(of: /[a-f]+/) == nil { return }
                    places += 1
                }
                if word.contains("*") && isSwift(word) || !isTyped && isFolder(word) { hasFolder = true }
            }
        }
        // A folder counts only when no option names other files, wherever it stands.
        if let pattern, isSwift || hasFolder && !isTyped { answer = symbols(pattern) }
    }

    /// Whether the word after this option is its value.
    private func takesValue(_ option: String) -> Bool {
        if option.contains(/^--(max-count|context|after-context|before-context)\z/) { return true }
        return tool == "rg"
            ? option.contains(/^-[A-Za-z]*[ABCmrEjMdT]\z|^--(replace|sortr?|colors?|max-(depth|columns|filesize)|threads|encoding|engine|type-(not|add)|ignore-file|pre(-glob)?|(context|path)-separator)\z/)
            : option.contains(/^-[A-Za-z]*[ABCmdD]\z|^--(exclude(-dir|-from)?|label|binary-files|directories|devices|max-depth|threads)\z/)
    }

    /// The shell line without the text of its here-documents, which is a script or a file. Claude Code starts no hook for a search written in there.
    private func withoutHereDocuments(_ text: String) -> [UInt8] {
        let lines = text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) }
        var kept: [UInt8] = [], i = 0
        while i < lines.count {
            kept += lines[i].unicodeScalars.map { UInt8($0.value) } + [UInt8(ascii: "\n")]
            for document in lines[i].replacing("<<<", with: " ").matches(of: /<<-?[\ \t]*["'\\]?([A-Za-z_][A-Za-z0-9_]*)/.matchingSemantics(.unicodeScalar)) {
                let end = lines[(i + 1)...].firstIndex { line in
                    let bare = line.unicodeScalars.drop { $0 == "\t" }
                    return bare.starts(with: document.1.unicodeScalars) && bare.dropFirst(document.1.unicodeScalars.count).allSatisfy { $0 == " " || $0 == "\t" }
                }
                if let end { i = end }
            }
            i += 1
        }
        return kept
    }

    /// Splits a shell line into simple commands: quotes, backslashes, separators.
    private func commands(of text: String) -> [[Word]] {
        let line = withoutHereDocuments(text)
        // Longer than any search.
        guard line.count <= 8000 else { return [] }
        var commands: [[Word]] = [], words: [Word] = [], word: Word?, quote: Unicode.Scalar?
        func add(_ c: Unicode.Scalar) { word = word ?? Word(); word!.text.unicodeScalars.append(c) }
        func endWord() { if let word { words.append(word) }; word = nil }
        func endCommand() { endWord(); if !words.isEmpty { commands.append(words) }; words = [] }
        var i = 0
        while i < line.count {
            defer { i += 1 }
            let c = Unicode.Scalar(line[i]), d = i + 1 < line.count ? Unicode.Scalar(line[i + 1]) : nil
            switch (quote, c) {
            case (c?, _): quote = nil
            case ("\"", "\\"): if let d, "\"\\$`".unicodeScalars.contains(d) { add(d); i += 1 } else { add(c) }
            case (_?, _): add(c)
            case (nil, "'"), (nil, "\""):
                word = word ?? Word(isQuoted: true)
                quote = c
            case (nil, "#") where word == nil: while i + 1 < line.count, line[i + 1] != UInt8(ascii: "\n") { i += 1 }
            case (nil, "\\"):
                if let d, d != "\n" { add(d) }
                i += 1
            case (nil, " "), (nil, "\t"): endWord()
            case (nil, "&") where d == ">" || word?.text.hasSuffix(">") ?? false: add(c)
            case (nil, "|"), (nil, "&"), (nil, ";"), (nil, "("), (nil, ")"), (nil, "\n"), (nil, "`"): endCommand()
            default: add(c)
            }
        }
        endCommand()
        return commands
    }
}
