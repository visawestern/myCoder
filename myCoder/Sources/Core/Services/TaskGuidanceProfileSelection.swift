import Foundation

extension TaskGuidanceProfile {
    fileprivate var isSoftwareSpecific: Bool {
        self == .projectArchitecture || self == .atomicTaskPlanning || isExecutionOriented || self == .codeReview
    }
}

package enum TaskGuidanceProfileSelection {
    /// Proposed invariant, not wired into the current system prompt.
    package static let invariantID = "host-guidance/global-invariant@1"
    package static let responseLanguageInvariant =
        "Respond in the language of the latest human request unless the user explicitly requests another response language. If the request has no clear language signal, use the established conversation language. UI locale does not determine the response language. Preserve code, exact identifiers, required machine-readable JSON and schemas, and quoted source text; translate explanatory prose as needed."

    package enum Source: String, Equatable, Sendable {
        case explicitChoice
        case continuationReceipt
        case deterministicPrefix
        case neutralFallback
    }

    /// Opaque typed witness for the pure recommendation. Only a future caller
    /// that already validated actual project/chat/DB ownership may construct
    /// an active continuation receipt; equality here grants no operation.
    package struct ContinuationOwner: Equatable, Sendable {
        package let sceneID: UUID
        package let sceneVisit: UUID
        package let feedVisit: UUID
        package let databaseVisit: UUID
        package let sessionID: Data
        package let projectRoot: Data?
        package let taskID: UUID

        package init(sceneID: UUID, sceneVisit: UUID, feedVisit: UUID, databaseVisit: UUID,
                     sessionID: Data, projectRoot: Data?, taskID: UUID) {
            self.sceneID = sceneID
            self.sceneVisit = sceneVisit
            self.feedVisit = feedVisit
            self.databaseVisit = databaseVisit
            self.sessionID = sessionID
            self.projectRoot = projectRoot
            self.taskID = taskID
        }
    }

    package struct ContinuationReceipt: Equatable, Sendable {
        package let owner: ContinuationOwner
        package let priorProfile: TaskGuidanceProfile

        package init(owner: ContinuationOwner, priorProfile: TaskGuidanceProfile) {
            self.owner = owner
            self.priorProfile = priorProfile
        }
    }

    package struct Recommendation: Equatable, Sendable {
        package let requestedProfile: TaskGuidanceProfile
        package let recommendedProfile: TaskGuidanceProfile
        package let source: Source
        package let blockedByReadOnlyMode: Bool
        package let blockedByLatestRequest: Bool
        package let catalogHint: TaskGuidanceCatalogHint?

        /// Proposed ordering only, not an active prompt or cache-hit receipt.
        /// A neutral conversation has no extra procedural profile.
        package var orderedSuggestedIDs: [String] {
            recommendedProfile == .conversation
                ? [TaskGuidanceProfileSelection.invariantID]
                : [TaskGuidanceProfileSelection.invariantID, recommendedProfile.versionedID]
        }
    }

    /// - Input: latest human request, existing mode, verified task/stack evidence and optional typed continuation witness.
    /// - Output: a neutral or narrowly matching profile recommendation with optional metadata hint.
    /// - What: explicitChoice is a trusted human preference, never a planner grant; the latest request may veto execution.
    /// - Dependencies: literal prefixes, verified stack label and byte-exact continuation owner equality.
    package static func recommend(latestHumanPrompt: String, mode: AgentMode,
                                  isSoftwareProject: Bool = false,
                                  verifiedStack: String? = nil,
                                  explicitChoice: TaskGuidanceProfile? = nil,
                                  continuation: ContinuationReceipt? = nil,
                                  currentContinuationOwner: ContinuationOwner? = nil) -> Recommendation {
        let stack = validatedStack(verifiedStack)
        let scopeIsSoftware = isSoftwareProject || stack != nil
        let clean = normalizedRequest(latestHumanPrompt)
        let inherited = continuedProfile(latestHumanPrompt, receipt: continuation, owner: currentContinuationOwner)
        let matched = clean.flatMap { classify($0, softwareScope: scopeIsSoftware) }
        let requested = explicitChoice ?? inherited ?? matched ?? .conversation
        let source: Source
        if explicitChoice != nil {
            source = .explicitChoice
        } else if inherited != nil {
            source = .continuationReceipt
        } else {
            source = matched == nil ? .neutralFallback : .deterministicPrefix
        }
        let blocked = requested.isExecutionOriented && mode != .build
        // Every non-conversation profile needs affirmative current intent or
        // an exact bare continuation. A trusted prior choice is not sticky
        // across unrelated research, discussion or engineering requests.
        // In actual Plan mode an affirmative execution task can be planned as
        // that same atom without selecting a full product/architecture profile.
        let sameTaskPlan = requested == .atomicTaskPlanning && mode == .plan
            && (matched?.isExecutionOriented == true || inherited?.isExecutionOriented == true)
        let affirmative = matched == requested || inherited == requested || sameTaskPlan
        let hasQualifier = clean.map { hasReadOnlyQualifier($0) || hasNonSoftwareQualifier($0) } ?? true
        let retracted = clean.map(hasRetraction) ?? false
        let requestBlocked = requested != .conversation
            && (!affirmative || retracted || (requested.isExecutionOriented && hasQualifier))
        let recommended: TaskGuidanceProfile = requestBlocked ? .conversation
            : (blocked ? (mode == .plan ? .atomicTaskPlanning : .conversation) : requested)
        return Recommendation(requestedProfile: requested, recommendedProfile: recommended,
            source: source, blockedByReadOnlyMode: blocked, blockedByLatestRequest: requestBlocked,
            catalogHint: catalogHint(for: recommended, stack: stack))
    }

    /// - Input: the original latest human request, never an assistant/tool result.
    /// - Output: a clearly affirmative new-product SaaS planning request in English, Russian or Thai.
    /// - What: use the same quote/negative filtering as profile selection without guessing from a repository.
    /// - Dependencies: exact language-specific action/subject prefix and normal engineering qualifiers.
    package static func isExplicitNewSaaS(_ prompt: String) -> Bool {
        guard let text = normalizedRequest(prompt), newSaaSStart(text) else { return false }
        return newSaaSAffirmative(text)
    }

    /// - Input: normalized unquoted literal human text.
    /// - Output: exact new-SaaS action/subject start only.
    /// - What: bare create-SaaS commands are a product start, not module work.
    /// - Dependencies: fixed multilingual phrases and explicit boundary characters.
    private static func newSaaSStart(_ text: String) -> Bool {
        let bare = text.trimmingCharacters(in: CharacterSet(charactersIn: ".!"))
        if ["create a saas", "create saas", "создай saas"].contains(bare) { return true }
        let phrases = ["create a new saas", "create new saas", "design a new saas", "build a new saas",
            "создай новый saas-проект", "спроектируй новый saas-проект", "разработай новый saas-проект",
            "создай новый saas", "спроектируй новый saas", "разработай новый saas"]
        return TaskGuidanceThaiIntent.explicitNewSaaSStart(text) || phrases.contains { phrase in
            guard text.hasPrefix(phrase) else { return false }
            let tail = text.dropFirst(phrase.count)
            let noun = tail.drop(while: { $0.isWhitespace }).prefix(while: { $0.isLetter })
            let components: Set<Substring> = ["module", "modules", "feature", "features", "endpoint", "endpoints",
                "component", "components", "plugin", "plugins", "модуль", "модули", "компонент", "функцию", "эндпоинт", "плагин"]
            guard !components.contains(noun) else { return false }
            return tail.first.map {
                $0.isWhitespace || [".", "!", ",", ":", "?", "？"].contains($0)
            } ?? true
        }
    }

    /// - Input: exact recognized new-SaaS request candidate.
    /// - Output: affirmative only, not discussion, a question or a retracted request.
    /// - What: reject explicitly uncertain or negated forms without changing other profile routes.
    /// - Dependencies: shared engineering redirects and literal multilingual vetoes.
    private static func newSaaSAffirmative(_ text: String) -> Bool {
        let veto = ["?", "？", "only an example", "just an example", "do not create", "don't create",
            "not a real request", "только пример", "не создавай", "не нужно создавать", "не надо создавать",
            "ไม่ต้องสร้าง", "อย่าสร้าง", "ห้ามสร้าง"]
        return !veto.contains(where: { text.contains($0) }) && !hasReadOnlyEngineeringRedirect(text)
            && !hasNonSoftwareQualifier(text)
    }

    /// - Input: the latest bounded literal human prompt and an exhibited software scope.
    /// - Output: narrowly recognized task prefix or nil for uncertainty.
    /// - What: prioritize conversation/planning/research and avoid classifying quoted or negated code mentions as execution.
    /// - Dependencies: stable prefix vocabulary, whitespace/punctuation boundary and explicit software scope.
    private static func classify(_ text: String, softwareScope: Bool) -> TaskGuidanceProfile? {
        if newSaaSStart(text) { return newSaaSAffirmative(text) ? .projectArchitecture : nil }
        if let thai = TaskGuidanceThaiIntent.classify(text, softwareScope: softwareScope,
            planningAllowed: !hasReadOnlyEngineeringRedirect(text) && !hasNonSoftwareQualifier(text),
            executionAllowed: !hasReadOnlyQualifier(text) && !hasNonSoftwareQualifier(text)) {
            return thai
        }
        if matches(text, ["brainstorm", "think through", "what do you think", "давай обсудим",
                          "давай подумаем", "обсудим", "мозговой штурм"]) { return .brainstorm }
        if matches(text, ["deep research", "deeply research", "проведи глубокое исследование",
                          "глубоко исследуй", "глубокое исследование"]) { return .deepResearch }
        let readOnlySoftware = !hasReadOnlyEngineeringRedirect(text) && !hasNonSoftwareQualifier(text)
        if readOnlySoftware, matches(text, ["design a saas", "design the software architecture", "plan the software architecture",
                          "спроектируй saas", "создай saas", "проектирование saas",
                          "спроектируй архитектуру программы"]) { return .projectArchitecture }
        if readOnlySoftware, matches(text, ["design the system architecture", "plan the architecture", "составь тз",
                          "подготовь тз", "составь техническое задание", "подбери стек", "выбери стек"]),
           hasSoftwarePlanningEvidence(text) { return .projectArchitecture }
        if readOnlySoftware, softwareScope, hasSoftwareEvidence(text, allowReadOnlyPlanning: true),
           matches(text, ["plan the fix", "plan the repair", "plan the implementation", "составь план исправления",
                          "спланируй исправление", "составь план реализации"]) { return .atomicTaskPlanning }
        if matches(text, ["research", "investigate", "compare", "исследуй", "сравни", "изучи"]) { return .research }
        // A genuine review is read-only: "review code, do not edit" remains
        // review; a redirect to prose, a quotation or code of conduct does not.
        if readOnlySoftware, matches(text, ["review code", "audit code", "code review", "кодревью",
                          "проведи кодревью", "проверь код"]) { return .codeReview }
        // A prose/grammar/translation or explicitly no-code request cannot
        // acquire an execution profile even via a literal "write code" prefix.
        guard !hasReadOnlyQualifier(text) else { return nil }
        guard !hasNonSoftwareQualifier(text) else { return nil }
        if matches(text, ["write code", "реализуй код", "напиши код"]) { return .implementation }
        // Merely having a repository open or a verified stack is not enough:
        // "fix my schedule" must remain conversation in a coding workspace.
        guard softwareScope, hasSoftwareEvidence(text) else { return nil }
        if matches(text, ["write tests", "write a test", "add tests", "напиши тест",
                          "добавь тест", "протестируй"]) { return .testing }
        if matches(text, ["explain and fix", "объясни и исправь", "объясни и почини",
                          "fix", "debug", "исправь", "почини", "отладь"]) { return .repair }
        if matches(text, ["implement", "refactor", "реализуй", "внедри", "добавь функцию",
                          "добавь экран", "переделай код"]) { return .implementation }
        return nil
    }

    /// - Input: bounded latest human request, not a prior conversation or retrieved guide.
    /// - Output: normalized request with quoted/example spans removed, or nil for a quoted-start/unclosed segment.
    /// - What: use conservative lexical evidence, not a full natural language classifier or translation.
    /// - Dependencies: exact quote delimiters, apostrophe distinction, and fixed courtesy prefixes.
    private static func normalizedRequest(_ prompt: String) -> String? {
        guard prompt.utf8.count <= 4_096 else { return nil }
        let original = prompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let initial = original.first,
              !["\"", "“", "«", "‹", "‘", "’", "'", "`"].contains(String(initial)) else { return nil }
        let characters = Array(original)
        var closing: Character?
        var result = ""
        for i in characters.indices {
            let ch = characters[i]
            if let end = closing {
                if ch == end {
                    closing = nil
                    result.append(" ")
                }
                continue
            }
            if ch == "'" || ch == "’" {
                // A contraction such as don't or don’t is not a quoted source.
                let insideWord = i > 0 && i + 1 < characters.count
                    && characters[i - 1].isLetter && characters[i + 1].isLetter
                if insideWord {
                    result.append("'")
                    continue
                }
            }
            switch ch {
            case "“": closing = "”"
            case "«": closing = "»"
            case "‹": closing = "›"
            case "‘": closing = "’"
            case "\"", "'", "`": closing = ch
            default: result.append(ch)
            }
        }
        guard closing == nil else { return nil }
        let cleaned = result.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !cleaned.isEmpty else { return nil }
        for polite in ["please ", "пожалуйста, ", "пожалуйста "] where cleaned.hasPrefix(polite) {
            return String(cleaned.dropFirst(polite.count))
        }
        return cleaned
    }

    /// - Input: raw latest human request and optional previously validated recommendation witness.
    /// - Output: inherited profile only for a bare continuation on the exact same owner and task scope.
    /// - What: preserve all quoted or example suffixes when checking continuation; do not inherit from a stripped prefix.
    /// - Dependencies: exact typed equality, bounded raw text and known courtesy phrases; host owns real authentication.
    private static func continuedProfile(_ prompt: String, receipt: ContinuationReceipt?,
                                         owner: ContinuationOwner?) -> TaskGuidanceProfile? {
        guard prompt.utf8.count <= 4_096, let receipt, let owner, receipt.owner == owner else { return nil }
        // Deliberately separate from the quote-stripping action classifier:
        // continue "other task" is not the same request as bare continue.
        var bare = prompt.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        for polite in ["please ", "пожалуйста, ", "пожалуйста "] where bare.hasPrefix(polite) {
            bare = String(bare.dropFirst(polite.count))
            break
        }
        // Only ordinary terminal emphasis is accepted. A quoted, bracketed,
        // interrogative or otherwise decorated example is not a continuation.
        while bare.last == "." || bare.last == "!" {
            bare.removeLast()
        }
        let continuations: Set<String> = ["continue", "proceed", "keep going", "продолжай",
            "продолжим", "дальше", "ทำต่อ", "ต่อเลย", "ช่วยทำต่อ", "กรุณาทำต่อ"]
        return continuations.contains(bare) ? receipt.priorProfile : nil
    }

    /// - Input: normalized unquoted human request.
    /// - Output: true for explicit negative/read-only/text-only instruction cues.
    /// - What: fail neutral rather than recommending engineering when the utterance retracts or forbids it.
    /// - Dependencies: fixed conservative English, Russian and Thai phrases.
    private static func hasReadOnlyQualifier(_ text: String) -> Bool {
        if hasRetraction(text) || TaskGuidanceThaiIntent.readOnlyQualifier(text) { return true }
        let phrases = ["do not write", "do not edit", "do not modify", "do not change code",
            "do not execute", "do not touch code", "don't write", "don't edit", "don't modify",
            "don't change code", "don't execute", "don't touch code", "only explain", "only discuss",
            "only translate", "only as an example", "without editing", "no code", "no coding", "write code? no",
            "не пиши код", "не писать код", "код не меняй", "не меняй код", "не изменяй код",
            "не редактируй", "не исполняй", "не запускай", "только объясни", "только переведи",
            "как пример", "нет, только", "ไม่ต้องเขียนโค้ด", "ห้ามเขียนโค้ด", "อย่าเขียนโค้ด",
            "อธิบายอย่างเดียว", "แค่คุย", "ไม่แก้โค้ด", "ไม่ต้องแก้โค้ด"]
        return phrases.contains { text.contains($0) }
    }

    /// - Input: normalized unquoted current request with a possible read-only engineering prefix.
    /// - Output: true when the user explicitly cancels that work or redirects to ordinary prose.
    /// - What: no-edit restrictions are compatible with design/review; an explicit conversational redirect is not.
    /// - Dependencies: narrow fixed English, Russian and Thai expressions; uncertainty remains neutral.
    private static func hasReadOnlyEngineeringRedirect(_ text: String) -> Bool {
        if hasRetraction(text) || TaskGuidanceThaiIntent.engineeringRedirect(text) { return true }
        let phrases = ["only explain", "only translate", "only discuss", "just explain", "just translate",
            "only as an example", "no, only", "do not review code", "don't review code",
            "not a design request", "not a review request", "not a planning request",
            "только объясни", "только переведи", "только обсудим", "как пример", "нет, только",
            "не проверяй код", "не делай ревью", "не проектируй программу", "не составляй план",
            "อธิบายอย่างเดียว", "แค่คุย", "แค่แปล", "ไม่ต้องรีวิว", "ไม่ต้องออกแบบ", "ไม่ต้องวางแผน"]
        return phrases.contains { text.contains($0) }
    }

    /// - Input: normalized unquoted current request, including words after the initial action.
    /// - Output: true for an explicit retraction or cancellation instead of an ordinary subject qualifier.
    /// - What: a prior positive prefix cannot survive a clear later stop/cancel/no instruction.
    /// - Dependencies: bounded literal multilingual phrases; no semantic or permission inference.
    private static func hasRetraction(_ text: String) -> Bool {
        let phrases = ["no, stop", "no. stop", "no — stop", "no—stop", "cancel that", "never mind",
            "don't do it", "do not do it", "don't design it", "do not design it", "don't review it",
            "do not review it", "don't plan it", "do not plan it", "нет, стоп", "нет, остановись",
            "не надо, остановись", "не делай этого", "не проектируй это", "отмени это",
            "не надо, стоп", "ไม่เอาแล้ว", "ยกเลิกก่อน", "ไม่ต้องทำแล้ว"]
        if phrases.contains(where: { text.contains($0) }) || TaskGuidanceThaiIntent.retracted(text) { return true }
        var ending = text
        while ending.last == "." || ending.last == "!" { ending.removeLast() }
        return ending.hasSuffix("? no") || ending.hasSuffix("? нет")
    }

    /// - Input: normalized unquoted request after explicit task routing.
    /// - Output: true for narrow prose/grammar/campaign/code-of-conduct qualifiers.
    /// - What: an API term in a headline, quoted example or campaign is not software implementation evidence.
    /// - Dependencies: fixed non-software task expressions, not an inferred domain model.
    private static func hasNonSoftwareQualifier(_ text: String) -> Bool {
        if TaskGuidanceThaiIntent.nonSoftwareQualifier(text) { return true }
        let phrases = ["code of conduct", "grammar", "headline", "spelling", "copywriting",
            "marketing campaign", "api-free", "class schedule", "class timetable", "test scores",
            "exam scores", "school timetable", "кодекс поведения", "граммат", "заголовок",
            "орфограф", "маркетингов", "текст письма", "расписание класса", "школьное расписание",
            "оценки за тест", "тесты учеников", "тесты школьников", "оценки учеников",
            "แก้ไวยากรณ์", "แปลประโยค"]
        return phrases.contains { text.contains($0) }
    }

    /// - Input: normalized text after an architecture/specification prefix.
    /// - Output: true when the requested specification concerns an explicit software subject.
    /// - What: a technical brief for a sign, event, building or other non-software work is not a SaaS kickoff.
    /// - Dependencies: bounded literal software planning terms and technical evidence.
    private static func hasSoftwarePlanningEvidence(_ text: String) -> Bool {
        if hasSoftwareEvidence(text, allowReadOnlyPlanning: true) { return true }
        let subjects: Set<String> = ["saas", "software", "app", "application", "webapp", "website",
            "backend", "frontend", "программа", "программы", "приложение", "приложения", "сайт", "сайта"]
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return words.contains { subjects.contains(String($0)) }
    }

    /// - Input: normalized text after an explicit action match and whether the requested work is read-only planning.
    /// - Output: true for bounded literal technical artifact evidence, never class/test alone.
    /// - What: no-code protects execution, not genuine planning; a workspace alone is not proof of coding intent.
    /// - Dependencies: fixed strong words, explicit technical phrases and action-specific non-code exclusions.
    private static func hasSoftwareEvidence(_ text: String, allowReadOnlyPlanning: Bool = false) -> Bool {
        let nonCode = ["not code", "not coding", "not programming", "without coding", "no code",
                       "не код", "не программир", "без кода", "не меняй код"]
        guard allowReadOnlyPlanning || !nonCode.contains(where: { text.contains($0) }) else { return false }
        let markers: Set<String> = [
            "code", "api", "endpoint", "function", "functions", "module", "component",
            "view", "ui", "bug", "regression", "compiler", "database", "parser", "serialization", "schema",
            "sql", "swift", "rust", "react", "typescript", "python", "auth", "repository",
            "код", "коде", "апи", "функцию", "функции", "модуль", "компонент",
            "экран", "экраны", "интерфейс", "баг", "регрессию", "импорт", "импорта", "парсер",
            "компиляцию", "авторизацию", "репозиторий", "sqlite", "бд"
        ]
        let words = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if words.contains(where: { markers.contains(String($0)) }) { return true }
        // These ambiguous nouns need a technical combination: a class may be
        // a school class and a test may be an exam, even in an open repository.
        let phrases = ["unit test", "integration test", "regression test", "test suite", "test runner",
            "class definition", "class method", "class constructor", "module contract",
            "модульный тест", "модульные тесты", "юнит-тест", "юнит тест", "интеграционный тест",
            "регрессионный тест", "метод класса", "конструктор класса", "определение класса"]
        return phrases.contains { text.contains($0) }
    }

    /// - Input: normalized prompt and fixed candidate phrases.
    /// - Output: true only when the utterance begins with one whole phrase.
    /// - What: avoid arbitrary substring matching in examples, quoted text and unrelated conversation.
    /// - Dependencies: literal prefix and Character whitespace/punctuation.
    private static func matches(_ text: String, _ phrases: [String]) -> Bool {
        phrases.contains { phrase in
            guard text.hasPrefix(phrase) else { return false }
            let remaining = text.dropFirst(phrase.count)
            return remaining.first.map { $0.isWhitespace || $0.isPunctuation } ?? true
        }
    }

    /// - Input: optional exact stack label from a separately verified metadata source.
    /// - Output: that original label, or nil for an empty, overlong or malformed value.
    /// - What: never infer a catalog stack from prose or normalize its identifying bytes.
    /// - Dependencies: bounded UTF-8 and Character control/whitespace filtering.
    private static func validatedStack(_ value: String?) -> String? {
        guard let value, (1...64).contains(value.utf8.count),
              value.utf8.elementsEqual(value.trimmingCharacters(in: .whitespacesAndNewlines).utf8),
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return value
    }

    /// - Input: the already recommended profile and optional exact stack.
    /// - Output: bounded literal metadata-search hint, or no search for ordinary conversation.
    /// - What: retrieve suggestions only; do not expose a raw user request or skill body.
    /// - Dependencies: fixed profile topic vocabulary and verified stack label.
    private static func catalogHint(for profile: TaskGuidanceProfile, stack: String?) -> TaskGuidanceCatalogHint? {
        let terms: String
        switch profile {
        case .conversation, .brainstorm: return nil
        case .research, .deepResearch: terms = "source evidence reproducibility verification"
        case .projectArchitecture: terms = "architecture planning dependencies requirements"
        case .atomicTaskPlanning: terms = "contract dependencies regression checklist"
        case .implementation: terms = "behavior test contract coverage coding standards"
        case .repair: terms = "regression test error handling"
        case .testing: terms = "integration test coverage fixture"
        case .codeReview: terms = "code review architecture regression"
        }
        return TaskGuidanceCatalogHint(queryText: terms, verifiedStack: profile.isSoftwareSpecific ? stack : nil)
    }
}


