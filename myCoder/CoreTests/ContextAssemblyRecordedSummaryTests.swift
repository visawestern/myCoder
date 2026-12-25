import Foundation
import Testing
@testable import MyCoderCore

@Suite("Recorded context assembly summary provenance")
struct ContextAssemblyRecordedSummaryTests {
    @Test("An actual stored report round-trip keeps all five status counts and its overall duration")
    func persistedReport() throws {
        let original = report([.done, .running, .warning, .failed, .skipped, .done], duration: 0)
        let encoded = try JSONEncoder().encode(original)
        let saved = try JSONDecoder().decode(ContextAssemblyReport.self, from: encoded)
        let summary = ContextAssemblyRecordedSummary(report: saved)
        #expect(saved == original)
        #expect(summary.total == 6 && summary.done == 2 && summary.running == 1)
        #expect(summary.warning == 1 && summary.failed == 1 && summary.skipped == 1)
        #expect(summary.state == .recordedIssues && summary.durationMilliseconds == 0)
        #expect(summary.countsLabel(language: .english) == "Done: 2 · Running: 1 · Warnings: 1 · Failed: 1 · Skipped: 1")
        #expect(summary.durationLabel(language: .english) == "Recorded duration (ms): 0")
        #expect(summary.statusLabel(language: .english) == "Recorded issues")
        let displayed = summary.countsLabel(language: .english) + summary.statusLabel(language: .english)
            + summary.durationLabel(language: .english) + ContextAssemblyRecordedSummary.sourceNotice(language: .english)
        #expect(!displayed.contains("SYNTHETIC_BODY"))
    }

    @Test("Empty, unfinished, skipped, warning and failed reports are not all recorded done")
    func honestStates() {
        let cases: [([ContextAssemblyReport.Status], ContextAssemblyRecordedSummary.State)] = [
            ([], .noRecordedStages), ([.running], .unfinished), ([.done, .running], .unfinished),
            ([.skipped], .recordedSkips), ([.done, .skipped], .recordedSkips),
            ([.warning, .running], .recordedIssues), ([.failed, .done], .recordedIssues),
            ([.done], .allRecordedDone), ([.done, .done], .allRecordedDone)
        ]
        for (statuses, state) in cases {
            let summary = ContextAssemblyRecordedSummary(report: report(statuses, duration: nil))
            #expect(summary.state == state)
            #expect(summary.durationMilliseconds == nil)
        }
    }

    @Test("Unknown and negative recorded duration never become a guessed value; all locales retain labels")
    func absentDurationAndLocalization() {
        for raw in [nil, -1] as [Int?] {
            let summary = ContextAssemblyRecordedSummary(report: report([.done], duration: raw))
            #expect(summary.durationMilliseconds == nil)
            #expect(summary.durationLabel(language: .english) == "Duration not recorded")
            #expect(summary.durationLabel(language: .russian) == "Длительность не указана")
        }
        let summary = ContextAssemblyRecordedSummary(report: report([.done], duration: 25))
        #expect(summary.durationMilliseconds == 25)
        #expect(summary.durationLabel(language: .english) == "Recorded duration (ms): 25")
        #expect(summary.statusLabel(language: .russian) == "Все записанные этапы завершены")
        for language in AppLanguage.allCases {
            #expect(!summary.statusLabel(language: language).isEmpty)
            #expect(!summary.durationLabel(language: language).isEmpty)
            #expect(!ContextAssemblyRecordedSummary.sourceNotice(language: language).isEmpty)
            #expect(summary.countsLabel(language: language).contains("1"))
        }
        #expect(ContextAssemblyRecordedSummary.sourceNotice(language: .english)
            == "Recorded assembly stages only. Not independent verification, proof of a model call, or proof of task execution.")
    }

    private func report(_ statuses: [ContextAssemblyReport.Status], duration: Int?) -> ContextAssemblyReport {
        .init(entries: statuses.enumerated().map { index, status in
            .init(id: "fixture-\(index)", key: "fixture", title: "Synthetic stage",
                request: "SYNTHETIC_BODY request", processing: "SYNTHETIC_BODY processing",
                result: "SYNTHETIC_BODY result", status: status, durationMilliseconds: 999)
        }, summary: "SYNTHETIC_BODY summary", durationMilliseconds: duration)
    }
}
