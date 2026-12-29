import MyCoderCore

package enum CommandActionCopy {
    case project, count, partial, noRunner, invalid, cancelled, approve, run, busy, empty, chooseModel, git, review, askReview, select, edit, newSkill, title, body, total, mine, delete, personal, filters, clear, local

    /// - Input: Russian language flag.
    /// - Output: Localized action label with English fallback.
    /// - What: Keep project actions and settings prompts consistent.
    /// - Dependencies: None.
    package func text(_ russian: Bool) -> String {
        switch self {
        case .project: return russian ? "Откройте проект для этой команды." : "Open a project for this command."
        case .count: return russian ? "Проверено файлов" : "Files scanned"
        case .partial: return russian ? " · неполная выборка" : " · partial scan"
        case .noRunner: return russian ? "Тесты не запущены. В проекте не найден тестовый раннер." : "Tests did not run. No project test runner was detected."
        case .invalid: return russian ? "Фильтр не поддерживается. Запустите команду без аргументов." : "Unsupported test selector. Run the command without arguments."
        case .cancelled: return russian ? "Выполнение отменено." : "Run cancelled."
        case .approve: return russian ? "Разрешить запуск кода проекта?" : "Allow this project’s code to run?"
        case .run: return russian ? "Запустить" : "Run"
        case .busy: return russian ? "Чат сейчас занят или доступен только для чтения." : "Chat is busy or read-only."
        case .empty: return russian ? "В чате ещё нет сообщений." : "This chat is empty."
        case .chooseModel: return russian ? "Выберите API-модель для сводки." : "Choose an API model to summarize."
        case .git: return russian ? "Откройте Git-репозиторий." : "Open a Git repository."
        case .review: return russian ? "Просмотр изменений" : "Review changes"
        case .askReview: return russian ? "Подготовить запрос ревью" : "Prepare review request"
        case .select: return russian ? "В чат" : "Use in chat"
        case .edit: return russian ? "Изменить" : "Edit"
        case .newSkill: return russian ? "Новый навык" : "New skill"
        case .title: return russian ? "Название" : "Name"
        case .body: return russian ? "Текст навыка" : "Skill content"
        case .total: return russian ? "Всего навыков" : "Total skills"
        case .mine: return russian ? "Мои навыки" : "My skills"
        case .delete: return russian ? "Удалить навык?" : "Delete skill?"
        case .personal: return russian ? "Личная версия" : "Personal edition"
        case .filters: return russian ? "Фильтры" : "Filters"
        case .clear: return russian ? "Сбросить изменения" : "Restore original"
        case .local: return russian ? "Локальная библиотека" : "Local library"
        }
    }
}
