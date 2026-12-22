import AppKit
import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Гейт звука завершения хода: звук играет только когда чат реально
/// закончил работу, нет активной цели, ошибки, остановки или ожидания
/// действия пользователя (запрос 2026-11-13).
@MainActor
@Suite("Логика звука завершения хода")
struct CompletionSoundLogicTests {

    @Test("Завершённый ход без препятствий играет звук")
    func playsWhenCompleted() {
        #expect(CompletionSoundLogic.decide(CompletionTurnContext(
            completed: true,
            activeGoalRunning: false,
            endedWithError: false,
            stoppedByUser: false,
            awaitingUserInput: false
        )) == .play)
    }

    @Test("Активная цель отключает звук")
    func skipsWhenGoalRunning() {
        #expect(CompletionSoundLogic.decide(CompletionTurnContext(
            completed: true,
            activeGoalRunning: true,
            endedWithError: false,
            stoppedByUser: false,
            awaitingUserInput: false
        )) == .skip)
    }

    @Test("Ошибка отключает звук")
    func skipsOnError() {
        #expect(CompletionSoundLogic.decide(CompletionTurnContext(
            completed: true,
            activeGoalRunning: false,
            endedWithError: true,
            stoppedByUser: false,
            awaitingUserInput: false
        )) == .skip)
    }

    @Test("Остановка пользователем отключает звук")
    func skipsOnStop() {
        #expect(CompletionSoundLogic.decide(CompletionTurnContext(
            completed: true,
            activeGoalRunning: false,
            endedWithError: false,
            stoppedByUser: true,
            awaitingUserInput: false
        )) == .skip)
    }

    @Test("Ожидание действия пользователя отключает звук")
    func skipsOnPendingQuestion() {
        #expect(CompletionSoundLogic.decide(CompletionTurnContext(
            completed: true,
            activeGoalRunning: false,
            endedWithError: false,
            stoppedByUser: false,
            awaitingUserInput: true
        )) == .skip)
    }

    @Test("Незавершённый ход не играет звук")
    func skipsWhenNotCompleted() {
        #expect(CompletionSoundLogic.decide(CompletionTurnContext(
            completed: false,
            activeGoalRunning: false,
            endedWithError: false,
            stoppedByUser: false,
            awaitingUserInput: false
        )) == .skip)
    }

    @Test("решение для итоговой цели учитывает активную цель в изолированном доме")
    func finalGoalDecisionRespectsOtherActiveGoals() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-final-sound-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        #expect(CompletionSoundLogic.decision(homeDirectory: home) == .play)
        try GoalStore.save([UserGoal(title: "другая цель", state: .active)], homeDirectory: home)
        #expect(CompletionSoundLogic.decision(homeDirectory: home) == .skip)
        #expect(CompletionSoundLogic.decision(homeDirectory: home, endedWithError: true) == .skip)
    }

    @Test("hasActiveGoal видит активную цель из хранилища")
    func hasActiveGoal() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-sound-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        #expect(CompletionSoundLogic.hasActiveGoal(homeDirectory: home) == false)

        let goal = UserGoal(title: "тест", state: .active)
        try GoalStore.save([goal], homeDirectory: home)
        #expect(CompletionSoundLogic.hasActiveGoal(homeDirectory: home) == true)

        let paused = UserGoal(title: "пауза", state: .paused)
        try GoalStore.save([paused], homeDirectory: home)
        #expect(CompletionSoundLogic.hasActiveGoal(homeDirectory: home) == false)
    }
}

@MainActor
@Suite("Chat sounds and goal outcomes", .serialized)
struct ChatSoundTests {
    @Test func distinctGentleSounds() {
        #expect(Set(ChatSound.allCases.map { $0.wave() }).count == 3)
        for cue in ChatSound.allCases {
            let wave = cue.wave()
            let sound = NSSound(data: wave)
            #expect(sound != nil)
            #expect((sound?.duration ?? 0) < 1)
            let pcm = wave.dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
            #expect(pcm.first == 0)
            #expect(pcm.last == 0)
            let peak = pcm.map { abs(Int($0)) }.max() ?? 0
            #expect((2000...8000).contains(peak))
        }
    }

    @Test func separateChatsDoNotMuteEachOther() {
        var count = 0
        let player = CompletionSoundPlayer(playSound: { count += 1 })
        #expect(player.playIfNeeded(sessionID: "A"))
        #expect(!player.playIfNeeded(sessionID: "A"))
        #expect(player.playIfNeeded(sessionID: "B"))
        #expect(count == 2)
    }

    @Test(arguments: [nil, "retry limit", "review unavailable"] as [String?])
    func onlyPersistedTerminalTransitionRings(reason: String?) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let goal = UserGoal(title: "check", state: .active, isFinal: true, chatID: "A")
        let other = UserGoal(title: "other", state: .active, chatID: "B")
        try GoalStore.save([goal, other], homeDirectory: home)
        #expect(!CompletionSoundLogic.canAnnounce([goal]))
        #expect(try GoalStore.settleActive(id: goal.id, reason: reason, homeDirectory: home))
        #expect(try !GoalStore.settleActive(id: goal.id, reason: nil, homeDirectory: home))
        let context = GoalContextLogic.context(chatID: "A", sessionDirectory: nil, selectedWorkspacePath: nil)
        let scoped = GoalContextLogic.visibleGoals(GoalStore.load(homeDirectory: home), context: context)
        #expect(scoped.first?.lastError == reason)
        #expect(CompletionSoundLogic.canAnnounce(scoped, terminalID: goal.id))
        #expect(!CompletionSoundLogic.canAnnounce(scoped, terminalID: other.id))
        #expect(!CompletionSoundLogic.canAnnounce(scoped + [other], terminalID: goal.id))
    }

    @Test func manualPauseRetryAndIntermediateGoalStayQuiet() {
        for state in [UserGoal.State.pending, .active, .paused, .error] {
            #expect(!CompletionSoundLogic.canAnnounce([UserGoal(title: "work", state: state)]))
        }
        #expect(CompletionSoundLogic.canAnnounce([]))
    }
}
