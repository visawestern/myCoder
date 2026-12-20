import Foundation

import MyCoderCore

/// Сервисы, которыми пользуются инструменты хода (книга улучшений, п. 3.4):
/// фоновые команды, журнал доказательств чек-листа, виртуальная память
/// плана, языковые серверы, подключённые MCP-серверы и вопросы модели
/// пользователю. Раньше каждый был общим статическим экземпляром; теперь набор
/// принадлежит `AppEnvironment` и передаётся исполнителю инструментов и
/// субагентам. Исполнитель, созданный без набора
/// (тесты), получает свой пустой набор и ничего не делит с соседями.
package struct ToolRuntimeServices: Sendable {
    /// Фоновые команды терминала (видны в панели терминала).
    package let backgroundCommands: BackgroundCommandCenter
    /// Какие вызовы подтверждают пункты чек-листа.
    package let evidence: PlanEvidenceLedger
    /// Виртуальные файлы режима plan по чатам.
    package let planWorkspaces: PlanWorkspaceStore
    /// Языковые серверы проектов.
    package let lsp: LSPManager
    /// Подключённые MCP-серверы и их инструменты.
    package let mcp: LiveMCPRuntime
    /// Вопросы модели пользователю (`ask_user`), ждущие ответа.
    package let questions: WebQuestionCenter

    /// - Input: сервисы, которые нужно подменить; остальные создаются новыми.
    /// - Output: набор сервисов инструментов.
    /// - What: каждый вызов без аргументов — отдельный набор состояния.
    /// - Dependencies: конструкторы сервисов.
    package init(backgroundCommands: BackgroundCommandCenter = BackgroundCommandCenter(),
                 evidence: PlanEvidenceLedger = PlanEvidenceLedger(),
                 planWorkspaces: PlanWorkspaceStore = PlanWorkspaceStore(),
                 lsp: LSPManager = LSPManager(),
                 mcp: LiveMCPRuntime = LiveMCPRuntime(),
                 questions: WebQuestionCenter = WebQuestionCenter()) {
        self.backgroundCommands = backgroundCommands
        self.evidence = evidence
        self.planWorkspaces = planWorkspaces
        self.lsp = lsp
        self.mcp = mcp
        self.questions = questions
    }
}
