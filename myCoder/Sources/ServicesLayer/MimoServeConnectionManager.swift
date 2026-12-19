import Foundation

import MyCoderCore
import MyCoderStorage
/// Режим работы с MiMo Serve
package enum MimoServeMode {
    case required      // Legacy: всё зависит от сервера
    case optional      // Новый: БД локально, сервер только для tool execution
    case offline       // Полностью offline режим
}

/// Менеджер состояния подключения к MiMo Serve
/// Теперь сервер опциональный — только для tool execution
package class MimoServeConnectionManager: ObservableObject {
    @Published package var isConnected = false
    @Published package var mode: MimoServeMode = .optional
    @Published package var lastConnectionAttempt: Date?
    @Published package var connectionError: String?
    
    private let client: MimoServeClient
    private var reconnectTask: Task<Void, Never>?
    
    
    /// Проверить доступность сервера (без блокировки UI)
    /// - Input: нет
    /// - Output: нет
    /// - What: Проверить доступность сервера (без блокировки UI)
    /// - Dependencies: нет
    package func checkAvailability() async {
        lastConnectionAttempt = Date()
        
        do {
            let health = try await client.health()
            await MainActor.run {
                self.isConnected = health.healthy
                self.connectionError = nil
            }
        } catch {
            await MainActor.run {
                self.isConnected = false
                self.connectionError = error.localizedDescription
            }
        }
    }
    
    /// Попытка подключения (но не блокирует работу приложения)
    /// - Input: нет
    /// - Output: нет
    /// - What: Попытка подключения (но не блокирует работу приложения)
    /// - Dependencies: нет
    package func attemptConnection() {
        reconnectTask?.cancel()
        reconnectTask = Task {
            await checkAvailability()
        }
    }
    
    /// Проверить нужен ли сервер для операции
    /// - Input: `operation` — ServerDependentOperation
    /// - Output: Bool
    /// - What: Проверить нужен ли сервер для операции
    /// - Dependencies: `ServerDependentOperation`
    package func isRequiredForOperation(_ operation: ServerDependentOperation) -> Bool {
        switch mode {
        case .required:
            return true
        case .optional:
            // Только tool execution требует сервер
            return operation == .toolExecution
        case .offline:
            return false
        }
    }
    
    /// Получить статус для отображения в UI
    /// - Input: нет
    /// - Output: String
    /// - What: Получить статус для отображения в UI
    /// - Dependencies: `Connected`, `Offline`, `Local`
    package func statusMessage() -> String {
        if isConnected {
            return "Connected to the local agent"
        } else if mode == .offline {
            return "Offline mode"
        } else {
            return "Local agent unavailable (tool execution disabled)"
        }
    }
    
    deinit {
        reconnectTask?.cancel()
    }
    package init(client: MimoServeClient) {
        self.client = client
    }

}

/// Операции, которые могут зависеть от сервера
package enum ServerDependentOperation {
    case loadProjects       // Теперь из БД
    case loadSessions       // Теперь из БД
    case loadMessages       // Теперь из БД
    case toolExecution      // ТРЕБУЕТ сервер
    case modelsList         // Опционально (можно из БД)
}

/// Адаптер для миграции с server-зависимой архитектуры на локальную БД
package class ServerToLocalMigrationAdapter {
    private let db = DatabaseBridge.shared
    private let client: MimoServeClient

    package init(client: MimoServeClient) {
        self.client = client
    }
    
    
    /// Загрузить проекты: сначала из БД, затем опционально синхронизировать с сервером
    /// - Input: нет
    /// - Output: [Workspace]
    /// - What: Загрузить проекты: сначала из БД, затем опционально синхронизировать с сервером
    /// - Dependencies: `Workspace`
    package func loadProjects() async -> [Workspace] {
        // 1. Загрузить из локальной БД (всегда доступно)
        let localProjects = db.loadProjects()
        
        // 2. Попытаться получить данные с сервера (не блокирует если недоступен)
        if let serverProject = try? await client.projectCurrent() {
            // Обновить git info из сервера если доступен
            let projectId = serverProject.worktree
            db.upsertProject(
                id: projectId,
                name: (projectId as NSString).lastPathComponent,
                path: serverProject.worktree
            )
        }
        
        return localProjects
    }
    
    /// Загрузить сессии: сначала из БД, затем опционально синхронизировать
    /// - Input: `projectId` — String
    /// - Output: [ChatSession]
    /// - What: Загрузить сессии: сначала из БД, затем опционально синхронизировать
    /// - Dependencies: `ChatSession`
    package func loadSessions(projectId: String) async -> [ChatSession] {
        // 1. Загрузить из локальной БД
        let localSessions = db.loadSessions(projectId: projectId)
        
        // 2. Опционально синхронизировать с сервером
        if let serverSessions = try? await client.sessions() {
            // Merge: добавить новые сессии из сервера в БД
            for serverSession in serverSessions {
                let exists = localSessions.contains { $0.id == serverSession.id }
                if !exists {
                    db.createSession(
                        id: serverSession.id,
                        projectId: projectId,
                        title: serverSession.title,
                        directory: serverSession.directory,
                        branch: nil
                    )
                }
            }
            
            // Перезагрузить из БД после sync
            return db.loadSessions(projectId: projectId)
        }
        
        return localSessions
    }
    
    /// Загрузить сообщения: всегда из БД, сервер не нужен
    /// - Input: `sessionId` — String
    /// - Output: [Message]
    /// - What: Загрузить сообщения: всегда из БД, сервер не нужен
    /// - Dependencies: `Message`
    package func loadMessages(sessionId: String) -> [Message] {
        return db.loadMessages(sessionId: sessionId, limit: nil)
    }
    
    /// Отправить сообщение: ТРЕБУЕТ сервер для tool execution
    /// - Input: `sessionId` — String, `parts` — [MessageContentPart], `options` — MessageSendOptions
    /// - Output: [MimoMessageResponse]
    /// - What: Отправить сообщение: ТРЕБУЕТ сервер для tool execution
    /// - Dependencies: `MessageSendOptions`, `MimoMessageResponse`
    package func sendMessage(
        sessionId: String,
        parts: [MessageContentPart],
        options: MessageSendOptions
    ) async throws -> [MimoMessageResponse] {
        // Tool execution ТРЕБУЕТ сервер
        return try await client.sendMessage(
            sessionID: sessionId,
            parts: parts,
            options: options
        )
    }
    
    /// Проверить доступен ли tool execution
    /// - Input: нет
    /// - Output: Bool
    /// - What: Проверить доступен ли tool execution
    /// - Dependencies: нет
    package func isToolExecutionAvailable() async -> Bool {
        do {
            let health = try await client.health()
            return health.healthy
        } catch {
            return false
        }
    }
}
