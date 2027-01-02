import IndexStoreDB
import SwiftSyntax

/// A parameter's own name, in the source: of its uses the index holds only those of a name that is its label too.
extension SwiftText {
    struct Use {
        let offset: Int
        /// False for the `_name` of a parameter with an attribute: its property wrapper's, or a member of that name.
        let isSure: Bool
    }

    /// The label and the uses in the body of the function's or initializer's parameter labelled `label`, `offset` being the function's name. The
    /// label alone where the parameter has a name of its own. Nil when there is no such parameter, or a second one.
    func places(ofLabel label: String, functionAt offset: Int) -> [Use]? {
        guard let function = tree.token(at: AbsolutePosition(utf8Offset: offset))?.parent,
              let clause = Self.parameters(of: function) else { return nil }
        let labelled = Array(clause.parameters).filter { Self.name(of: $0.firstName) == label } // the list's own `filter` makes another tree, with other offsets
        guard let parameter = labelled.first, labelled.count == 1 else { return nil }
        return parameter.secondName == nil ? uses(of: parameter, in: function)
            : [Use(offset: parameter.firstName.positionAfterSkippingLeadingTrivia.utf8Offset, isSure: true)]
    }

    /// The parameter whose own name stands at `offset`: where it is written, and the function where the name is the label at its calls. Nil for an
    /// operator's, an enum case's and a macro's.
    func parameter(at offset: Int) -> (uses: [Use], labelOf: Use?)? {
        guard let token = tree.token(at: AbsolutePosition(utf8Offset: offset)), let parameter = token.parent?.as(FunctionParameterSyntax.self),
              token.id == (parameter.secondName ?? parameter.firstName).id else { return nil }
        var node = parameter.parent
        while let current = node, Self.parameters(of: current) == nil { node = current.parent }
        guard let function = node, function.as(FunctionDeclSyntax.self).map({ Self.isIdentifier($0.name) }) ?? true else { return nil }
        let named = function.as(FunctionDeclSyntax.self)?.name ?? function.as(InitializerDeclSyntax.self)?.initKeyword
        let uses = uses(of: parameter, in: function)
        return (uses, parameter.secondName == nil ? named.map { Use(offset: $0.positionAfterSkippingLeadingTrivia.utf8Offset, isSure: true) } : nil)
    }

    /// Whether the name at `offset` is that of an attribute.
    func isAttribute(at offset: Int) -> Bool {
        tree.token(at: AbsolutePosition(utf8Offset: offset))?.parent?.as(IdentifierTypeSyntax.self)?.parent?.is(AttributeSyntax.self) == true
    }

    private static func isIdentifier(_ token: TokenSyntax) -> Bool {
        if case .identifier = token.tokenKind { true } else { false }
    }

    private static func parameters(of function: Syntax) -> FunctionParameterClauseSyntax? {
        function.as(FunctionDeclSyntax.self)?.signature.parameterClause ?? function.as(InitializerDeclSyntax.self)?.signature.parameterClause
            ?? function.as(SubscriptDeclSyntax.self)?.parameterClause
    }

    private func uses(of parameter: FunctionParameterSyntax, in function: Syntax) -> [Use] {
        let own = parameter.secondName ?? parameter.firstName, name = Self.name(of: own)
        let body = function.as(FunctionDeclSyntax.self)?.body.map(Syntax.init) ?? function.as(InitializerDeclSyntax.self)?.body.map(Syntax.init)
            ?? function.as(SubscriptDeclSyntax.self)?.accessorBlock.map(Syntax.init)
        // A property wrapper gives `$name` and `_name`, which keep their first character.
        let marked = parameter.attributes.isEmpty ? [] : ["$" + name, "_" + name]
        let found = body?.tokens(viewMode: .sourceAccurate).compactMap { token -> Use? in
            let written = Self.name(of: token), isMarked = marked.contains(written)
            guard written == name || isMarked, Self.role(of: token) == .bare, !Self.isHidden(written, at: token, below: function) else { return nil }
            return Use(offset: token.positionAfterSkippingLeadingTrivia.utf8Offset + (isMarked ? 1 : 0), isSure: !written.hasPrefix("_") || !isMarked)
        }
        return [Use(offset: own.positionAfterSkippingLeadingTrivia.utf8Offset, isSure: true)] + (found ?? [])
    }

    /// Whether `name` at `token` is another's: of something declared between it and the function, or of a member of a type in there, which does not
    /// see the function's parameters.
    private static func isHidden(_ name: String, at token: TokenSyntax, below function: Syntax) -> Bool {
        var inner = Syntax(token)
        while let outer = inner.parent, outer.id != function.id {
            if outer.is(MemberBlockSyntax.self) || binds(name, outer, around: inner) { return true }
            // `let name = …, other = name`
            if let bindings = outer.as(PatternBindingListSyntax.self),
               bindings.contains(where: { $0.position < inner.position && declares(name, in: Syntax($0.pattern)) }) { return true }
            inner = outer
        }
        return false
    }
}

extension SourceLines {
    struct Use { let line: Int, column: Int, isSure: Bool }

    func parameter(path: String, line: Int, column: Int) -> (uses: [Use], labelOf: Use?)? {
        read(path: path, line: line, column: column) { text, start, place in text.parameter(at: start).map { ($0.uses.map(place), $0.labelOf.map(place)) } }
    }

    func places(ofLabel label: String, path: String, line: Int, column: Int) -> [Use]? {
        read(path: path, line: line, column: column) { text, start, place in text.places(ofLabel: label, functionAt: start)?.map(place) }
    }
}

extension IndexQuerier {
    /// The function or initializer of a parameter.
    func function(ofParameter usr: String) -> Symbol? {
        definition(of: usr).flatMap { $0.symbol.kind == .parameter ? parent(of: $0) : nil }
    }

    /// The name to look for where the index may lack uses of a symbol that is renamed; nil for a parameter that is written in the body alone.
    func nameOfUses(usr: String, named name: String, sources: SourceLines) -> String? {
        function(ofParameter: usr) == nil ? name : called(forParameter: usr, sources: sources)?.name
    }

    /// The name that a parameter's label stands behind at the calls, and its symbol: the function, or an initializer's type. Nil where the parameter's
    /// name is not its label: it is written in the body alone.
    func called(forParameter usr: String, sources: SourceLines) -> Symbol? {
        guard let parameter = definition(of: usr), let function = function(ofParameter: usr),
              sources.parameter(path: parameter.location.path, line: parameter.location.line, column: parameter.location.utf8Column)?.labelOf != nil else { return nil }
        return function.kind == .constructor ? definition(of: function.usr).flatMap(parent(of:)) : function
    }
}
