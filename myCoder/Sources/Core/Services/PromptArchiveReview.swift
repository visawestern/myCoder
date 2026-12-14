import Foundation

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
        if let reason = allowedReason(id: id) { return .allowed(reason: reason) }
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
    /// - What: шаблоны `${…}` и фрагменты больше `maxFragmentBytes` запрещены
    ///   даже при наличии id в белом списке.
    /// - Dependencies: `allowedIDs`, `maxFragmentBytes`, `PromptFragment`.
    package static func isAllowed(id: String, fragment: PromptFragment? = nil) -> Bool {
        if let fragment {
            if fragment.isTemplate { return false }
            if fragment.bytes > maxFragmentBytes { return false }
        }
        return allowedIDs.contains(id)
    }

    /// Все разрешённые id в порядке приоритета.
    package static var allowedIDsOrdered: [String] { allowed.map(\.id) }
}
