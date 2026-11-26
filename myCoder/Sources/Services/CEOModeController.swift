import Foundation

/// Внешний автономный режим: CEO получает задачу заказчика, готовит ТЗ,
/// после принятия ТЗ разбивает его на модули, открывает отдельный чат на каждый
/// модуль, ведёт каждый чат до результата и критикует ответы асинхронно.
///
/// Все внешние эффекты вынесены в порты. nil-значение порта означает реальную
/// реализацию (модель, чатgoals, БД) — тесты подменяют только порты.
@MainActor
final class CEOModeController: ObservableObject {
    struct Ports {
        var generateSpec: ((String) async throws -> String)?
        var openChat: ((String) async throws -> String)?
        var sendTask: ((String, String) async throws -> String)?
        var notifyCritique: ((String, String) async throws -> Void)?
        var applyGoal: ((CEOGoal) async throws -> Void)?
        var persist: ((CEOModeSnapshot) -> Void)?
        var restore: (() -> CEOModeSnapshot?)?
    }

    static let shared = CEOModeController()

    @Published private(set) var snapshot = CEOModeSnapshot()
    var ports = Ports()

    init() {
        if let restored = ports.restore?() ?? Self.loadDefaultSnapshot() {
            snapshot = restored
        }
    }

    /// Заказчик даёт задание; CEO сам готовит ТЗ и структуру модулей.
    ///
    /// - Input: текст задачи и путь проекта.
    /// - Output: none; состояние переходит в `.awaitingApproval` или `.blocked`.
    /// - What: генерирует ТЗ, раскладывает его на модули, проверяет дерево.
    /// - Dependencies: порт `generateSpec` или `InternalModelRunner`.
    func submitTask(_ task: String, projectPath: String) async throws {
        let text = try await (ports.generateSpec ?? Self.generateSpecDefault)(task)
        let plan = CEOSpecDecomposer.decompose(text)
        let issues = CEOPlanValidator.validate(plan)
        snapshot = CEOModeSnapshot(
            task: task,
            projectPath: projectPath,
            specText: text,
            plan: plan,
            issues: issues,
            statuses: Dictionary(uniqueKeysWithValues: plan.modules.map { ($0.id, .pending) }),
            phase: issues.isEmpty ? .awaitingApproval : .blocked
        )
        save()
    }

    /// Заказчик утверждает ТЗ: CEO открывает чаты и запускает волновой цикл.
    func acceptSpec() async throws {
        guard snapshot.phase == .awaitingApproval else { return }
        for goal in CEOGoalDeriver.goals(for: snapshot.plan) {
            try? await (ports.applyGoal ?? Self.applyGoalDefault)(goal)
        }
        for module in orderedModules() {
            let title = "CEO · \(module.id) · \(module.title)"
            let chatID = try await (ports.openChat ?? Self.openChatDefault)(title)
            snapshot.chats[module.id] = chatID
        }
        snapshot.phase = .running
        save()
        try await drain()
    }

    /// Ручная обратная связь заказчика текущему чату модуля.
    func provideFeedback(_ text: String) async throws {
        guard let id = snapshot.currentModuleID,
              let chatID = snapshot.chats[id] else { return }
        _ = try await (ports.sendTask ?? Self.sendTaskDefault)(chatID, text)
        snapshot.critiques[id, default: []].append("customer: \(text)")
        save()
    }

    func pause() {
        guard snapshot.phase == .running else { return }
        snapshot.phase = .paused
        save()
    }

    func resume() async throws {
        guard snapshot.phase == .paused else { return }
        snapshot.phase = .running
        save()
        try await drain()
    }

    func stop() {
        snapshot = CEOModeSnapshot()
        save()
    }

    /// REST-представление состояния режима.
    func dictionary() -> [String: Any] {
        guard let data = try? JSONEncoder().encode(snapshot),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else { return ["phase": "idle"] }
        return dictionary
    }

    // MARK: - Loop

    private func orderedModules() -> [CEOModule] {
        let byID = Dictionary(uniqueKeysWithValues: snapshot.plan.modules.map { ($0.id, $0) })
        return CEOWavePlanner.waves(for: snapshot.plan).flatMap { $0 }.compactMap { byID[$0] }
    }

