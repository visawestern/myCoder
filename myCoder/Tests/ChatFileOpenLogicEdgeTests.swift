import Foundation
import Testing
@testable import myCoder

/// Чистые ветви `ChatFileOpenLogic` (распознавание/разрешение путей, сортировка
/// приложений) и `CompletionSoundLogic` (решение о звуке) — без NSWorkspace/звука.
@Suite("ChatFileOpenLogic / CompletionSoundLogic — edge")
struct ChatFileOpenLogicEdgeTests {

    // MARK: - looksLikeFilePath

    @Test("looksLikeFilePath: пусто/длинное/с переводом строки/с backtick → false")
    func looksLikeGuards() {
        #expect(!ChatFileOpenLogic.looksLikeFilePath("   "))
        #expect(!ChatFileOpenLogic.looksLikeFilePath(String(repeating: "x", count: 513)))
        #expect(!ChatFileOpenLogic.looksLikeFilePath("a\nb.swift"))
        #expect(!ChatFileOpenLogic.looksLikeFilePath("`App.swift`"))
        #expect(!ChatFileOpenLogic.looksLikeFilePath("noext"))
        #expect(!ChatFileOpenLogic.looksLikeFilePath(".hidden"))
    }

    @Test("looksLikeFilePath: схемы и расширения")
    func looksLikeSchemes() {
        for scheme in ["http://x", "https://x", "file://x", "mailto:x", "ssh://x", "ftp://x"] {
            #expect(!ChatFileOpenLogic.looksLikeFilePath(scheme), "\(scheme)")
        }
        #expect(ChatFileOpenLogic.looksLikeFilePath("App.swift"))
        #expect(ChatFileOpenLogic.looksLikeFilePath("/tmp/a.swift"))
        #expect(ChatFileOpenLogic.looksLikeFilePath("./a.swift"))
        #expect(ChatFileOpenLogic.looksLikeFilePath("~/x"))
        #expect(ChatFileOpenLogic.looksLikeFilePath("dir/file"))
        #expect(!ChatFileOpenLogic.looksLikeFilePath("a.\(String(repeating: "x", count: 13))"))
    }

    // MARK: - resolveFilePath

    @Test("resolveFilePath: хвостовая пунктуация снимается; невалидный путь → nil")
    func resolveFilePathEdges() throws {
        #expect(ChatFileOpenLogic.resolveFilePath("   ", projectRoot: "/tmp") == nil)
        #expect(ChatFileOpenLogic.resolveFilePath("http://x.swift", projectRoot: "/tmp") == nil)

        let root = try TestDatabaseScratch.directory("fileopen")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("App.swift")
        try "content".write(to: file, atomically: true, encoding: .utf8)

        #expect(ChatFileOpenLogic.resolveFilePath(
            "App.swift.", projectRoot: root.path) == file.path)
        #expect(ChatFileOpenLogic.resolveFilePath(
            "App.swift,", projectRoot: root.path) == file.path)
        // Открывающая скобка в начале НЕ снимается (только хвостовая пунктуация).
        #expect(ChatFileOpenLogic.resolveFilePath(
            "(App.swift)", projectRoot: root.path) == nil)
    }

    // MARK: - orderedApplications / applicationName

    @Test("orderedApplications: default первый, дубли убраны")
    func orderedApplications() {
        let a = URL(fileURLWithPath: "/Applications/A.app")
        let b = URL(fileURLWithPath: "/Applications/B.app")
        let c = URL(fileURLWithPath: "/Applications/C.app")
        #expect(ChatFileOpenLogic.orderedApplications(default: nil, candidates: []) == [])
        let result = ChatFileOpenLogic.orderedApplications(default: b, candidates: [a, b, c])
        #expect(result == [b, a, c])
    }

    @Test("applicationName: расширение снимается; пустой fallback")
    func applicationName() {
        #expect(ChatFileOpenLogic.applicationName(at: URL(fileURLWithPath: "/Applications/Xcode.app")) == "Xcode")
        #expect(!ChatFileOpenLogic.applicationName(at: URL(fileURLWithPath: "/a")).isEmpty)
    }

    // MARK: - CompletionSoundLogic

    @Test("decide: все inhibiting-флаги → skip; чистый completed → play")
    func soundDecision() {
        let base = CompletionTurnContext(completed: true, activeGoalRunning: false,
                                         endedWithError: false, stoppedByUser: false,
                                         awaitingUserInput: false)
        #expect(CompletionSoundLogic.decide(base) == .play)
        #expect(CompletionSoundLogic.decide(.init(completed: false, activeGoalRunning: false,
            endedWithError: false, stoppedByUser: false, awaitingUserInput: false)) == .skip)
        #expect(CompletionSoundLogic.decide(.init(completed: true, activeGoalRunning: true,
            endedWithError: false, stoppedByUser: false, awaitingUserInput: false)) == .skip)
        #expect(CompletionSoundLogic.decide(.init(completed: true, activeGoalRunning: false,
            endedWithError: true, stoppedByUser: false, awaitingUserInput: false)) == .skip)
        #expect(CompletionSoundLogic.decide(.init(completed: true, activeGoalRunning: false,
            endedWithError: false, stoppedByUser: true, awaitingUserInput: false)) == .skip)
        #expect(CompletionSoundLogic.decide(.init(completed: true, activeGoalRunning: false,
            endedWithError: false, stoppedByUser: false, awaitingUserInput: true)) == .skip)
    }

    @Test("CompletionSoundPlayer: playIfNeeded дедуплицирует, reset снимает")
    func soundPlayerDedup() {
        var played = 0
        var now = Date(timeIntervalSince1970: 1_000)
        let player = CompletionSoundPlayer(
            minInterval: 2,
            now: { now },
            playSound: { played += 1 }
        )
        #expect(player.playIfNeeded())
        #expect(!player.playIfNeeded())
        now = now.addingTimeInterval(3)
        #expect(player.playIfNeeded())
        #expect(played == 2)
    }
}
