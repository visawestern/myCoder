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
package final class CEOModeController: ObservableObject {
    package struct Ports {
        package var generateSpec: ((String) async throws -> String)?
        /// Делает проект задачи текущим перед созданием чатов; true — выбран.
        package var selectProject: ((String) async -> Bool)?
        package var openChat: ((String) async throws -> String)?
        package var sendTask: ((String, String) async throws -> String)?
        package var applyGoal: ((CEOGoal) async throws -> Void)?
        package var persist: ((CEOModeSnapshot) -> Void)?
        package var restore: (() -> CEOModeSnapshot?)?

        package init(generateSpec: ((String) async throws -> String)? = nil, selectProject: ((String) async -> Bool)? = nil, openChat: ((String) async throws -> String)? = nil, sendTask: ((String, String) async throws -> String)? = nil, applyGoal: ((CEOGoal) async throws -> Void)? = nil, persist: ((CEOModeSnapshot) -> Void)? = nil, restore: (() -> CEOModeSnapshot?)? = nil) {
            self.generateSpec = generateSpec
            self.selectProject = selectProject
            self.openChat = openChat
            self.sendTask = sendTask
            self.applyGoal = applyGoal
            self.persist = persist
            self.restore = restore
        }
    }

    /// Разрешение на один прогон, выданное синхронно (`startAcceptSpec`/`startResume`).
    package struct Run {
        package let generation: Int
        package let applyGoals: Bool

        package init(generation: Int, applyGoals: Bool) {
            self.generation = generation
            self.applyGoals = applyGoals
        }
    }

    package static let shared = CEOModeController()
    package static let critiqueHeader = "Critique (no solution hints):"

    @Published package private(set) var snapshot = CEOModeSnapshot()
    package var ports: Ports
    private var epoch = 0
    private var runGeneration: Int?

    /// Идёт ли сейчас прогон текущего поколения.
    package var isRunning: Bool { runGeneration == epoch }

    package init(ports: Ports = Ports()) {
        self.ports = ports
        let restored = ports.restore.map { $0() } ?? Self.loadDefaultSnapshot()
        if let restored {
            snapshot = Self.recovered(restored)
        }
    }

    /// Сохранённый `.running` означает, что прогон прервался (рестарт/краш):
    /// цикла уже нет, поэтому режим становится `.paused` и его можно продолжить.
    /// - Input: `saved` — CEOModeSnapshot
    /// - Output: CEOModeSnapshot
    /// - What: Сохранённый `.running` означает, что прогон прервался (рестарт/краш): цикла уже нет, поэтому режим становится `.paused` и его можно продолжить.
    /// - Dependencies: `CEOModeSnapshot`, `CEO`
    package static func recovered(_ saved: CEOModeSnapshot) -> CEOModeSnapshot {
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
    package func submitTask(_ task: String, projectPath: String) async throws {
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
    /// - Input: нет
    /// - Output: нет
    /// - What: Заказчик утверждает ТЗ: CEO открывает чаты и запускает волновой цикл. Ждёт весь цикл — для REST есть неблокирующий `startAcceptSpec` + `execute`.
    /// - Dependencies: нет
    package func acceptSpec() async throws {
        guard let run = startAcceptSpec() else { return }
        try await execute(run)
    }

    /// Синхронно занимает прогон и переводит режим в `.running`.
    /// nil — ТЗ не ждёт одобрения или прогон уже идёт.
    /// - Input: нет
    /// - Output: Run?
    /// - What: Синхронно занимает прогон и переводит режим в `.running`. nil — ТЗ не ждёт одобрения или прогон уже идёт.
    /// - Dependencies: `Run`
    package func startAcceptSpec() -> Run? {
        guard snapshot.phase == .awaitingApproval, !isRunning else { return nil }
        return claimRun(applyGoals: true)
    }

    /// Синхронно занимает прогон после паузы. nil — не на паузе или прогон идёт.
    /// - Input: нет
    /// - Output: Run?
    /// - What: Синхронно занимает прогон после паузы. nil — не на паузе или прогон идёт.
    /// - Dependencies: `Run`
    package func startResume() -> Run? {
        guard snapshot.phase == .paused, !isRunning else { return nil }
        return claimRun(applyGoals: false)
    }

    /// Выполняет занятый прогон: цели, недостающие чаты, волновой цикл.
    /// - Input: `run` — Run
    /// - Output: нет
    /// - What: Выполняет занятый прогон: цели, недостающие чаты, волновой цикл.
    /// - Dependencies: `Run`, `CEOGoalDeriver.goals`
    package func execute(_ run: Run) async throws {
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
    /// - Input: `text` — String
    /// - Output: нет
    /// - What: Ручная обратная связь заказчика текущему чату модуля.
    /// - Dependencies: нет
    package func provideFeedback(_ text: String) async throws {
        guard let id = snapshot.currentModuleID,
              let chatID = snapshot.chats[id] else { return }
        let generation = epoch
        _ = try await (ports.sendTask ?? Self.sendTaskDefault)(chatID, text)
        guard generation == epoch else { return }
        snapshot.critiques[id, default: []].append("customer: \(text)")
        save()
    }

    /// Ставит режим CEO на паузу.
    ///
    /// - Input: нет
    /// - Output: нет — меняет snapshot.phase на .paused и сохраняет снапшот.
    /// - What: Срабатывает только в фазе .running; в остальных фазах ничего не делает. Текущий прогон завершится на следующей проверке phase в цикле drain.
    /// - Dependencies: snapshot, save()
    package func pause() {
        guard snapshot.phase == .running else { return }
        snapshot.phase = .paused
        save()
    }

    /// Продолжает приостановленный режим CEO.
    ///
    /// - Input: нет
    /// - Output: нет; бросает ошибку отправки из execute.
    /// - What: Занимает прогон через startResume(); если режим не на паузе или прогон уже идёт, выходит без действий. Иначе выполняет execute без повторного применения целей.
    /// - Dependencies: startResume(), execute(_:)
    package func resume() async throws {
        guard let run = startResume() else { return }
        try await execute(run)
    }

    /// Полностью останавливает режим CEO и сбрасывает состояние.
    ///
    /// - Input: нет
    /// - Output: нет — снапшот становится пустым CEOModeSnapshot (фаза idle), сохраняется.
    /// - What: Увеличивает epoch (устаревший прогон после любого await ничего не пишет), обнуляет runGeneration и снапшот.
    /// - Dependencies: epoch, runGeneration, save()
    package func stop() {
        epoch += 1
        runGeneration = nil
        snapshot = CEOModeSnapshot()
        save()
    }

    /// REST-представление состояния режима.
    /// - Input: нет
    /// - Output: [String: Any]
    /// - What: REST-представление состояния режима.
    /// - Dependencies: `JSONEncoder`, `JSONSerialization.jsonObject`
    package func dictionary() -> [String: Any] {
        guard let data = try? JSONEncoder().encode(snapshot),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else { return ["phase": "idle"] }
        return dictionary
    }

    // MARK: - Loop

    /// Синхронно занимает прогон и фиксирует его поколение.
    ///
    /// - Input: applyGoals — применять ли цели из плана в начале прогона.
    /// - Output: Run — разрешение на прогон с текущим поколением.
    /// - What: Запоминает epoch как runGeneration, переводит фазу в .running, очищает lastError и сохраняет снапшот.
    /// - Dependencies: epoch, runGeneration, snapshot, save()
    private func claimRun(applyGoals: Bool) -> Run {
        runGeneration = epoch
        snapshot.phase = .running
        snapshot.lastError = nil
        save()
        return Run(generation: epoch, applyGoals: applyGoals)
    }

    /// Возвращает уникальные модули плана в порядке волн выполнения.
    ///
    /// - Input: нет
    /// - Output: [CEOModule] — модули плана в порядке волн; дубликаты по id отброшены (остаётся первый).
    /// - What: Строит словарь модулей по id, получает волны от CEOWavePlanner, разворачивает их и сопоставляет id с модулями.
    /// - Dependencies: CEOWavePlanner, snapshot.plan
    private func orderedModules() -> [CEOModule] {
        let unique = snapshot.plan.uniqueModules
        let byID = Dictionary(unique.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return CEOWavePlanner.waves(for: snapshot.plan).flatMap { $0 }.compactMap { byID[$0] }
    }

    /// Открывает чат на каждый модуль без чата — в проекте задачи.
    /// false — поколение сменилось во время ожидания.
    /// - Input: `generation` — Int
    /// - Output: Bool
    /// - What: Открывает чат на каждый модуль без чата — в проекте задачи. false — поколение сменилось во время ожидания.
    /// - Dependencies: `CEO`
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
    /// - Input: `moduleID` — String?, `error` — Error
    /// - Output: нет
    /// - What: Ошибка прогона: модуль снова ждёт, режим на паузе, текст ошибки виден в снапшоте.
    /// - Dependencies: нет
    private func interrupt(moduleID: String?, error: Error) {
        if let moduleID, snapshot.statuses[moduleID] == .inProgress {
            snapshot.statuses[moduleID] = .pending
        }
        snapshot.phase = .paused
        let prefix = moduleID.map { "\($0): " } ?? ""
        snapshot.lastError = prefix + error.localizedDescription
        save()
    }

    /// Главный цикл: по очереди ведёт модули до принятия, блокировки или паузы.
    ///
    /// - Input: generation — поколение прогона; при смене epoch цикл тихо выходит.
    /// - Output: нет; бросает ошибку отправки после перевода режима в паузу.
    /// - What: Пока фаза .running, берёт первый модуль не в статусах accepted/blocked. Если таких нет — ставит .done или .blocked по CEOCompletion. Отправляет сообщение итерации (критика + задание) в чат модуля, оценивает ответ через evaluate. Нет чата — фаза .blocked. Ошибка отправки — interrupt и rethrow.
    /// - Dependencies: ports.sendTask, evaluate(_:for:), pendingCritique(for:), CEOCompletion, save()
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
    /// - Input: `answer` — String, `module` — CEOModule
    /// - Output: нет
    /// - What: Оценивает ответ на только что отправленное сообщение.
    /// - Dependencies: `CEOModule`, `CEOEvidenceParser.parse`, `CEOCritiqueEngine.critique`, `CEOCritiqueEngine.manualDirective`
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
    /// - Input: `moduleID` — String
    /// - Output: String?
    /// - What: Критика прошлой попытки, которую надо отправить вместе с заданием.
    /// - Dependencies: нет
    private func pendingCritique(for moduleID: String) -> String? {
        guard (snapshot.attempts[moduleID] ?? 0) > 0,
              let notes = snapshot.critiques[moduleID], !notes.isEmpty else { return nil }
        return notes.joined(separator: "\n")
    }

    /// Одно сообщение итерации: первое — задание, далее — критика + задание.
    /// - Input: `module` — CEOModule, `critique` — String?
    /// - Output: String
    /// - What: Одно сообщение итерации: первое — задание, далее — критика + задание.
    /// - Dependencies: `CEOModule`
    package static func iterationMessage(_ module: CEOModule, critique: String?) -> String {
        let prompt = modulePrompt(module)
        guard let critique else { return prompt }
        return "\(critiqueHeader)\n\(critique)\n\n\(prompt)"
    }

    /// Формирует задание одному чату без подсказок решения.
    /// - Input: `module` — CEOModule
    /// - Output: String
    /// - What: Формирует задание одному чату без подсказок решения.
    /// - Dependencies: `CEOModule`, `REQ`, `AC`, `CEOSpecDecomposer.brief`, `Report`, `PASS`
    package static func modulePrompt(_ module: CEOModule) -> String {
        let requirements = module.requirements.map { "- REQ: \($0)" }.joined(separator: "\n")
        let criteria = module.acceptanceCriteria.map { "- AC: \($0)" }.joined(separator: "\n")
        return """
        \(CEOSpecDecomposer.brief(for: module))
        \(requirements)
        \(criteria)
        Report \(module.standaloneTest) verdict as PASS/FAIL and mark every AC with PASS.
        """
    }

    /// Сохраняет текущий снапшот режима CEO.
    ///
    /// - Input: нет
    /// - Output: нет
    /// - What: Вызывает порт persist, а при nil — запись в ceo-mode.json в домашнем каталоге приложения.
    /// - Dependencies: ports.persist, persistDefault(_:)
    private func save() {
        (ports.persist ?? Self.persistDefault)(snapshot)
    }

    // MARK: - Fresh answer detection

    /// Что было в чате до отправки: ответ должен быть новее.
    package struct AnswerBaseline {
        package let ids: Set<String>
        package let count: Int

        package init(ids: Set<String>, count: Int) {
            self.ids = ids
            self.count = count
        }

        package init(_ messages: [Message]) {
            self.init(ids: Set(messages.map(\.id)), count: messages.count)
        }
    }

    /// Последнее завершённое сообщение ассистента, появившееся после отправки.
    /// - Input: `messages` — [Message], `baseline` — AnswerBaseline
    /// - Output: String?
    /// - What: Последнее завершённое сообщение ассистента, появившееся после отправки.
    /// - Dependencies: `Message`, `AnswerBaseline`
    package static func freshAssistantAnswer(in messages: [Message], after baseline: AnswerBaseline) -> String? {
        guard messages.count > baseline.count,
              let last = messages.last,
              !baseline.ids.contains(last.id),
              last.role == .assistant, last.isFinished,
              !last.content.isEmpty else { return nil }
        return last.content
    }

    /// Фиксирует состояние чата, отправляет и ждёт ответ именно на это сообщение.
    /// - Input: `post` — () -> Void, `load` — () -> [Message], `timeout` — TimeInterval, `pollNanoseconds` — UInt64
    /// - Output: String
    /// - What: Фиксирует состояние чата, отправляет и ждёт ответ именно на это сообщение.
    /// - Dependencies: `Message`, `TimeInterval`, `UInt64`, `AnswerBaseline`, `AppActionError.failed`, `CEO`
    package static func awaitFreshAnswer(post: () -> Void, load: () -> [Message],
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
    /// - Input: `path` — String, `workspaces` — [Workspace]
    /// - Output: Workspace?
    /// - What: Проект задачи среди открытых в приложении (сравнение нормализованных путей).
    /// - Dependencies: `Workspace`, `ChatSession.normalizedPath`
    package static func workspace(matching path: String, in workspaces: [Workspace]) -> Workspace? {
        guard !path.isEmpty else { return nil }
        let target = ChatSession.normalizedPath(path)
        return workspaces.first { ChatSession.normalizedPath($0.path) == target }
    }

    // MARK: - Production defaults (nil = real implementation)

    /// Реализация порта generateSpec по умолчанию: просит модель составить ТЗ.
    ///
    /// - Input: task — текст задачи заказчика.
    /// - Output: String — сгенерированное ТЗ в виде модулей; бросает ошибку модели.
    /// - What: Отправляет во внутренний раннер системный промпт CEO (формат «## MOD-ID: Title», parent/children/source/test, REQ/AC) и задачу как пользовательское сообщение.
    /// - Dependencies: InternalModelRunner, DirectChatMessage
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
    /// - Input: `projectPath` — String
    /// - Output: Bool
    /// - What: Выбирает проект задачи, если он открыт; иначе чат создаётся в текущем.
    /// - Dependencies: нет
    private static func selectProjectDefault(_ projectPath: String) async -> Bool {
        guard let state = __myCoderAppState,
              let target = workspace(matching: projectPath, in: state.workspaces) else { return false }
        if state.selectedWorkspace?.id != target.id {
            state.selectWorkspace(target)
        }
        return true
    }

    /// Реализация порта openChat по умолчанию: создаёт локальный чат для модуля.
    ///
    /// - Input: title — заголовок нового чата.
    /// - Output: String — id созданного чата; бросает AppActionError.failed.
    /// - What: Берёт глобальный AppState; без него или если чат не создан — ошибка. Иначе вызывает createLocalSessionForSend.
    /// - Dependencies: __myCoderAppState, AppState.createLocalSessionForSend(title:)
    private static func openChatDefault(_ title: String) async throws -> String {
        guard let state = __myCoderAppState else {
            throw AppActionError.failed("app not ready: cannot open CEO chat")
        }
        guard let id = state.createLocalSessionForSend(title: title) else {
            throw AppActionError.failed("CEO chat was not created")
        }
        return id
    }

    /// Реализация порта sendTask по умолчанию: отправляет сообщение в чат и ждёт свежий ответ.
    ///
    /// - Input: chatID — id чата; text — текст сообщения.
    /// - Output: String — текст нового ответа ассистента; бросает ошибку по таймауту (180 с).
    /// - What: Через awaitFreshAnswer публикует .apiSendRequested с message и chatId и опрашивает БД каждые 1,5 с, пока не появится завершённый ответ ассистента.
    /// - Dependencies: NotificationCenter, DatabaseBridge.shared.loadMessages, awaitFreshAnswer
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

    /// Реализация порта applyGoal по умолчанию: создаёт цель в GoalService.
    ///
    /// - Input: goal — цель, выведенная из плана.
    /// - Output: нет; бросает ошибку GoalService.
    /// - What: Вызывает GoalService.apply(.create) с заголовком цели, домашним каталогом роутера и языком приложения (по умолчанию английский).
    /// - Dependencies: GoalService, AppActionRouter.homeDirectory, __myCoderAppState
    private static func applyGoalDefault(_ goal: CEOGoal) async throws {
        _ = try GoalService.apply(
            .create(title: goal.title),
            homeDirectory: AppActionRouter.homeDirectory,
            language: __myCoderAppState?.appLanguage ?? .english)
    }

    /// Возвращает URL файла снапшота режима CEO.
    ///
    /// - Input: нет
    /// - Output: URL — ceo-mode.json в домашнем каталоге приложения.
    /// - What: Добавляет имя файла к AppActionRouter.homeDirectory.
    /// - Dependencies: AppActionRouter.homeDirectory
    private static func snapshotURL() -> URL {
        AppActionRouter.homeDirectory.appendingPathComponent("ceo-mode.json")
    }

    /// Читает сохранённый снапшот режима CEO с диска.
    ///
    /// - Input: нет
    /// - Output: CEOModeSnapshot? — декодированный снапшот или nil при отсутствии/порче файла.
    /// - What: Читает файл по snapshotURL() и декодирует JSON.
    /// - Dependencies: snapshotURL(), JSONDecoder
    private static func loadDefaultSnapshot() -> CEOModeSnapshot? {
        guard let data = try? Data(contentsOf: snapshotURL()),
              let snapshot = try? JSONDecoder().decode(CEOModeSnapshot.self, from: data) else {
            return nil
        }
        return snapshot
    }

    /// Записывает снапшот режима CEO на диск.
    ///
    /// - Input: snapshot — снапшот для сохранения.
    /// - Output: нет — ошибки кодирования/записи молча игнорируются.
    /// - What: Кодирует в JSON, создаёт каталог при необходимости и пишет в snapshotURL().
    /// - Dependencies: snapshotURL(), FileManager, JSONEncoder
    private static func persistDefault(_ snapshot: CEOModeSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        let url = snapshotURL()
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: url)
    }
}
