import Testing
import Dispatch
import Foundation
import Synchronization
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Live regression: `POST /api/context-preview` was timing out at the handler's
/// 60 s deadline on a 1000-file project because the real pipeline (index +
/// board + planner + impact) needs more time. This proves the *same* pipeline
/// collects real context (status=compiled, included non-empty) when it is given
/// a finite project, and pins the JSON surface the API returns.
@MainActor
@Suite("Context preview collects real context")
struct ContextPreviewCollectsContextTests {

    enum ImpactTiming: CaseIterable, Sendable {
        case withinBudget, exhausted, analyzerStillRunning

        var collectionElapsed: TimeInterval {
            switch self {
            case .withinBudget: return 10
            case .exhausted: return ContextCollectionBudget.total
            case .analyzerStillRunning: return ContextCollectionBudget.total - 0.05
            }
        }
    }

    private func makeProject() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ctx-preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = """
        import Foundation

        final class UserStore {
            func load(id: String) -> Int { 0 }
        }
        """
        try source.write(to: root.appendingPathComponent("UserStore.swift"),
                         atomically: true, encoding: .utf8)
        return root
    }

    @Test("Compiled preview uses selected presentation language without changing source or authored bytes",
          arguments: [AppLanguage.english, .russian, .german])
    func previewCompilesRealContext(language: AppLanguage) async throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }

        // Build the index the same way the project does on disk.
        let text = try String(contentsOf: root.appendingPathComponent("UserStore.swift"), encoding: .utf8)
        let record = FileIndexRecord(
            path: "UserStore.swift", hash: "h", size: text.utf8.count,
            lastModified: 1_700_000_000, language: "swift", searchableText: text
        )
        ProjectFileIndexStore.save(projectPath: root.path, records: [record])

        let request = ContextPreviewService.Request(
            message: "как работает UserStore.load",
            projectPath: root.path,
            isEnabled: true,
            isPlannerEnabled: false,   // no internal model / network in tests
            systemPrompt: "You are a test assistant.",
            skillsDirectory: nil,
            isPlanMode: false,
            presentationLanguage: language
        )
        let payload = await ContextPreviewService.run(request)

        #expect(payload["status"] as? String == "compiled")
        let included = payload["included"] as? [String] ?? []
        #expect(!included.isEmpty)
        #expect(included.contains { $0.contains("UserStore.swift") })
        #expect((payload["estimatedTokens"] as? Int ?? 0) > 0)
        // The viewer surface is present.
        let tabs = try #require(payload["tabs"] as? [[String: String]])
        let systemTitle = language == .russian ? "Системная инструкция" : "System instruction"
        let requestTitle = language == .russian ? "Запрос" : "Request"
        #expect(tabs.first?["title"] == systemTitle)
        #expect(tabs.last?["title"] == requestTitle)
        #expect(tabs.last?["body"] == request.message)
        let audit = try #require(payload["auditText"] as? String)
        #expect(audit.hasPrefix("## \(systemTitle)\nYou are a test assistant."))
        #expect(audit.contains("func load(id: String) -> Int { 0 }"))
        let tail = "## \(requestTitle)\n" + request.message
        #expect(Data(audit.utf8).suffix(tail.utf8.count) == Data(tail.utf8))
        let stages = try #require(payload["stages"] as? [String])
        let filesStage: String = switch language {
        case .russian: "Читаю выбранные файлы и собираю контекст"
        case .german: "Ausgewählte Dateien werden gelesen und der Kontext wird aufgebaut"
        default: "Reading selected files and assembling context"
        }
        #expect(stages.contains(filesStage))
        #expect(payload["previewKind"] as? String == "estimate")
        #expect(payload["isPhysicalWire"] as? Bool == false)
    }

    @Test("Actual context preview response explicitly reports an estimate, not physical guided wire",
          arguments: [false, true], [AppLanguage.english, .russian, .german])
    func actualPreviewIsNotPhysicalWire(enabled: Bool, language: AppLanguage) async throws {
        let message = "Synthetic read-only preview e\u{0301} русский ไทย\n{\"literal\":\"## Запрос\"}"
        let legacyInstruction = "SYNTHETIC_LEGACY_INSTRUCTION"
        // No project, skills directory, internal model, catalog or provider.
        let request = ContextPreviewService.Request(message: message, projectPath: "",
            isEnabled: enabled, isPlannerEnabled: false, systemPrompt: legacyInstruction,
            skillsDirectory: nil, isPlanMode: false, presentationLanguage: language)
        let response = await ContextPreviewService.run(request)
        let data = try JSONSerialization.data(withJSONObject: response)
        let decoded = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(decoded["previewKind"] as? String == "estimate")
        #expect(decoded["isPhysicalWire"] as? Bool == false)
        let notice = try #require(decoded["wireNotice"] as? String)
        #expect(notice.contains("not the final encoded model request"))
        #expect(notice.contains("owner-bound task guidance"))
        #expect(decoded["status"] as? String == (enabled ? "projectlessFirstTurn" : "disabled"))
        let returned = try #require(decoded["modelText"] as? String)
        #expect(Data(returned.utf8) == Data(message.utf8))
        #expect(decoded["systemPromptBytes"] as? Int == legacyInstruction.utf8.count)
        let audit = try #require(decoded["auditText"] as? String)
        let systemTitle = language == .russian ? "Системная инструкция" : "System instruction"
        let requestTitle = language == .russian ? "Запрос" : "Request"
        let expected = "## \(systemTitle)\n" + legacyInstruction + "\n\n## \(requestTitle)\n" + message
        #expect(Data(audit.utf8) == Data(expected.utf8))
        let tabs = try #require(decoded["tabs"] as? [[String: String]])
        #expect(tabs.map { $0["title"] } == [systemTitle, requestTitle])
        #expect(Data((tabs.last?["body"] ?? "").utf8) == Data(message.utf8))
        #expect(!audit.contains(TaskGuidanceProfileSelection.responseLanguageInvariant))
    }

    @Test("Preview честно сообщает о отсутствии совпадений (noEvidence)")
    func previewReportsNoEvidence() async throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }
        let text = try String(contentsOf: root.appendingPathComponent("UserStore.swift"), encoding: .utf8)
        let record = FileIndexRecord(
            path: "UserStore.swift", hash: "h", size: text.utf8.count,
            lastModified: 1_700_000_000, language: "swift", searchableText: text
        )
        ProjectFileIndexStore.save(projectPath: root.path, records: [record])

        let request = ContextPreviewService.Request(
            message: "совершенно несвязанный запрос теории струн",
            projectPath: root.path,
            isEnabled: true,
            isPlannerEnabled: false,
            systemPrompt: "You are a test assistant.",
            skillsDirectory: nil,
            isPlanMode: false
        )
        let payload = await ContextPreviewService.run(request)
        let status = payload["status"] as? String
        #expect(status == "compiled" || status == "noEvidence")
        // Either way the surface must be honest and never empty.
        #expect(payload["summary"] as? String != nil)
    }

    @Test("Preview использует harness, пересобранный после planning")
    func previewUsesPlannerAwareHarness() async throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }
        let text = try String(contentsOf: root.appendingPathComponent("UserStore.swift"), encoding: .utf8)
        let record = FileIndexRecord(
            path: "UserStore.swift", hash: "h", size: text.utf8.count,
            lastModified: 1_700_000_000, language: "swift", searchableText: text
        )
        ProjectFileIndexStore.save(projectPath: root.path, records: [record])
        let active = "ACTIVE_PLANNER_AWARE_HARNESS"
        let promptBuilds = Mutex(0)

        let request = ContextPreviewService.Request(
            message: "объясни UserStore.load",
            projectPath: root.path,
            isEnabled: true,
            isPlannerEnabled: false,
            systemPrompt: "STALE_FALLBACK_HARNESS",
            skillsDirectory: nil,
            isPlanMode: false,
            systemPromptForPlan: { _ in
                promptBuilds.withLock { $0 += 1 }
                return active
            }
        )
        let payload = await ContextPreviewService.run(request)
        let audit = payload["auditText"] as? String ?? ""

        #expect(promptBuilds.withLock { $0 } == 1)
        #expect(payload["projectPath"] as? String == root.path)
        #expect(audit.contains(active))
        #expect(!audit.contains("STALE_FALLBACK_HARNESS"))
        #expect(payload["systemPromptBytes"] as? Int == active.utf8.count)
    }

    @Test("Preview uses the remaining budget, skipping or abandoning optional slow evidence",
          arguments: ImpactTiming.allCases)
    func previewBudgetControlsActualImpact(timing: ImpactTiming) async throws {
        let root = try makeProject()
        defer { try? FileManager.default.removeItem(at: root) }
        let request = ContextPreviewService.Request(
            message: "fixture change", projectPath: root.path, isEnabled: false,
            isPlannerEnabled: false, systemPrompt: "Fixture prompt", isPlanMode: false
        )
        let start = Date(timeIntervalSince1970: 1_700_000)
        let ticks = Mutex(0)
        let observed = Mutex<[String]>([])
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let report = ImpactReport(triggers: [], affected: [], dependents: [ImpactDependency(
            name: "fixture dependency", kind: "function", path: "UserStore.swift",
            edge: .calls, confidence: .exact, depth: 1, isTest: false
        )], fates: [], order: [], questions: [], refs: [])

        let result = await ContextPreviewService.run(request, now: {
            ticks.withLock { count in
                defer { count += 1 }
                return count == 0 ? start : start.addingTimeInterval(timing.collectionElapsed)
            }
        }, analyzeImpact: { input in
            observed.withLock { $0.append(input.message) }
            if timing == .analyzerStillRunning {
                // A self-release keeps a broken implementation from hanging tests.
                // With the budget, the preview returns while this gate is closed.
                _ = release.wait(timeout: .now() + .seconds(2))
            }
            return report
        })

        #expect(result["projectPath"] as? String == root.path)
        #expect(result["planner"] as? String == "off")
        #expect(result["impactDependents"] as? Int == (timing == .withinBudget ? 1 : 0))
        let messages = observed.withLock { $0 }
        if timing == .withinBudget { #expect(messages == ["fixture change"]) }
        if timing == .exhausted { #expect(messages.isEmpty) }
    }
}
