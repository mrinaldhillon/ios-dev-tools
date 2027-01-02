public import Foundation
import LanguageServerKit
import SwiftSyntax
public import ToolKit

/// A declaration as it stands in a file.
struct Declaration {
    let kind: String
    /// As written; a function's has its argument labels.
    let name: String
    let lines: ClosedRange<Int>
    let depth: Int
    /// What the index calls it, without labels, and the line it has for it: that of the name. A `let` can give several.
    let named: [(name: String, line: Int)]
    /// The parser had to guess in it, so its last line can be another's.
    let hasError: Bool
}

extension SwiftText {
    /// Every declaration in the order of the source but for imports, operators and the variables inside a function's body.
    var declarations: [Declaration] {
        let places = SourceLocationConverter(fileName: "", tree: tree)
        func line(_ position: AbsolutePosition) -> Int { places.location(for: position).line }
        var found: [Declaration] = []

        func add(_ node: some SyntaxProtocol, _ kind: String, _ name: String, _ tokens: [TokenSyntax] = [], at depth: Int) {
            found.append(Declaration(
                kind: kind, name: name, lines: line(node.positionAfterSkippingLeadingTrivia)...line(node.endPositionBeforeTrailingTrivia), depth: depth,
                named: tokens.map { (Self.name(of: $0), line($0.positionAfterSkippingLeadingTrivia)) }, hasError: node.hasError))
        }
        // A subscript takes a label only where the parameter has two names, and an operator none: of these one name is no label.
        func labels(_ parameters: FunctionParameterListSyntax, oneNameIsLabel: Bool = true) -> String {
            "(" + parameters.map { (!oneNameIsLabel && $0.secondName == nil ? "_" : Self.name(of: $0.firstName)) + ":" }.joined() + ")"
        }
        func conditional(_ node: IfConfigDeclSyntax, _ depth: Int, isBody: Bool) {
            for clause in node.clauses {
                switch clause.elements {
                case .statements(let statements): walk(statements, depth, isBody: isBody)
                case .decls(let members): walk(members, depth)
                default: break
                }
            }
        }
        func walk(_ members: MemberBlockItemListSyntax, _ depth: Int) { for member in members { walk(member.decl, depth) } }
        func walk(_ statements: CodeBlockItemListSyntax, _ depth: Int, isBody: Bool) {
            for statement in statements {
                if let node = statement.item.as(DeclSyntax.self) { walk(node, depth, isBody: isBody) } else if !isBody, let macro = statement.item.as(MacroExpansionExprSyntax.self) { expansion(macro, depth) }
            }
        }
        // `#Preview` and the like, which declare what the macro makes of them.
        func expansion(_ node: some FreestandingMacroExpansionSyntax, _ depth: Int) {
            let given = node.arguments.trimmedDescription.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            add(node, "", "#\(Self.name(of: node.macroName))" + (given.isEmpty ? "" : "(\(given.prefix(60)))"), at: depth)
        }
        func walk(_ node: DeclSyntax, _ depth: Int, isBody: Bool = false) {
            if let node = node.as(IfConfigDeclSyntax.self) { return conditional(node, depth, isBody: isBody) }
            if let node = node.as(ExtensionDeclSyntax.self) {
                let condition = node.genericWhereClause.map { " " + $0.trimmedDescription } ?? ""
                add(node, "extension", node.extendedType.trimmedDescription + condition, at: depth)
                walk(node.memberBlock.members, depth + 1)
            } else if let node = node.as(FunctionDeclSyntax.self) {
                let isOperator = if case .identifier = node.name.tokenKind { false } else { true }
                add(node, "func", Self.name(of: node.name) + labels(node.signature.parameterClause.parameters, oneNameIsLabel: !isOperator), [node.name], at: depth)
                if let body = node.body { walk(body.statements, depth + 1, isBody: true) }
            } else if let node = node.as(InitializerDeclSyntax.self) {
                add(node, "", "init\(node.optionalMark?.text ?? "")" + labels(node.signature.parameterClause.parameters), [node.initKeyword], at: depth)
                if let body = node.body { walk(body.statements, depth + 1, isBody: true) }
            } else if let node = node.as(DeinitializerDeclSyntax.self) {
                add(node, "", "deinit", [node.deinitKeyword], at: depth)
            } else if let node = node.as(SubscriptDeclSyntax.self) {
                add(node, "", "subscript" + labels(node.parameterClause.parameters, oneNameIsLabel: false), [node.subscriptKeyword], at: depth)
            } else if let node = node.as(VariableDeclSyntax.self) {
                guard !isBody else { return }
                let names = node.bindings.flatMap { $0.pattern.tokens(viewMode: .sourceAccurate) }.filter { $0.parent?.is(IdentifierPatternSyntax.self) == true }
                add(node, node.bindingSpecifier.text, names.map(Self.name(of:)).joined(separator: ", "), names, at: depth)
            } else if let node = node.as(EnumCaseDeclSyntax.self) {
                let names = node.elements.map { element in
                    Self.name(of: element.name) + (element.parameterClause.map { "(" + $0.parameters.map { ($0.firstName.map(Self.name(of:)) ?? "_") + ":" }.joined() + ")" } ?? "")
                }
                add(node, "case", names.joined(separator: ", "), node.elements.map(\.name), at: depth)
            } else if let node = node.as(MacroDeclSyntax.self) {
                add(node, "macro", Self.name(of: node.name) + labels(node.signature.parameterClause.parameters), [node.name], at: depth)
            } else if let node = node.as(MacroExpansionDeclSyntax.self) {
                expansion(node, depth)
            } else if let type = node.asProtocol((any DeclGroupSyntax).self), let name = node.asProtocol((any NamedDeclSyntax).self)?.name {
                add(node, type.introducer.text, Self.name(of: name), [name], at: depth)
                walk(type.memberBlock.members, depth + 1)
            } else if let alias = node.as(TypeAliasDeclSyntax.self) {
                add(node, "typealias", Self.name(of: alias.name), [alias.name], at: depth)
            } else if let type = node.as(AssociatedTypeDeclSyntax.self) {
                add(node, "associatedtype", Self.name(of: type.name), [type.name], at: depth)
            }
        }
        walk(tree.statements, 0, isBody: false)
        return found
    }