    private func drain() async throws {
        while snapshot.phase == .running {
            guard let module = orderedModules().first(where: { item in
                snapshot.statuses[item.id] != .accepted && snapshot.statuses[item.id] != .blocked
            }) else {
                snapshot.phase = CEOCompletion.isComplete(
                    plan: snapshot.plan, statuses: snapshot.statuses,
                    critiques: snapshot.critiques, evidence: snapshot.evidence) ? .done : .blocked
                save()
                return
            }
            snapshot.currentModuleID = module.id
            snapshot.statuses[module.id] = .inProgress
            guard let chatID = snapshot.chats[module.id] else {
                snapshot.phase = .blocked
                save()
                return
            }
            let prompt = Self.modulePrompt(module)
            let answer = try await (ports.sendTask ?? Self.sendTaskDefault)(chatID, prompt)
            let proof = CEOEvidenceParser.parse(answer: answer, for: module)
            snapshot.evidence[module.id] = proof
            let notes = CEOCritiqueEngine.critique(
                module: module, answer: answer, evidence: proof,
                reference: module.sourceReference)
            if notes.isEmpty {
                snapshot.statuses[module.id] = .accepted
                snapshot.critiques[module.id] = []
                save()
                continue
            }
            let attempt = (snapshot.attempts[module.id] ?? 0) + 1
            snapshot.attempts[module.id] = attempt
            var allNotes = notes
            if let directive = CEOCritiqueEngine.manualDirective(attempts: attempt) {
                allNotes.append(directive)
                snapshot.statuses[module.id] = .blocked
                snapshot.critiques[module.id] = allNotes
                snapshot.phase = .blocked
                save()
                return
            }
            snapshot.critiques[module.id] = allNotes
            try await (ports.notifyCritique ?? Self.notifyCritiqueDefault)(chatID, allNotes.joined(separator: "\n"))
            save()
        }
    }

    /// Формирует задание одному чату без подсказок решения.
    static func modulePrompt(_ module: CEOModule) -> String {
        let requirements = module.requirements.map { "- REQ: \($0)" }.joined(separator: "\n")
        let criteria = module.acceptanceCriteria.map { "- AC: \($0)" }.joined(separator: "\n")
        return """
        \(CEOSpecDecomposer.brief(for: module))
        \(requirements)
        \(criteria)
        Report \(module.standaloneTest) verdict as PASS/FAIL and mark every AC with PASS.
        """
    }

    private func save() {
        (ports.persist ?? Self.persistDefault)(snapshot)
    }

    // MARK: - Production defaults (nil = real implementation)

    private static func generateSpecDefault(_ task: String) async throws -> String {
        try await InternalModelRunner.complete(messages: [
            DirectChatMessage(role: "system", content: """
            You are the CEO agent. Produce a complete technical specification as standalone
            modules. Use "## MOD-ID: Title" headings and lines parent:, children:,
            source:, test:, - REQ:, - AC:. Acceptance criteria must be binary.
            Never invent source facts; write source-required: true when missing.
            """),
            DirectChatMessage(role: "user", content: task)
        ])
    }

    private static func openChatDefault(_ title: String) async throws -> String {
        guard let state = __myCoderAppState else {
            throw AppActionError.failed("app not ready: cannot open CEO chat")
        }
        guard let id = state.createLocalSessionForSend(title: title) else {
            throw AppActionError.failed("CEO chat was not created")
        }
        return id
    }

    private static func sendTaskDefault(_ chatID: String, _ text: String) async throws -> String {
        NotificationCenter.default.post(
            name: .apiSendRequested,
            object: nil,
            userInfo: ["message": text, "chatId": chatID])
        let deadline = Date().addingTimeInterval(180)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let messages = DatabaseBridge.shared.loadMessages(sessionId: chatID)
            if let last = messages.last, last.role == .assistant, last.isFinished,
               !last.content.isEmpty {
                return last.content
            }
        }
        throw AppActionError.failed("CEO chat did not answer in time")
    }

    private static func notifyCritiqueDefault(_ chatID: String, _ text: String) async throws {
        NotificationCenter.default.post(
            name: .apiSendRequested,
            object: nil,
            userInfo: ["message": "Critique (no solution hints):\n\(text)", "chatId": chatID])
    }

    private static func applyGoalDefault(_ goal: CEOGoal) async throws {
        _ = try GoalService.apply(
            .create(title: goal.title),
            homeDirectory: AppActionRouter.homeDirectory,
            language: __myCoderAppState?.appLanguage ?? .english)
    }

    private static func snapshotURL() -> URL {
        AppActionRouter.homeDirectory.appendingPathComponent("ceo-mode.json")
    }

    private static func loadDefaultSnapshot() -> CEOModeSnapshot? {
        guard let data = try? Data(contentsOf: snapshotURL()),
              let snapshot = try? JSONDecoder().decode(CEOModeSnapshot.self, from: data) else {
            return nil
        }
        return snapshot
    }

    private static func persistDefault(_ snapshot: CEOModeSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        let url = snapshotURL()
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: url)
    }
}
