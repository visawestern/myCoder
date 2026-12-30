import Foundation

import MyCoderCore

/// Тексты карточек сбора контекста (журнал «что модель получила»). Остальной
/// журнал уже строит `ContextAssemblyLogLogic`; эти строки жили во вьюхах
/// `ChatPanelView+DirectSend*` и собирались там вручную. Здесь они чистые
/// функции: вьюха только передаёт числа и пути, текст тестируется без UI.
package enum ContextActionText {
    /// Подстановка для пустого корня проекта в строках журнала.
    static let noProject = "не открыт"

    /// - Input: корень проекта (может быть пустым).
    /// - Output: корень или «не открыт».
    /// - What: единая подпись проекта для всех строк журнала.
    /// - Dependencies: нет.
    static func project(_ root: String) -> String {
        root.isEmpty ? noProject : root
    }

    /// - Input: число прошлых ходов в контексте и корень проекта.
    /// - Output: итог шага «Запрос».
    /// - What: сколько истории ушло в запрос и в каком проекте.
    /// - Dependencies: `project(_:)`.
    package static func requestResult(priorTurns: Int, projectRoot: String) -> String {
        "История: \(priorTurns) ход(ов); проект: \(project(projectRoot))"
    }

    /// Заголовок шага системной инструкции.
    package static let systemTitle = "Системная инструкция"
    /// Что делает шаг системной инструкции.
    package static let systemProcessing = "Собираю правила проекта, режим работы и правила провайдера"

    /// - Input: модель, корень проекта, имя режима агента.
    /// - Output: строка «запроса» шага системной инструкции.
    /// - What: показывает, под какую модель, проект и режим собраны правила.
    /// - Dependencies: `project(_:)`.
    package static func systemRequest(modelID: String, projectRoot: String, mode: String) -> String {
        "Модель: \(modelID); проект: \(project(projectRoot)); режим: \(mode)"
    }

    /// - Input: стадия компилятора, запрос, каталог навыков, размер индекса.
    /// - Output: строка запроса для записи журнала стадии.
    /// - What: журнал графа получает ограниченные сущности, а не полный текст хода.
    /// - Dependencies: `PointContextQueryLogic`, `skillsRequest`, `filesRequest`.
    package static func compilerStageRequest(
        _ stage: ContextStageLogLogic.Stage,
        message: String,
        query: PointContextQueryLogic.BoundedQuery,
        skillsDirectoryPath: String?,
        indexedFileCount: Int,
        language: AppLanguage = .english
    ) -> String {
        switch stage {
        case .skills:
            guard let skillsDirectoryPath else { return automaticSkillsDisabled(language) }
            return skillsRequest(directoryPath: skillsDirectoryPath, query: query)
        case .graph:
            return PointContextQueryLogic.graphRequestSummary(query, indexedFileCount: indexedFileCount)
        case .files:
            return filesRequest(query: query)
        case .impact:
            return PointContextQueryLogic.requestSummary(for: message)
        default:
            return ""
        }
    }

    /// - Input: selected interface language for the actual automatic compiler stage.
    /// - Output: explicit notice that there is no legacy filesystem skill discovery.
    /// - What: acknowledge project rules without claiming a local guide search occurred here.
    /// - Dependencies: AppLanguage; no path or user profile read.
    private static func automaticSkillsDisabled(_ language: AppLanguage) -> String {
        switch language {
        case .english: "Project rules; automatic filesystem skill lookup is disabled."
        case .russian: "Правила проекта; автоматический поиск скиллов в файловой системе отключён."
        case .spanish: "Reglas del proyecto; búsqueda automática de habilidades en archivos desactivada."
        case .french: "Règles du projet ; recherche automatique de compétences dans les fichiers désactivée."
        case .german: "Projektregeln; automatische Skill-Suche im Dateisystem deaktiviert."
        case .chineseSimplified: "项目规则；已禁用文件系统中的自动技能查找。"
        case .japanese: "プロジェクトのルール。ファイルシステムのスキル自動検索は無効です。"
        case .korean: "프로젝트 규칙; 파일 시스템 스킬 자동 검색이 비활성화되었습니다."
        case .portuguese: "Regras do projeto; busca automática de habilidades em arquivos desativada."
        case .arabic: "قواعد المشروع؛ البحث التلقائي عن المهارات في نظام الملفات معطّل."
        }
    }

    /// - Input: путь каталога скиллов и ограниченный запрос хода.
    /// - Output: «запрос» шага скиллов.
    /// - What: где ищутся скиллы и по какому запросу.
    /// - Dependencies: `PointContextQueryLogic.evidenceRequestSummary`.
    package static func skillsRequest(directoryPath: String, query: PointContextQueryLogic.BoundedQuery) -> String {
        "Каталог скиллов: \(directoryPath)\n\(PointContextQueryLogic.evidenceRequestSummary(query))"
    }

    /// - Input: ограниченный запрос хода; бюджет и предел кандидатов —
    ///   по умолчанию те, с которыми ход вызывает компилятор контекста.
    /// - Output: «запрос» шага чтения файлов.
    /// - What: в каких рамках компилятор контекста выбирает файлы.
    /// - Dependencies: `TurnContextCompiler`, `PointContextQueryLogic.evidenceRequestSummary`.
    package static func filesRequest(
        query: PointContextQueryLogic.BoundedQuery,
        budgetTokens: Int = TurnContextCompiler.defaultBudgetTokens,
        maxFiles: Int = TurnContextCompiler.defaultMaxFiles
    ) -> String {
        "Бюджет: \(budgetTokens) токенов · кандидатов до \(maxFiles)\n"
            + PointContextQueryLogic.evidenceRequestSummary(query)
    }

    /// - Input: корень проекта.
    /// - Output: «запрос» шага индекса.
    /// - What: какой каталог индексируется.
    /// - Dependencies: нет.
    package static func indexRequest(projectRoot: String) -> String {
        "Корень проекта: \(projectRoot)"
    }

    /// - Input: число файлов в индексе.
    /// - Output: итог шага индекса.
    /// - What: пустой индекс назван явно — это повод для предупреждения.
    /// - Dependencies: нет.
    package static func indexResult(fileCount: Int) -> String {
        fileCount == 0 ? "Индекс пуст: файлов в индексе 0." : "Файлов в индексе: \(fileCount)."
    }

    /// - Input: число файлов в индексе.
    /// - Output: уточнение строки стадии памяти, пустое при пустом индексе.
    /// - What: подпись к строке «читаю память».
    /// - Dependencies: нет.
    package static func memoryStageDetail(fileCount: Int) -> String {
        fileCount == 0 ? "" : "файлов в индексе: \(fileCount)"
    }

    /// - Input: корень проекта.
    /// - Output: «запрос» шага памяти.
    /// - What: чья память читается.
    /// - Dependencies: нет.
    package static func memoryRequest(projectRoot: String) -> String {
        "Память проекта: \(projectRoot)"
    }

    /// - Input: признак сбоя чтения, его причина, число чанков и новых из переписки.
    /// - Output: итог шага памяти.
    /// - What: сбой виден явно; иначе — сколько чанков и сколько добыто заново.
    /// - Dependencies: нет.
    package static func memoryResult(failed: Bool, failureReason: String, chunks: Int, mined: Int) -> String {
        if failed { return "Память проекта не прочитана: \(failureReason)" }
        if mined > 0 { return "Чанков памяти: \(chunks) (новых из переписки: \(mined))." }
        return "Чанков памяти: \(chunks)."
    }

    /// Заголовок шага состояния задачи.
    package static let ledgerTitle = "Состояние задачи"
    /// Что делает шаг состояния задачи.
    package static let ledgerProcessing = "Читаю сохранённое состояние задачи и объединяю его с видимыми ходами"

    /// - Input: id сессии и её цель (nil — цели нет).
    /// - Output: «запрос» шага состояния задачи.
    /// - What: для какой сессии и цели читается леджер.
    /// - Dependencies: нет.
    package static func ledgerRequest(sessionID: String, goal: String?) -> String {
        "Сессия: \(sessionID); цель: \(goal ?? "не задана")"
    }
}

/// Системные сообщения ленты о целях: как и прочие системные сообщения
/// сервисов, они пишутся в ленту чата, а не собираются во вьюхе.
package enum GoalFeedText {
    /// - Input: название выполненной цели.
    /// - Output: системное сообщение о запуске итоговой проверки плана.
    /// - What: отмечает выполнение промежуточной цели.
    /// - Dependencies: нет.
    package static func goalAchieved(title: String) -> String {
        "🎯 Цель выполнена: \(title). Запущена итоговая проверка плана."
    }

    /// Сообщение после полной проверки плана: цели остановлены.
    package static let planVerified = "🎉 План полностью проверен и отмечен прогрессом >95/100. Цель остановлена."
    /// Ответ команды целей, когда целей нет.
    package static let noGoals = "🎯 Целей нет."

    /// - Input: описание ошибки команды целей.
    /// - Output: ответ ленты об ошибке.
    /// - What: ошибка команды видна в чате, а не теряется.
    /// - Dependencies: нет.
    package static func commandFailed(_ reason: String) -> String {
        "Ошибка команды цели: \(reason)"
    }
}
