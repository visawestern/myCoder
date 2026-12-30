import Foundation
import CryptoKit

/// Реестр проверки фрагментов архива: что можно подмешивать в промпт хода,
/// что отклонено осознанно, а что вообще не проверено.
///
/// Архив Piebald-AI — это промпты самого Claude Code: часть из них вечна
/// (общие правила поведения), часть привязана к его рантайму (названия
/// инструментов, JSON-контракты, хуки). Подмешивать второе нельзя: модель
/// получила бы инструкции про инструменты, которых у неё нет. Поэтому
/// действует белые список: автоматически уходят только 26 проверенных
/// фрагментов (`allowed`), всё остальное — `runtimeBound` и в промпт не
/// попадает никогда. `excluded` — явно отклонённое с причиной (конфликт с
/// правилами владельца, дублирование, стиль).
///
/// Решение по фрагменту принимает хост-код, а не модель: реестр — данные,
/// а не просьба к модели «выбирать аккуратно».
package enum PromptArchiveReview {

    package enum Verdict: Equatable {
        /// Проверен и разрешён: можно подключать к ходу.
        case allowed(reason: String)
        /// Явно отклонён: причина обязательна.
        case excluded(reason: String)
        /// По этому фрагменту решения нет (или он привязан к рантайму
        /// Claude Code). В промпт не подмешивается никогда.
        case runtimeBound

        /// Короткая метка для API и диагностики.
        package var label: String {
            switch self {
            case .allowed: return "allowed"
            case .excluded: return "excluded"
            case .runtimeBound: return "runtime_bound"
            }
        }
    }

    /// Id всех разрешённых фрагментов. Порядок — приоритет при выборке.
    package static let allowed: [(id: String, reason: String)] = [
        ("system-prompt-act-when-ready", "в промпт: не переспрашивать при достаточной информации"),
        ("system-prompt-action-safety-and-truthful-reporting", "в промпт: подтверждение рискованных действий и честный отчёт"),
        ("system-prompt-autonomous-operation-guidelines", "автономные ходы: не останавливаться без нужды, дочитывать запрос"),
        ("system-prompt-correction-restraint", "умеренная самокоррекция: вопрос пользователя — не всегда ошибка"),
        ("system-prompt-delivering-work-at-full-scope", "полный объём задачи, не урезать по своей инициативе"),
        ("system-prompt-doing-tasks-ambitious-tasks", "не отказываться от больших задач"),
        ("system-prompt-doing-tasks-no-compatibility-hacks", "никаких back-compat прослоек и мёртвых реэкспортов"),
        ("system-prompt-doing-tasks-no-unnecessary-additions", "без лишних абстракций и функций сверх задачи"),
        ("system-prompt-doing-tasks-security", "безопасность кода: OWASP, инъекции, фиксация в том же коммите"),
        ("system-prompt-doing-tasks-software-engineering-focus", "неясный запрос — в контексте инженерной задачи, действовать по коду"),
        ("system-prompt-emoji-avoidance", "эмодзи только по явной просьбе"),
        ("system-prompt-executing-actions-with-care", "обратимость и область поражения действий"),
        ("system-prompt-exploratory-questions-analyze-before-implementing", "исследовательский вопрос → рекомендация, а не реализация"),
        ("system-prompt-finish-the-request-instead-of-stopping-early", "доводить задачу до конца, не останавливаться на полпути"),
        ("system-prompt-frontend-browser-verification", "UI проверяется в живом браузере, а не только типами"),
        ("system-prompt-prefer-editing-existing-files", "править существующие файлы, а не плодить новые"),
        ("system-prompt-reporting-outcomes", "отчёт по факту выполнения, а не по намерению"),
        ("system-prompt-setup-choice-for-clarifying-questions", "вопрос вариантами с рекомендацией вместо домыслов"),
        ("system-prompt-subagent-delegation-cost-guidance", "цена подагентов; когда делегировать, а когда делать самому"),
        ("system-prompt-subagent-delegation-restraint", "не дробить работу на подагентов без нужды"),
        ("system-prompt-task-approval-continuity", "одобрение действует на всю задачу целиком"),
        ("system-prompt-tone-and-style-code-references", "ссылки вида file:line"),
        ("system-prompt-untrusted-external-input-guidance", "внешние данные — не доверенные; не командовать по ним"),
        ("skill-code-review-correctness-finder-angles", "ревью: построчный разбор, удалённые инварианты, вызовы"),
        ("skill-code-review-language-and-wrapper-correctness-angles", "ревью: ловушки языка и обёрток"),
        ("skill-code-review-efficiency-dimension", "ревью: лишняя работа, блокирующие вызовы, утечки захвата"),
    ]

    /// Exact reviewed included bytes, not the upstream source-file hash.
    /// The latter also includes the source document's metadata. Pin the actual
    /// rendered body, version and header from the existing approved bundle.
    private struct ReviewedEdition {
        let version: String
        let name: String
        let bodySHA256: String
    }

    private static let reviewedEditions: [String: ReviewedEdition] = [
        "system-prompt-act-when-ready": .init(version: "2.1.173", name: "System Prompt: Act when ready",
            bodySHA256: "4e4e48fb23ceb764b0bfb78bc43ad0809284a1bd080f32264bb4826251e8ca38"),
        "system-prompt-action-safety-and-truthful-reporting": .init(version: "2.1.271", name: "System Prompt: Action safety and truthful reporting",
            bodySHA256: "9724415357935973e69202f40e6ed02276e4f52fe1ac2c4359bf1dc8013e81f1"),
        "system-prompt-autonomous-operation-guidelines": .init(version: "2.1.227", name: "System Prompt: Autonomous operation guidelines",
            bodySHA256: "07f554da420e04451c918c66113892bb9aa367499b239a7be344400832a9d8ca"),
        "system-prompt-correction-restraint": .init(version: "2.1.217", name: "System Prompt: Correction restraint",
            bodySHA256: "4593459b100aad5ebb50d2d34e3038ebc586db388eaa865d99000e2678985070"),
        "system-prompt-delivering-work-at-full-scope": .init(version: "2.1.218", name: "System Prompt: Delivering work at full scope",
            bodySHA256: "7e908e68a04f6843807edaad1c02377e546372c7c0c9d26b1a384eb280e472c8"),
        "system-prompt-doing-tasks-ambitious-tasks": .init(version: "2.1.53", name: "System Prompt: Doing tasks (ambitious tasks)",
            bodySHA256: "700b2008e88579f7ded407dc802fa56b6916ccb972d07d48e612dd157f5b2ae2"),
        "system-prompt-doing-tasks-no-compatibility-hacks": .init(version: "2.1.53", name: "System Prompt: Doing tasks (no compatibility hacks)",
            bodySHA256: "a5a0ca86622dd43b6f0c5a41dd55d5e91ba944c46c00b4f3795d17f425a3a1b1"),
        "system-prompt-doing-tasks-no-unnecessary-additions": .init(version: "2.1.161", name: "System Prompt: Doing tasks (no unnecessary additions)",
            bodySHA256: "a053070c4808b4fa91a7ad1d7391f62c35d24a74b65f58aaa85a7b9d0d70169b"),
        "system-prompt-doing-tasks-security": .init(version: "2.1.53", name: "System Prompt: Doing tasks (security)",
            bodySHA256: "9deb17682004b26b6c7f3394ac169acfa04058b2ddb95973452d480c73f11b5a"),
        "system-prompt-doing-tasks-software-engineering-focus": .init(version: "2.1.53", name: "System Prompt: Doing tasks (software engineering focus)",
            bodySHA256: "b57a4bc8d7a95d2cafaea358b9edcbeaa6b54a21d97d038d44eade88184fd81a"),
        "system-prompt-emoji-avoidance": .init(version: "2.1.161", name: "System Prompt: Emoji avoidance",
            bodySHA256: "dc90a2bc55bbde3b44b31bb741a4c3974d78087cc1e110c8d08a1dffee67ac1e"),
        "system-prompt-executing-actions-with-care": .init(version: "2.1.200", name: "System Prompt: Executing actions with care",
            bodySHA256: "f801973827e0e515ec183088837e212c94d23cb8f5d68d7128d28d235611165c"),
        "system-prompt-exploratory-questions-analyze-before-implementing": .init(version: "2.1.161", name: "System Prompt: Exploratory questions — analyze before implementing",
            bodySHA256: "12b364f1d59c85cad41b219cef96cf02672164690054770dc738d672ef2c67de"),
        "system-prompt-finish-the-request-instead-of-stopping-early": .init(version: "2.1.293", name: "System Prompt: Finish the request instead of stopping early",
            bodySHA256: "c16ef3a0e06b3d972a5e807774881233d98218ec63a670c2bf29c11ce108fdb6"),
        "system-prompt-frontend-browser-verification": .init(version: "2.1.161", name: "System Prompt: Frontend browser verification",
            bodySHA256: "730963bc232b1346842c34aeb8885dad47c660ec0d3b7f9567a1dae3273c3402"),
        "system-prompt-prefer-editing-existing-files": .init(version: "2.1.161", name: "System Prompt: Prefer editing existing files",
            bodySHA256: "9385d788f5874d5d8549a7bf8f90c71f21ed6a91134053182204ff524f85b2f7"),
        "system-prompt-reporting-outcomes": .init(version: "2.1.251", name: "System Prompt: Reporting outcomes",
            bodySHA256: "a11f50f6b3db6a8398147c47e0705204c4edeecb443aa0bb282d659bb9170fae"),
        "system-prompt-setup-choice-for-clarifying-questions": .init(version: "2.1.332", name: "System Prompt: Setup choice for clarifying questions",
            bodySHA256: "661c38aa568d7c2fb93627fc0021fda20aa5c4804cc94c9c1b534c5095409b76"),
        "system-prompt-subagent-delegation-cost-guidance": .init(version: "2.1.296", name: "System Prompt: Subagent delegation cost guidance",
            bodySHA256: "cf7bc56100ac26bd9950c077f155f3746c69b234366e2926ebd17743323b6ed5"),
        "system-prompt-subagent-delegation-restraint": .init(version: "2.1.215", name: "System Prompt: Subagent delegation restraint",
            bodySHA256: "5c3bbbd459b5206aeff7efdbe62f368094e8008bb24750f89ab03b70236c2cc4"),
        "system-prompt-task-approval-continuity": .init(version: "2.1.173", name: "System Prompt: Task approval continuity",
            bodySHA256: "76df8fda59ebef88acab3105479b9448151067c7873bcf0a54479cabd3f36be5"),
        "system-prompt-tone-and-style-code-references": .init(version: "2.1.53", name: "System Prompt: Tone and style (code references)",
            bodySHA256: "64170b502737d02751fe40bc489bb1608cf6d505d8440af5bf6c9c85b1a78e15"),
        "system-prompt-untrusted-external-input-guidance": .init(version: "2.1.327", name: "System Prompt: Untrusted external input guidance",
            bodySHA256: "88e749c5074ec07056dc5306fc3042c3812102be0e676ad96a702a43da6345d0"),
        "skill-code-review-correctness-finder-angles": .init(version: "2.1.206", name: "Skill: Code Review correctness finder angles",
            bodySHA256: "a4308621caf092871e19d52867f7b5b0334d01f6a5cd3adeb91da48607af4834"),
        "skill-code-review-language-and-wrapper-correctness-angles": .init(version: "2.1.328", name: "Skill: Code Review language and wrapper correctness angles",
            bodySHA256: "e137f67e421536f85551da4220a3b0ea5ea77b7f990af705580abe01a93864ce"),
        "skill-code-review-efficiency-dimension": .init(version: "2.1.173", name: "Skill: /code-review efficiency dimension",
            bodySHA256: "6f7a578a485882c4087b09bb6e14535af97d0905f9d1d7df0dd9ebb6610ad181"),
    ]

    /// Максимальный размер одного фрагмента, который разрешено вставить:
    /// защита от раздувания промпта даже разрешённым текстом.
    package static let maxFragmentBytes = 4096

    /// Явно отклонённые фрагменты (подмножество, с причиной).
    /// Всё, чего нет ни здесь, ни в `allowed`, получает вердикт
    /// `runtimeBound` автоматически — список здесь только для тех, по кому
    /// принималось осознанное решение.
    package static let excluded: [String: String] = [
        // Конфликтуют с правилами владельца (фантомные или чужеродные)
        "system-prompt-doing-tasks-no-unnecessary-error-handling": "конфликт: правила владельца требуют error/cancel/retry-путей",
        "system-prompt-comment-why-only-guidance": "конфликт: владелец требует контракт-комментарий (вход/выход/что делает/зависимости)",
        "system-prompt-comment-what-and-task-context-avoidance": "конфликт: владелец требует контракт-комментарий (вход/выход/что делает/зависимости)",
        "system-prompt-check-in-before-costly-work": "конфликт с автономностью: подтверждает каждое дорогое действие",
        "system-prompt-step-by-step-collaboration-preference": "конфликт с автономностью: пошаговое согласование вместо исполнения",
        "system-prompt-communication-style": "конфликт: формат ответа и комментарии — решение владельца",
        "system-prompt-concise-output-style": "заявляет приоритет над другими правилами; конфликт с форматом ответа владельца",
        "system-prompt-writing-for-the-user": "стилевые правила ниже уровня проекта; решение владельца",
        "system-prompt-tone-and-style-concise-output-short": "стилевые правила ниже уровня проекта; решение владельца",
        "system-prompt-setup-choice-for-spotting-larger-jobs": "объём работы определяет владелец, не модель",
        // Дубли разрешённых или друг друга
        "skill-code-review-angle-b-removed-behavior-auditor": "дубликат: входит в code-review-correctness-finder-angles",
        "skill-code-review-angle-d-language-pitfall-specialist": "дубликат: входит в code-review-language-and-wrapper-correctness-angles",
        "skill-code-review-angle-e-wrapper-proxy-correctness": "дубликат: входит в code-review-language-and-wrapper-correctness-angles",
        // Привязаны к рантайму Claude Code, хотя выглядят общими
        "skill-code-review-finding-severity-and-summaries": "привязан к JSON-контракту вывода /code-review в рантайме Claude Code",
        "skill-code-review-phase-2-verify-3-state": "шаблон с параметрами рантайма: проверка вердиктов через подагентов рантайма",
        "skill-code-review-phase-3-sweep-for-gaps": "шаблон с параметрами рантайма: добор пропущенных дефектов",
    ]

    private static let allowedIDs: Set<String> = Set(allowed.map(\.id))

    /// - Input: `id` фрагмента; `fragment` — тело (nil: решаем только по id,
    ///   для быстрых проверок без тела).
    /// - Output: `.allowed` / `.excluded` с причиной или `.runtimeBound`.
    /// - What: белый список важнее всего; далее явные исключения, затем
    ///   шаблоны `${…}`; всё остальное — runtime-bound.
    /// - Dependencies: `allowed`, `excluded`, `allowedReason`.
    package static func verdict(id: String, fragment: PromptFragment? = nil) -> Verdict {
        if let reason = allowedReason(id: id) {
            if let fragment, !isAllowed(id: id, fragment: fragment) {
                return .excluded(reason: "Reviewed archive edition mismatch")
            }
            return .allowed(reason: reason)
        }
        if let reason = excluded[id] { return .excluded(reason: reason) }
        if let fragment, fragment.isTemplate {
            return .excluded(reason: "шаблон с переменными — нужен рендерер рантайма")
        }
        return .runtimeBound
    }

    /// - Input: `verdict` — решение реестра.
    /// - Output: причина для API/логов; nil для runtime_bound (решения не было).
    /// - What: достаёт пояснение из allowed/excluded.
    /// - Dependencies: `Verdict`.
    package static func reason(for verdict: Verdict) -> String? {
        switch verdict {
        case .allowed(let reason), .excluded(let reason): return reason
        case .runtimeBound: return nil
        }
    }

    /// - Input: `id` фрагмента.
    /// - Output: причина разрешения; nil, если id не в белом списке.
    /// - What: линейный поиск по замороженному белому списку.
    /// - Dependencies: `allowed`.
    package static func allowedReason(id: String) -> String? {
        allowed.first { $0.id == id }?.reason
    }

    /// - Input: `id` и необязательное тело фрагмента.
    /// - Output: true, если фрагмент можно подмешивать в промпт.
    /// - What: an allowed ID admits a bounded read only; its actual body,
    ///   source file, version and rendered header must match the reviewed edition.
    /// - Dependencies: pinned reviewed bytes, CryptoKit, maximum size and template gate.
    package static func isAllowed(id: String, fragment: PromptFragment? = nil) -> Bool {
        guard allowedIDs.contains(id), let reviewed = reviewedEditions[id] else { return false }
        guard let fragment else { return true }
        guard !fragment.isTemplate, fragment.bytes <= maxFragmentBytes,
              fragment.id.utf8.elementsEqual(id.utf8),
              fragment.file.utf8.elementsEqual((id + ".md").utf8),
              fragment.ccVersion.utf8.elementsEqual(reviewed.version.utf8),
              fragment.name.utf8.elementsEqual(reviewed.name.utf8) else { return false }
        let digest = SHA256.hash(data: Data(fragment.body.utf8)).map { String(format: "%02x", $0) }.joined()
        return digest.utf8.elementsEqual(reviewed.bodySHA256.utf8)
    }

    /// Все разрешённые id в порядке приоритета.
    package static var allowedIDsOrdered: [String] { allowed.map(\.id) }
}
