import Foundation

import MyCoderCore
import MyCoderStorage
/// Human-readable name for a fence language (`py` → `Python`).
package enum CodeLanguageLabel {
    /// - Input: `raw` — язык из fence-блока.
    /// - Output: отображаемое имя языка; `CODE` для пустого/неизвестного.
    /// - What: нормализует алиасы (`py`, `js`, `ts`, …) в человекочитаемые имена.
    /// - Dependencies: нет.
    package static func name(for raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "CODE" }
        switch trimmed.lowercased() {
        case "py", "python", "python3": return "Python"
        case "js", "javascript", "jsx", "node": return "JavaScript"
        case "ts", "typescript", "tsx": return "TypeScript"
        case "sh", "bash", "shell", "zsh", "console": return "Bash"
        case "json", "jsonc": return "JSON"
        case "sql", "mysql", "postgresql", "postgres", "sqlite": return "SQL"
        case "html", "htm", "xhtml": return "HTML"
        case "css", "scss", "sass", "less": return "CSS"
        case "swift": return "Swift"
        case "rs", "rust": return "Rust"
        case "go", "golang": return "Go"
        case "kt", "kotlin": return "Kotlin"
        case "md", "markdown": return "Markdown"
        case "yml", "yaml": return "YAML"
        case "diff", "patch": return "Diff"
        default: return trimmed.capitalized
        }
    }
}
