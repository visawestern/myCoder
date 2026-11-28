import Foundation

/// Внешний автономный режим: CEO получает задачу заказчика, готовит ТЗ,
/// после принятия ТЗ разбивает его на модули, открывает отдельный чат на каждый
/// модуль, ведёт каждый чат до результата и критикует ответы асинхронно.
///
/// Все внешние эффекты вынесены в порты. nil-значение порта означает реальную
/// реализацию (модель, чат, БД) — тесты подменяют только порты.
///
/// Инварианты (аудит 2026-11-28):
/// - одновременно идёт не больше одного прогона (`isRunning`);
/// - каждый прогон помечен поколением `epoch`; `stop()`/`submitTask` меняют
///   поколение, и устаревший прогон после любого `await` ничего не пишет;
/// - каждая итерация модуля = ровно одно сообщение в чат (критика + задание);
/// - ошибка отправки и рестарт приложения переводят режим в `.paused`.
@MainActor
final class CEOModeController: ObservableObject {
    struct Ports {
        var generateSpec: ((String) async throws -> String)?
        /// Делает проект задачи текущим перед созданием чатов; true — выбран.
        var selectProject: ((String) async -> Bool)?
        var openChat: ((String) async throws -> String)?
        var sendTask: ((String, String) async throws -> String)?
        var applyGoal: ((CEOGoal) async throws -> Void)?
        var persist: ((CEOModeSnapshot) -> Void)?
        var restore: (() -> CEOModeSnapshot?)?
    }

    /// Разрешение на один прогон, выданное синхронно (`startAcceptSpec`/`startResume`).
    struct Run {
        let generation: Int
        let applyGoals: Bool
    }

    static let shared = CEOModeController()
    static let critiqueHeader = "Critique (no solution hints):"

    @Published private(set) var snapshot = CEOModeSnapshot()
    var ports: Ports
    private var epoch = 0
    private var runGeneration: Int?

    /// Идёт ли сейчас прогон текущего поколения.
    var isRunning: Bool { runGeneration == epoch }

    init(ports: Ports = Ports()) {
        self.ports = ports
        let restored = ports.restore.map { $0() } ?? Self.loadDefaultSnapshot()
        if let restored {
            snapshot = Self.recovered(restored)
        }
    }

    /// Сохранённый `.running` означает, что прогон прервался (рестарт/краш):
    /// цикла уже нет, поэтому режим становится `.paused` и его можно продолжить.
    static func recovered(_ saved: CEOModeSnapshot) -> CEOModeSnapshot {
        guard saved.phase == .running else { return saved }
        var result = saved
        result.phase = .paused
        for (id, status) in result.statuses where status == .inProgress {
            result.statuses[id] = .pending
        }
        if result.lastError == nil {
            result.lastError = "CEO run was interrupted (app restarted while running)"
        }
        return result
    }

    /// Заказчик даёт задание; CEO сам готовит ТЗ и структуру модулей.
    ///
    /// - Input: текст задачи и путь проекта.
    /// - Output: none; состояние переходит в `.awaitingApproval` или `.blocked`.
    /// - What: генерирует ТЗ, раскладывает его на модули, проверяет дерево;
    ///   начинает новое поколение — прежний прогон больше ничего не пишет.
    /// - Dependencies: порт `generateSpec` или `InternalModelRunner`.
    func submitTask(_ task: String, projectPath: String) async throws {
        epoch += 1
        let generation = epoch
        let text = try await (ports.generateSpec ?? Self.generateSpecDefault)(task)
        guard generation == epoch else { return }
        let plan = CEOSpecDecomposer.decompose(text)
        let issues = CEOPlanValidator.validate(plan)
        snapshot = CEOModeSnapshot(
            task: task,
            projectPath: projectPath,
            specText: text,
            plan: plan,
            issues: issues,
            statuses: Dictionary(plan.modules.map { ($0.id, CEOModuleStatus.pending) },
                                 uniquingKeysWith: { first, _ in first }),
            phase: issues.isEmpty ? .awaitingApproval : .blocked
        )
        save()
    }

    /// Заказчик утверждает ТЗ: CEO открывает чаты и запускает волновой цикл.
    /// Ждёт весь цикл — для REST есть неблокирующий `startAcceptSpec` + `execute`.
    func acceptSpec() async throws {
        guard let run = startAcceptSpec() else { return }
        try await execute(run)
    }

