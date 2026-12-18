import AppKit
import SwiftUI

import MyCoderCore
import MyCoderStorage

struct SyntaxProfile {
    package var lineComments: [String] = []
    package var blockComment = false
    package var htmlComment = false
    package var tripleQuotes = false
    package var escapesStrings = true
    package var quotes: Set<Character> = ["\"", "'"]
    package var stringPrefixes: Set<Character> = []
    package var decorators = false
    package var caseInsensitiveKeywords = false
    package var keywords: Set<String> = []
    package var builtins: Set<String> = []
    package var constants: Set<String> = [
        "true", "false", "null", "nil", "none", "undefined", "nan", "infinity",
        "this", "self", "super", "cls"
    ]
    package var declarations: [String: CodeTokenKind] = [:]

    package init(language: String) {
        let lower = language.lowercased()
        switch lower {
        case "python", "py", "python3":
            configurePython()
        case "swift":
            configureSwift()
        case "javascript", "js", "jsx", "typescript", "ts", "tsx", "node":
            configureJavaScript(lower.hasPrefix("t"))
        case "bash", "sh", "shell", "zsh", "console", "shellscript":
            configureShell()
        case "json", "jsonc":
            configureJSON()
        case "sql", "mysql", "postgresql", "postgres", "sqlite":
            configureSQL()
        case "go", "golang":
            configureGo()
        case "rust", "rs":
            configureRust()
        case "java", "kotlin", "kt", "c", "cpp", "c++", "csharp", "cs", "objc":
            configureCLike()
        case "html", "htm", "xml", "xhtml", "svg":
            configureMarkup()
        case "css", "scss", "sass", "less":
            configureCSS()
        default:
            // Unknown fence language: still colour comments, strings and
            // numbers with the common C-like rules rather than showing a
            // completely flat block.
            configureCLike()
        }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: настраивает профиль Python: `#`, тройные кавычки, префиксы строк.
    /// - Dependencies: поля профиля.
    private mutating func configurePython() {
        lineComments = ["#"]
        tripleQuotes = true
        quotes = ["\"", "'"]
        stringPrefixes = ["r", "R", "f", "F", "b", "B", "u", "U"]
        decorators = true
        keywords = [
            "and", "as", "assert", "async", "await", "break", "class", "continue",
            "def", "del", "elif", "else", "except", "finally", "for", "from",
            "global", "if", "import", "in", "is", "lambda", "nonlocal", "not",
            "or", "pass", "raise", "return", "try", "while", "with", "yield",
            "match", "case"
        ]
        builtins = [
            "print", "len", "range", "str", "int", "float", "bool", "list", "dict",
            "set", "tuple", "frozenset", "bytes", "bytearray", "open", "sum", "min",
            "max", "abs", "round", "sorted", "reversed", "enumerate", "zip", "map",
            "filter", "any", "all", "isinstance", "issubclass", "type", "id",
            "input", "repr", "format", "getattr", "setattr", "hasattr", "delattr",
            "iter", "next", "vars", "dir", "help", "hash", "hex", "oct", "bin",
            "ord", "chr", "exec", "eval", "compile", "globals", "locals", "property",
            "staticmethod", "classmethod", "object"
        ]
        declarations = ["def": .function, "class": .type]
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: настраивает профиль Swift: `//`, блочные комментарии, кавычки, декораторы.
    /// - Dependencies: поля профиля.
    private mutating func configureSwift() {
        lineComments = ["//"]
        blockComment = true
        quotes = ["\""]
        decorators = true
        keywords = [
            "associatedtype", "class", "deinit", "enum", "extension", "fileprivate",
            "func", "import", "init", "inout", "internal", "let", "open", "operator",
            "private", "precedencegroup", "protocol", "public", "rethrows", "static",
            "struct", "subscript", "typealias", "var", "break", "case", "catch",
            "continue", "default", "defer", "do", "else", "fallthrough", "for",
            "guard", "if", "in", "repeat", "return", "switch", "throw", "where",
            "while", "as", "any", "await", "is", "throws", "try", "some", "actor",
            "async"
        ]
        builtins = [
            "print", "abs", "min", "max", "zip", "map", "filter", "reduce", "sorted",
            "String", "Int", "Double", "Float", "Bool", "Array", "Dictionary", "Set"
        ]
        declarations = [
            "func": .function, "class": .type, "struct": .type, "enum": .type,
            "protocol": .type, "extension": .type, "typealias": .type
        ]
    }

    /// - Input: флаг TypeScript.
    /// - Output: нет.
    /// - What: настраивает JS/TS: `//`, блоки, три вида кавычек, декораторы.
    /// - Dependencies: поля профиля.
    private mutating func configureJavaScript(_ typescript: Bool) {
        lineComments = ["//"]
        blockComment = true
        quotes = ["\"", "'", "`"]
        decorators = true
        keywords = [
            "await", "break", "case", "catch", "class", "const", "continue",
            "debugger", "default", "delete", "do", "else", "export", "extends",
            "finally", "for", "function", "if", "import", "in", "instanceof",
            "let", "new", "return", "static", "switch", "throw", "try", "typeof",
            "var", "void", "while", "with", "yield", "async", "of", "from", "get",
            "set", "as"
        ]
        if typescript {
            keywords.formUnion([
                "interface", "type", "enum", "implements", "private", "protected",
                "public", "readonly", "declare", "namespace", "abstract", "satisfies",
                "keyof", "infer", "unknown", "never", "any", "string", "number",
                "boolean", "symbol", "bigint", "object"
            ])
        }
        builtins = [
            "console", "require", "module", "exports", "parseInt", "parseFloat",
            "isNaN", "isFinite", "setTimeout", "setInterval", "clearTimeout",
            "clearInterval", "fetch", "JSON", "Math", "Date", "Promise", "Map",
            "Set", "Array", "Object", "String", "Number", "Boolean", "Error"
        ]
        declarations = [
            "function": .function, "class": .type, "interface": .type, "type": .type,
            "enum": .type, "namespace": .type
        ]
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: настраивает shell: `#`, кавычки и ключевые слова.
    /// - Dependencies: поля профиля.
    private mutating func configureShell() {
        lineComments = ["#"]
        quotes = ["\"", "'", "`"]
        keywords = [
            "if", "then", "else", "elif", "fi", "for", "while", "until", "do",
            "done", "case", "esac", "function", "in", "select", "time", "coproc",
            "break", "continue", "return", "exit", "export", "local", "readonly",
            "declare", "typeset", "unset", "shift", "source", "alias", "unalias"
        ]
        builtins = [
            "echo", "printf", "cd", "pwd", "test", "read", "command", "type",
            "hash", "umask", "wait", "trap", "set", "eval", "exec",
            // Frequently used external commands; colouring them makes a shell
            // example readable instead of leaving the whole line in body text.
            "curl", "wget", "git", "python", "python3", "pip", "pip3", "node",
            "npm", "npx", "yarn", "pnpm", "ls", "cat", "head", "tail", "grep",
            "sed", "awk", "find", "xargs", "sort", "uniq", "wc", "cut", "tr",
            "mkdir", "rmdir", "rm", "cp", "mv", "ln", "touch", "chmod", "chown",
            "sudo", "apt", "apt-get", "brew", "docker", "podman", "make", "cmake",
            "swift", "xcodebuild", "sqlite3", "psql", "mysql", "redis-cli", "jq",
            "tar", "gzip", "unzip", "zip", "ssh", "scp", "rsync", "kill", "ps",
            "env", "which", "open", "defaults", "launchctl"
        ]
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: настраивает JSON: только двойные кавычки, без ключевых слов.
    /// - Dependencies: поля профиля.
    private mutating func configureJSON() {
        quotes = ["\""]
        stringPrefixes = []
        keywords = []
        builtins = []
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: настраивает SQL: `--`, блоки, кавычки, регистронезависимые ключевые слова.
    /// - Dependencies: поля профиля.
    private mutating func configureSQL() {
        lineComments = ["--"]
        blockComment = true
        quotes = ["'", "\""]
        caseInsensitiveKeywords = true
        keywords = [
            "select", "from", "where", "insert", "into", "values", "update", "set",
            "delete", "create", "table", "drop", "alter", "add", "column", "index",
            "join", "inner", "left", "right", "outer", "full", "on", "group", "by",
            "order", "having", "limit", "offset", "union", "all", "distinct", "as",
            "and", "or", "not", "is", "in", "like", "between", "exists", "case",
            "when", "then", "else", "end", "begin", "commit", "rollback", "primary",
            "key", "foreign", "references", "default", "constraint", "unique",
            "view", "with", "asc", "desc"
        ]
        builtins = [
            "count", "sum", "avg", "min", "max", "coalesce", "cast", "now",
            "date", "round", "length", "substr", "upper", "lower"
        ]
        declarations = ["table": .type, "view": .type]
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: настраивает Go: `//`, блоки, кавычки и ключевые слова.
    /// - Dependencies: поля профиля.
    private mutating func configureGo() {
        lineComments = ["//"]
        blockComment = true
        quotes = ["\"", "'", "`"]
        keywords = [
            "break", "case", "chan", "const", "continue", "default", "defer",
            "else", "fallthrough", "for", "func", "go", "goto", "if", "import",
            "interface", "map", "package", "range", "return", "select", "struct",
            "switch", "type", "var"
        ]
        builtins = [
            "append", "cap", "close", "complex", "copy", "delete", "imag", "len",
            "make", "new", "panic", "print", "println", "real", "recover",
            "string", "int", "float64", "bool", "byte", "rune", "error"
        ]
        declarations = ["func": .function, "type": .type, "struct": .type, "interface": .type]
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: настраивает Rust: `//`, блоки, кавычки и ключевые слова.
    /// - Dependencies: поля профиля.
    private mutating func configureRust() {
        lineComments = ["//"]
        blockComment = true
        quotes = ["\"", "'"]
        keywords = [
            "as", "async", "await", "break", "const", "continue", "crate", "dyn",
            "else", "enum", "extern", "fn", "for", "if", "impl", "in", "let",
            "loop", "match", "mod", "move", "mut", "pub", "ref", "return", "self",
            "static", "struct", "super", "trait", "type", "unsafe", "use", "where",
            "while", "union"
        ]
        builtins = [
            "println", "print", "format", "vec", "panic", "assert", "assert_eq",
            "Some", "None", "Ok", "Err", "String", "Vec", "Box", "Option", "Result"
        ]
        declarations = ["fn": .function, "struct": .type, "enum": .type, "trait": .type, "impl": .type]
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: настраивает C-подобные языки.
    /// - Dependencies: поля профиля.
    private mutating func configureCLike() {
        lineComments = ["//"]
        blockComment = true
        quotes = ["\"", "'"]
        keywords = [
            "auto", "break", "case", "catch", "char", "class", "const", "continue",
            "default", "delete", "do", "double", "else", "enum", "explicit",
            "extern", "final", "float", "for", "friend", "goto", "if", "inline",
            "int", "interface", "long", "namespace", "new", "operator", "override",
            "package", "private", "protected", "public", "register", "return",
            "short", "signed", "sizeof", "static", "struct", "switch", "template",
            "throw", "throws", "try", "typedef", "typename", "union", "unsigned",
            "using", "virtual", "void", "volatile", "while", "import", "extends",
            "implements", "abstract", "synchronized", "instanceof", "var", "fun",
            "val", "when", "object", "data", "sealed"
        ]
        builtins = [
            "printf", "println", "malloc", "free", "sizeof", "String", "System",
            "Math", "Integer", "Boolean", "List", "Map", "Set", "ArrayList",
            "HashMap"
        ]
        declarations = [
            "class": .type, "struct": .type, "enum": .type, "interface": .type,
            "namespace": .type, "typedef": .type
        ]
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: настраивает разметку: html-комментарии и кавычки.
    /// - Dependencies: поля профиля.
    private mutating func configureMarkup() {
        htmlComment = true
        quotes = ["\"", "'"]
        keywords = []
        builtins = []
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: настраивает CSS: блочные комментарии и кавычки.
    /// - Dependencies: поля профиля.
    private mutating func configureCSS() {
        blockComment = true
        quotes = ["\"", "'"]
        keywords = []
        builtins = []
    }
}
