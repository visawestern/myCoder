import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderUI

@MainActor
fileprivate final class RecordedContextFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Observable
fileprivate final class RecordedContextSummaryFixture {
    let first: ContextAssemblyReport
    let second: ContextAssemblyReport
    let spoilers = ChatSpoilerStore()
    var revision = 0
    var heights: [String: CGFloat] = [:]

    init(first: ContextAssemblyReport, second: ContextAssemblyReport) {
        self.first = first
        self.second = second
        spoilers.setExpanded(true, spoilerID: "recorded-a")
        spoilers.setExpanded(false, spoilerID: "recorded-b")
    }

    func swap() {
        spoilers.setExpanded(false, spoilerID: "recorded-a")
        spoilers.setExpanded(true, spoilerID: "recorded-b")
        revision += 1
    }
}

@MainActor
fileprivate struct RecordedContextSummaryFixtureView: SwiftUI.View {
    let fixture: RecordedContextSummaryFixture

    var body: some SwiftUI.View {
        let revision = fixture.revision
        VStack(alignment: .leading, spacing: 8) {
            measured(fixture.first, id: "recorded-a", revision: revision)
            measured(fixture.second, id: "recorded-b", revision: revision)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.interfaceFontScale, 1)
        .environment(\.layoutDirection, .leftToRight)
    }

    private func measured(_ report: ContextAssemblyReport, id: String, revision: Int) -> some SwiftUI.View {
        ContextAssemblySpoilerView(report: report, spoilerID: id, spoilers: fixture.spoilers)
            .id("\(revision)-\(id)")
            .frame(width: 440, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                fixture.heights["\(revision)-\(id)"] = size.height
            }
    }
}

@MainActor
@Suite("Mounted recorded context assembly summary", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                      && ProcessInfo.processInfo.environment["MYCODER_QA_RECORDED_CONTEXT"] == "1"))
struct NativeContextAssemblyRecordedSummaryTests {
    @Test("Actual status badge excludes misleading success for running, skipped and empty reports")
    func statusBadge() {
        let cases: [([ContextAssemblyReport.Status], String, String)] = [
            ([], "No recorded stages", "questionmark.circle"),
            ([.running], "Unfinished recorded stages", "clock"),
            ([.done, .skipped], "Skipped stages recorded", "minus.circle"),
            ([.warning, .running], "Recorded issues", "exclamationmark.triangle.fill"),
            ([.failed], "Recorded issues", "exclamationmark.triangle.fill"),
            ([.done], "All recorded stages done", "checkmark.circle.fill")
        ]
        for (statuses, label, symbol) in cases {
            let summary = ContextAssemblyRecordedSummary(report: report(statuses, duration: nil))
            let badge = ContextAssemblyRecordedStatusBadge(summary: summary, language: .english)
            #expect(badge.label == label && badge.symbolName == symbol)
        }
    }

    @Test("Mounted saved report disclosures remain independent and preserve the original reports")
    func mountedReports() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let first = report([.done, .skipped], duration: 0)
        let second = report([.running, .failed], duration: nil)
        let encoded = try JSONEncoder().encode([first, second])
        let saved = try JSONDecoder().decode([ContextAssemblyReport].self, from: encoded)
        let fixture = RecordedContextSummaryFixture(first: saved[0], second: saved[1])
        let frame = NSRect(x: -20_000, y: -20_000, width: 480, height: 720)
        let host = NSHostingView(rootView: RecordedContextSummaryFixtureView(fixture: fixture))
        host.frame = NSRect(origin: .zero, size: frame.size)
        let window = RecordedContextFixtureWindow(contentRect: frame, styleMask: [.borderless],
                                                   backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }

        let initial = try await measure(fixture, host: host, window: window)
        fixture.swap()
        let swapped = try await measure(fixture, host: host, window: window)
        #expect(initial.0 > swapped.0 + 20 && swapped.1 > initial.1 + 20)
        #expect(fixture.spoilers.values == ["recorded-a": false, "recorded-b": true])
        #expect(fixture.first == first && fixture.second == second)
        #expect(ContextAssemblyRecordedSummary(report: fixture.first).state == .recordedSkips)
        #expect(ContextAssemblyRecordedSummary(report: fixture.second).state == .recordedIssues)
    }

    private func report(_ statuses: [ContextAssemblyReport.Status], duration: Int?) -> ContextAssemblyReport {
        .init(entries: statuses.map { status in
            .init(key: "fixture", title: "Synthetic saved stage", request: "Recorded request",
                processing: "Recorded processing", result: "Recorded result", status: status,
                durationMilliseconds: 42)
        }, summary: "Synthetic report", durationMilliseconds: duration)
    }

    private func measure(_ fixture: RecordedContextSummaryFixture, host: NSView,
                         window: NSWindow) async throws -> (CGFloat, CGFloat) {
        let revision = fixture.revision
        let deadline = ContinuousClock.now + .seconds(4)
        var stable = 0
        var previous: (CGFloat, CGFloat)?
        repeat {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if let a = fixture.heights["\(revision)-recorded-a"],
               let b = fixture.heights["\(revision)-recorded-b"], a > 4, b > 4 {
                stable = previous.map { abs(a - $0.0) <= 1 && abs(b - $0.1) <= 1 } == true ? stable + 1 : 1
                previous = (a, b)
                if stable >= 3 { return (a, b) }
            }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        throw GeometryError.unstable
    }

    private enum GeometryError: Error { case unstable }
}