    var hasError: Bool { tree.hasError }
}

/// The last line of the declaration that the index has at a line of a Swift file. Nil where the file has no such declaration there any more, as
/// after an edit, or an error in it.
func lastLine(of name: String, at line: Int, in declarations: [Declaration]) -> Int? {
    let base = RenamePlanner.baseName(of: name)
    return declarations.first { !$0.hasError && $0.named.contains { $0.name == base && $0.line == line } }?.lines.upperBound
}

/// The declarations of a Swift file on disk; none of a file that is no Swift or not there.
func declarations(in path: String) -> [Declaration] {
    guard path.hasSuffix(".swift"), let text = FileManager.default.contents(atPath: path) else { return [] }
    return SwiftText([UInt8](text)).declarations
}

/// What a Swift file declares, from its text alone, under the name it was asked by.
public func outline(of path: String, as name: String) throws -> String {
    guard path.hasSuffix(".swift") else { throw ToolKit.Refusal("\(name) is no Swift file: Claude Code's `LSP` tool answers for it, with `documentSymbol`") }
    var state = stat()
    guard stat(path, &state) == 0, state.st_mode & S_IFMT == S_IFREG, let text = FileManager.default.contents(atPath: path) else {
        throw ToolKit.Refusal("\(name): there is no such file")
    }
    let parsed = SwiftText([UInt8](text)), newline = UInt8(ascii: "\n")
    let count = text.count { $0 == newline } + (text.isEmpty || text.last == newline ? 0 : 1)
    let lines = parsed.declarations.map { one in
        let place = one.lines.count == 1 ? "\(one.lines.lowerBound)" : "\(one.lines.lowerBound)-\(one.lines.upperBound)"
        return String(repeating: "  ", count: one.depth) + place + " " + (one.kind.isEmpty ? "" : one.kind + " ") + one.name
    }
    return (["\(name), \(count) lines" + (parsed.hasError ? ". It does not parse cleanly: near the error, names and last lines can be wrong" : "")]
        + (lines.isEmpty ? ["no declaration"] : lines)).joined(separator: "\n")
}

/// The tool, for a file of the session's project.
public func fileOutlineTool(directory: String = FileManager.default.currentDirectoryPath, run: @escaping Runner = SystemCommand.run) -> Tool {
    Tool(
        name: "file_outline",
        description: "The outline of a Swift file: its declarations with their line ranges, to read part of a large file. Each has its kind and its name with "
            + "argument labels, nested as in the source. It is read from the source alone, so a file that does not compile has one too.",
        inputSchema: ["type": "object", "required": ["file"], "properties": [
            "file": ["type": "string", "description": "a .swift file in this project, absolute or from the session's folder"]]],
        readOnly: true, goesByFolder: { ($0["file"] as? String)?.hasPrefix("/") == false }
    ) { input in
        guard let name = input["file"] as? String, !name.isEmpty else { throw ToolKit.Refusal("file: the path of a Swift file") }
        let path = real(name.hasPrefix("/") ? name : (Call.folder ?? directory) + "/" + name)
        guard folders(ofSessionIn: directory, run: run).contains(where: { isIn(path, $0) }) else { throw ToolKit.Refusal("\(name) is outside this session's project") }
        return .text(try outline(of: path, as: name))
    }
}