    /// Синхронно занимает прогон и переводит режим в `.running`.
    /// nil — ТЗ не ждёт одобрения или прогон уже идёт.
    func startAcceptSpec() -> Run? {
        guard snapshot.phase == .awaitingApproval, !isRunning else { return nil }
        return claimRun(applyGoals: true)
    }

    /// Синхронно занимает прогон после паузы. nil — не на паузе или прогон идёт.
    func startResume() -> Run? {
        guard snapshot.phase == .paused, !isRunning else { return nil }
        return claimRun(applyGoals: false)
    }

    /// Выполняет занятый прогон: цели, недостающие чаты, волновой цикл.
    func execute(_ run: Run) async throws {
        defer {
            if runGeneration == run.generation { runGeneration = nil }
        }
        guard run.generation == epoch, runGeneration == run.generation else { return }
        if run.applyGoals {
            for goal in CEOGoalDeriver.goals(for: snapshot.plan) {
                try? await (ports.applyGoal ?? Self.applyGoalDefault)(goal)
                guard run.generation == epoch else { return }
            }
        }
        do {
            guard try await openMissingChats(run.generation) else { return }
        } catch {
            guard run.generation == epoch else { return }
            interrupt(moduleID: nil, error: error)
            throw error
        }
        try await drain(run.generation)
    }

    /// Ручная обратная связь заказчика текущему чату модуля.
    func provideFeedback(_ text: String) async throws {
        guard let id = snapshot.currentModuleID,
              let chatID = snapshot.chats[id] else { return }
        let generation = epoch
        _ = try await (ports.sendTask ?? Self.sendTaskDefault)(chatID, text)
        guard generation == epoch else { return }
        snapshot.critiques[id, default: []].append("customer: \(text)")
        save()
    }

    func pause() {
        guard snapshot.phase == .running else { return }
        snapshot.phase = .paused
        save()
    }

    func resume() async throws {
        guard let run = startResume() else { return }
        try await execute(run)
    }

