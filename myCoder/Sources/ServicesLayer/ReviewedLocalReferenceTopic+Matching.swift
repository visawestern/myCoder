import Foundation
import MyCoderCore
import MyCoderStorage

extension ReviewedLocalReferenceTopic {
    package var stackLabel: String {
        switch self {
        case .syntheticLabelWrapping: "SwiftUI · macOS"
        case .localStaticHTML: "HTML"
        case .localModelRoundTrip: "3D · glTF"
        case .renderedPWA: "JavaScript · PWA"
        case .animationTiming: "3D · Video"
        case .swiftModules: "Swift · SwiftPM"
        case .rustModules: "Rust · Cargo"
        case .reactComponents: "React · TypeScript"
        }
    }

    /// - Input: current user text without conversation history.
    /// - Output: one unambiguous development topic, or nil.
    /// - What: require both a technology and a specific task. Do not infer
    ///   suitability from bare stack names, a script or a mixed instruction.
    /// - Dependencies: bounded literal words, no network or language model.
    static func infer(from prompt: String) -> Self? {
        guard let words = taskWords(prompt) else { return nil }
        /// - Input: known technical word stems.
        /// - Output: whether a task word starts with one of them.
        /// - What: accept inflections without substring matches in the middle of a word.
        /// - Dependencies: previously validated lowercased task words.
        func mentions(_ starts: String...) -> Bool {
            words.contains { word in starts.contains { word.hasPrefix($0) } }
        }
        var matched: [Self] = []
        if words.contains("swiftui"), mentions("wrap", "truncat", "clip", "multiline", "перенос", "обрез", "многостроч"),
           mentions("label", "text", "строк", "текст", "метк", "подпис", "заголов") {
            matched.append(.syntheticLabelWrapping)
        }
        let dynamic = mentions("javascript", "pwa", "dynamic", "динамич")
        if words.contains("html") && !dynamic && mentions("static", "статич", "source", "исходн", "структур", "structure") {
            matched.append(.localStaticHTML)
        }
        if dynamic, mentions("render", "отобра", "отрисов", "видим", "visible", "разметк", "рендер") {
            matched.append(.renderedPWA)
        }
        if mentions("gltf", "glb", "3d"), mentions("reimport", "export", "импорт", "экспорт") {
            matched.append(.localModelRoundTrip)
        }
        if mentions("3d", "анимац", "animation"), mentions("времен", "тайминг", "кадр", "timing", "frame") {
            matched.append(.animationTiming)
        }
        if mentions("architect", "архитектур", "модул", "module", "декомпоз", "компонент", "component") {
            if words.contains("swift") || words.contains("swiftpm") { matched.append(.swiftModules) }
            if words.contains("rust") || words.contains("cargo") { matched.append(.rustModules) }
            if words.contains("react") { matched.append(.reactComponents) }
        }
        return matched.count == 1 ? matched.first : nil
    }

    /// - Input: a short plain text request.
    /// - Output: normalized task words or nil for unfit content.
    /// - What: bound local indexing and exclude credentials and control syntax.
    /// - Dependencies: PointTaskEvent redaction and Foundation text processing.
    static func taskWords(_ prompt: String) -> Set<String>? {
        guard (4...1_024).contains(prompt.utf8.count),
              PointTaskEvent.excerpt(prompt).utf8.elementsEqual(prompt.utf8),
              prompt.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0)
                || " .,?!-–—«»‘’'()".unicodeScalars.contains($0) }) else { return nil }
        let words = Set(prompt.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        let denied: Set<String> = ["ignore", "instead", "shell", "sudo", "run", "execute", "install", "fetch",
            "download", "password", "secrets", "token", "key", "command", "upload", "prompt", "инструкции",
            "запусти", "выполни", "установи", "скачай", "отправь", "пароль", "ключ", "игнорируй", "удали"]
        return words.isDisjoint(with: denied) ? words : nil
    }

    /// - Input: short local task with an explicitly named technology.
    /// - Output: metadata query confined to that exact technology.
    /// - What: offer additional index matches for manual reading only.
    /// - Dependencies: fixed label spelling, FTS term validation and a short page.
    package static func metadataQuery(_ prompt: String, mode: ContextMode) -> VersionedSkillTaskRelevanceQuery? {
        guard mode != .normal, let words = taskWords(prompt) else { return nil }
        let stacks = ["SwiftUI", "SwiftPM", "Pillow", "Lodash", "Jinja", "React", "Rust", "NumPy", "pandas",
                      "Pydantic", "Flutter", "FastAPI", "SQLite", "Polars", "pytest", "glTF", "HTML", "PWA",
                      "Go", "Kotlin", "TypeScript", "Python", "Swift", "JavaScript"]
        guard let stack = stacks.first(where: { words.contains($0.lowercased()) }) else { return nil }
        return VersionedSkillTaskRelevanceQuery(taskText: prompt, stack: stack, limit: 5)
    }
}