extension TaskGuidanceProfileSelection {
    /// - Input: original unexpanded human text in a registered coding project.
    /// - Output: whether the user explicitly asked for local implementation.
    /// - What: file-edit intent is distinct from selecting an optional guidance
    ///   profile. Retractions, quoted text and read-only constraints still win.
    /// - Dependencies: normalizedRequest and existing task qualifiers.
    package static func requestsProjectEdit(_ prompt: String) -> Bool {
        guard let text = normalizedRequest(prompt), !text.hasPrefix("/"),
              !hasReadOnlyQualifier(text), !hasNonSoftwareQualifier(text),
              !["не меняй", "не трогай", "без изменений", "только проверь", "do not change",
                "read only", "read-only", "don't change", "without changes"].contains(where: text.contains)
        else { return false }
        if classify(text, softwareScope: true)?.isExecutionOriented == true { return true }
        if matches(text, ["сделай 3d html", "создай 3d html", "создай html", "сделай html",
                          "создай файл", "измени файл", "create a file", "create an html file",
                          "write a file", "edit the file", "сделай standalone", "создай standalone",
                          "сделай один html", "доработай", "реализуй", "исправь", "добавь в файл",
                          "build a standalone", "create a standalone", "implement", "update the file"]) { return true }
        // A compound request may start with a check, then explicitly direct
        // the agent to write a named project file.
        return matches(text, ["check", "проверь"]) && text.contains("/")
            && [", write ", ", create file ", ", затем запиши ", ", создай файл "].contains(where: text.contains)
    }
}