    func stop() {
        epoch += 1
        runGeneration = nil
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

    private func claimRun(applyGoals: Bool) -> Run {
        runGeneration = epoch
        snapshot.phase = .running
        snapshot.lastError = nil
        save()
        return Run(generation: epoch, applyGoals: applyGoals)
    }

    private func orderedModules() -> [CEOModule] {
        let unique = snapshot.plan.uniqueModules
        let byID = Dictionary(unique.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return CEOWavePlanner.waves(for: snapshot.plan).flatMap { $0 }.compactMap { byID[$0] }
    }

    /// Открывает чат на каждый модуль без чата — в проекте задачи.
    /// false — поколение сменилось во время ожидания.
    private func openMissingChats(_ generation: Int) async throws -> Bool {
        let missing = orderedModules().filter { snapshot.chats[$0.id] == nil }
        guard !missing.isEmpty else { return true }
        _ = await (ports.selectProject ?? Self.selectProjectDefault)(snapshot.projectPath)
        guard generation == epoch else { return false }
        for module in missing {
            let title = "CEO · \(module.id) · \(module.title)"
            let chatID = try await (ports.openChat ?? Self.openChatDefault)(title)
            guard generation == epoch else { return false }
            snapshot.chats[module.id] = chatID
            save()
        }
        return true
    }

    /// Ошибка прогона: модуль снова ждёт, режим на паузе, текст ошибки виден в снапшоте.
    private func interrupt(moduleID: String?, error: Error) {
        if let moduleID, snapshot.statuses[moduleID] == .inProgress {
            snapshot.statuses[moduleID] = .pending
        }
        snapshot.phase = .paused
        let prefix = moduleID.map { "\($0): " } ?? ""
        snapshot.lastError = prefix + error.localizedDescription
        save()
    }

    private func drain(_ generation: Int) async throws {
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
            save()
            let message = Self.iterationMessage(module, critique: pendingCritique(for: module.id))
            let answer: String
            do {
                answer = try await (ports.sendTask ?? Self.sendTaskDefault)(chatID, message)
            } catch {
                guard generation == epoch else { return }
                interrupt(moduleID: module.id, error: error)
                throw error
            }
            guard generation == epoch else { return }
            evaluate(answer, for: module)
            if snapshot.phase != .running, snapshot.statuses[module.id] == .inProgress {
                snapshot.statuses[module.id] = .pending
            }
            save()
        }
    }

    /// Оценивает ответ на только что отправленное сообщение.
    private func evaluate(_ answer: String, for module: CEOModule) {
        let proof = CEOEvidenceParser.parse(answer: answer, for: module)
        snapshot.evidence[module.id] = proof
        let notes = CEOCritiqueEngine.critique(
            module: module, answer: answer, evidence: proof,
            reference: module.sourceReference)
        if notes.isEmpty {
            snapshot.statuses[module.id] = .accepted
            snapshot.critiques[module.id] = []
            return
        }
        let attempt = (snapshot.attempts[module.id] ?? 0) + 1
        snapshot.attempts[module.id] = attempt
        var allNotes = notes
        if let directive = CEOCritiqueEngine.manualDirective(attempts: attempt) {
            allNotes.append(directive)
            snapshot.statuses[module.id] = .blocked
            snapshot.phase = .blocked
        }
        snapshot.critiques[module.id] = allNotes
    }

    /// Критика прошлой попытки, которую надо отправить вместе с заданием.
    private func pendingCritique(for moduleID: String) -> String? {
        guard (snapshot.attempts[moduleID] ?? 0) > 0,
              let notes = snapshot.critiques[moduleID], !notes.isEmpty else { return nil }
        return notes.joined(separator: "\n")
    }

    /// Одно сообщение итерации: первое — задание, далее — критика + задание.
    static func iterationMessage(_ module: CEOModule, critique: String?) -> String {
        let prompt = modulePrompt(module)
        guard let critique else { return prompt }
        return "\(critiqueHeader)\n\(critique)\n\n\(prompt)"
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

    // MARK: - Fresh answer detection

    /// Что было в чате до отправки: ответ должен быть новее.
    struct AnswerBaseline {
        let ids: Set<String>
        let count: Int

        init(ids: Set<String>, count: Int) {
            self.ids = ids
            self.count = count
        }

        init(_ messages: [Message]) {
            self.init(ids: Set(messages.map(\.id)), count: messages.count)
        }
    }

    /// Последнее завершённое сообщение ассистента, появившееся после отправки.
    static func freshAssistantAnswer(in messages: [Message], after baseline: AnswerBaseline) -> String? {
        guard messages.count > baseline.count,
              let last = messages.last,
              !baseline.ids.contains(last.id),
              last.role == .assistant, last.isFinished,
              !last.content.isEmpty else { return nil }
        return last.content
    }

    /// Фиксирует состояние чата, отправляет и ждёт ответ именно на это сообщение.
    static func awaitFreshAnswer(post: () -> Void, load: () -> [Message],
                                 timeout: TimeInterval, pollNanoseconds: UInt64) async throws -> String {
        let baseline = AnswerBaseline(load())
        post()
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            try? await Task.sleep(nanoseconds: pollNanoseconds)
            if let answer = freshAssistantAnswer(in: load(), after: baseline) {
                return answer
            }
        } while Date() < deadline
        throw AppActionError.failed("CEO chat did not answer in time")
    }

    /// Проект задачи среди открытых в приложении (сравнение нормализованных путей).
    static func workspace(matching path: String, in workspaces: [Workspace]) -> Workspace? {
        guard !path.isEmpty else { return nil }
        let target = ChatSession.normalizedPath(path)
        return workspaces.first { ChatSession.normalizedPath($0.path) == target }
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

    /// Выбирает проект задачи, если он открыт; иначе чат создаётся в текущем.
    private static func selectProjectDefault(_ projectPath: String) async -> Bool {
        guard let state = __myCoderAppState,
              let target = workspace(matching: projectPath, in: state.workspaces) else { return false }
        if state.selectedWorkspace?.id != target.id {
            state.selectWorkspace(target)
        }
        return true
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
        try await awaitFreshAnswer(
            post: {
                NotificationCenter.default.post(
                    name: .apiSendRequested,
                    object: nil,
                    userInfo: ["message": text, "chatId": chatID])
            },
            load: { DatabaseBridge.shared.loadMessages(sessionId: chatID) },
            timeout: 180,
            pollNanoseconds: 1_500_000_000)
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
