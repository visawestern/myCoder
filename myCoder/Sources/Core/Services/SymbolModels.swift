import Foundation


package struct SymbolDeclaration: Equatable {
    package let name: String
    /// "func" | "type" | "var"
    package let kind: String
    /// 1-based line of the declaration.
    package let line: Int

    package init(name: String, kind: String, line: Int) {
        self.name = name
        self.kind = kind
        self.line = line
    }

}

/// A declaration with its real line span, used by the code graph so a tool can
/// return exactly the body it cites instead of guessing an end line.
package struct SymbolBlock: Equatable {
    package let name: String
    package let kind: String
    package let startLine: Int
    package let endLine: Int

    package init(name: String, kind: String, startLine: Int, endLine: Int) {
        self.name = name
        self.kind = kind
        self.startLine = startLine
        self.endLine = endLine
    }

}

/// Extracts declared symbol names (functions, types, variables) from source
/// text. This is what lets the LOCAL model name real functions and variables
/// instead of guessing paths — the local model never writes code, it only
/// points at existing declarations (user directive D7).
///
/// The extraction is regex-based (no SwiftSyntax): it must stay fast enough to
/// run over every indexed file on the host, locally and for free.
