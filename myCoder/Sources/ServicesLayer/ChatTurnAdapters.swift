import Foundation

import MyCoderCore

/// Состояние одного хода между движком, гейтом одобрений и исполнителем.
/// Живёт в ссылке: замыкания движка escaping, а вью — структура.
@MainActor
package final class DirectTurnEngineState {
    package var timelineParts: [MessagePartContent] = []
    package var repeatCache = ToolCallRepeatCache()
    /// Отпечатки вызовов, уже одобренных пользователем в этом ходе.
    package var approvedCalls: Set<String> = []
    /// Из них разрешённые именно на красной карточке разрушительной команды.
    package var destructiveApproved: Set<String> = []
    /// Вызовы без результата (для честной пометки при отмене).
    package var startedCalls: [String: String] = [:]
    package var finishedCalls: Set<String> = []
    package var finalText = ""
    package var finalUsage: UsageCapture?
    package var allRawEvents: [String] = []
    package var reasoningChunks: [String] = []
    package var reasoningStartedAt: Date?
    /// id фоновых задач, чей результат уже попал в чат.
    package var reportedBackgroundIDs: Set<String> = []
    /// Последняя служебная строка (дедуп заметок в сообщении).
    package var lastNotice: String?

    package init() {}

    /// - Input: вызов инструмента.
    /// - Output: стабильный отпечаток имени и аргументов.
    /// - What: согласует решение гейта с исполнением (какой вызов одобрен).
    /// - Dependencies: нет.
    package static func fingerprint(_ call: WebToolCall) -> String {
        // Структурное кодирование вместо склейки строками: значения с "&"/"="
        // не должны давать тот же отпечаток, что и другой набор аргументов
        // (одобренный вызов иначе снял бы гейт с другого).
        let pairs = call.arguments.sorted { $0.key < $1.key }.map { [$0.key, $0.value] }
        guard let data = try? JSONSerialization.data(withJSONObject: [call.name, pairs]) else {
            return call.name
        }
        return data.base64EncodedString()
    }
}

/// Исполнитель инструментов прямого хода поверх `ProjectWebToolExecutor`.
package struct ChatTurnToolExecutor: TurnToolExecuting {
    package let executeCall: (WebToolCall) async -> String
    /// Корень проекта хода: чтение за ним — внешний источник (книга, п. 8.2).
    /// Пустой — граница неизвестна, внешними считаются только веб и MCP.
    package let projectRoot: String

    /// - Input: корень проекта хода (пустой — без границы) и замыкание
    ///   исполнения.
    /// - Output: адаптер исполнителя для `TurnEngine`.
    /// - What: хранит корень и замыкание.
    /// - Dependencies: нет.
    package init(projectRoot: String = "", executeCall: @escaping (WebToolCall) async -> String) {
        self.projectRoot = projectRoot
        self.executeCall = executeCall
    }

    /// - Input: вызов инструмента.
    /// - Output: результат исполнения.
    /// - What: проксирует замыкание вью.
    /// - Dependencies: `executeCall`.
    package func execute(_ call: WebToolCall) async -> String {
        await executeCall(call)
    }

    /// - Input: вызов инструмента.
    /// - Output: метка внешнего источника или nil.
    /// - What: веб, браузер, поиск, MCP и чтение файла вне `projectRoot`
    ///   заражают ход (книга, п. 8.2); чтение внутри проекта — нет.
    /// - Dependencies: `UntrustedToolOutput.source`.
    package func externalSource(of call: WebToolCall) async -> String? {
        UntrustedToolOutput.source(for: call, projectRoot: projectRoot)
    }
}

/// Гейт одобрений прямого хода: карточки в чате и plan-политика.
package struct ChatTurnApprovalGate: TurnApprovalGate {
    /// Вызов и признак «ход уже читал внешний источник» (книга, п. 8.2).
    package let approveCall: (WebToolCall, Bool) async -> TurnApprovalVerdict

    package init(approveCall: @escaping (WebToolCall, Bool) async -> TurnApprovalVerdict) {
        self.approveCall = approveCall
    }

    /// - Input: имя инструмента и аргументы.
    /// - Output: вердикт с причиной для модели.
    /// - What: собирает вызов и делегирует решению вью (обычный путь).
    /// - Dependencies: `approveCall`.
    package func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
        await approveCall(WebToolCall(name: tool, arguments: arguments), false)
    }

    /// - Input: имя мутирующего инструмента, аргументы, внешний источник.
    /// - Output: вердикт пользователя.
    /// - What: после внешнего чтения карточка обязательна (requiresUserVerdict).
    /// - Dependencies: `approveCall`.
    package func approveAfterExternalRead(tool: String, arguments: [String: String], source: String) async -> TurnApprovalVerdict {
        await approveCall(WebToolCall(name: tool, arguments: arguments), true)
    }
}

/// Ремонт текстовых вызовов прямого хода: внутренняя модель, затем роль
/// «Tool calls» со строками консоли (книга, п. 2.1, 2.4).
package struct ChatTurnToolCallRepairer: TurnToolCallRepairing {
    package let repairCall: (String, String?, [DirectChatMessage]) async -> (calls: [WebToolCall], timedOut: Bool)

    /// - Input: замыкание ремонта вью.
    /// - Output: адаптер для движка.
    /// - What: хранит замыкание.
    /// - Dependencies: нет.
    package init(
        repairCall: @escaping (String, String?, [DirectChatMessage]) async -> (calls: [WebToolCall], timedOut: Bool)
    ) {
        self.repairCall = repairCall
    }

    /// - Input: ответ модели, причина конца, переписка хода.
    /// - Output: вызовы ремонта и признак таймаута.
    /// - What: проксирует результат ремонта в движок.
    /// - Dependencies: `repairCall`.
    package func repair(response: String, finishReason: String?,
                        conversation: [DirectChatMessage]) async -> (calls: [WebToolCall], timedOut: Bool) {
        await repairCall(response, finishReason, conversation)
    }
}
