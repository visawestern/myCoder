import AppKit
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

/// Read-only mounting of two synthetic verdict messages. The card can expose
/// reported gaps and a reported reason, but its model has no independent
/// reviewer identity, per-requirement evidence source or observed result.
@MainActor
@Suite("Mounted reported goal verdicts", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_GOAL_VERDICT"] == "1"))
struct NativeGoalVerdictCardTests {
    private let firstGap = "Fixture requirement A: requested sample missing"
    private let secondGap = "Fixture requirement B: source not supplied"
    private let incompleteReason = "Fixture reason: no supporting record supplied"
    private let completeReason = "Fixture claim: all requested work is done"
    private let positiveControl = "QA verdict positive control"

    @MainActor
    private final class Recorder {
        var pressed = false
    }

    @Test("Reported success and gaps disclose only their own claims, never verified acceptance")
    func distinctReportedCards() async throws {
        try NativeMountedQATestHost.requireIsolated()

        let complete = try #require(GoalVerdictPresentationLogic.presentation(
            in: #"{"complete":true,"notDone":[],"reason":"Fixture claim: all requested work is done"}"#))
        let incomplete = try #require(GoalVerdictPresentationLogic.presentation(
            in: #"{"complete":false,"notDone":["Fixture requirement A: requested sample missing","Fixture requirement B: source not supplied"],"reason":"Fixture reason: no supporting record supplied"}"#))
        try #require(complete.reason == completeReason)
        try #require(incomplete.notDone == [firstGap, secondGap])
        try #require(incomplete.reason == incompleteReason)
        let recorder = Recorder()
        let mounted = Mount(VStack(alignment: .leading, spacing: 12) {
            Button(positiveControl) { recorder.pressed = true }
            GoalVerdictCard(presentation: complete)
            GoalVerdictCard(presentation: incomplete)
            Spacer(minLength: 0)
        }.padding(14))

        defer { mounted.close() }

        // Use exact localized labels from the known copy contract. Do not
        // infer provenance from whether the report claims complete or not.
        let language = LocalizationRuntime.currentLanguage
        let notice = AppLocalization.string(.locGoalVerdictIndependenceUnestablished, language: language)
        let completeLabel = AppLocalization.string(.locGoalVerdictReportedComplete, language: language)
            + ". " + notice
        let incompleteLabel = AppLocalization.string(.locGoalVerdictReportedIncomplete, language: language)
            + ". " + notice

        let control = try await button(positiveControl, in: mounted)
        try #require(control.accessibilityPerformPress(), "Host must expose and invoke the real control")
        _ = try await wait("Positive control did not execute", in: mounted) { recorder.pressed ? true : nil }

        let firstCard = try await button(completeLabel, in: mounted)
        let secondCard = try await button(incompleteLabel, in: mounted)
        try #require(ObjectIdentifier(firstCard) != ObjectIdentifier(secondCard))
        #expect(firstCard.accessibilityLabel()?.contains(notice) == true)
        #expect(secondCard.accessibilityLabel()?.contains(notice) == true)
        #expect(visibleText(firstGap, in: mounted.host) == nil)
        #expect(visibleText(secondGap, in: mounted.host) == nil)
        #expect(visibleText(incompleteReason, in: mounted.host) == nil)
        #expect(visibleText(completeReason, in: mounted.host) == nil)

        // Activate the actual card Button, not the underlying State or a
        // test-only disclosure path.
        try #require(secondCard.accessibilityPerformPress())
        let gapsTitle = AppLocalization.string(.locGoalVerdictReportedGaps, language: language)
        let reasonTitle = AppLocalization.string(.locGoalVerdictReportedReason, language: language)
        let gaps = try await wait("Two distinct reported requirements are not accessible", in: mounted) {
            guard let first = visibleText(firstGap, in: mounted.host),
                  let second = visibleText(secondGap, in: mounted.host),
                  visibleText(gapsTitle, in: mounted.host) != nil,
                  visibleText(reasonTitle, in: mounted.host) != nil,
                  visibleText(incompleteReason, in: mounted.host) != nil else { return nil as [any NSAccessibilityProtocol]? }
            return [first, second]
        }
        #expect(ObjectIdentifier(gaps[0]) != ObjectIdentifier(gaps[1]))
        #expect(gaps[0].accessibilityFrame() != gaps[1].accessibilityFrame())
        #expect(visibleText(completeReason, in: mounted.host) == nil)

        let collapse = try await button(incompleteLabel, in: mounted)
        try #require(collapse.accessibilityPerformPress())
        _ = try await wait("Collapsed report still exposes the reported rows", in: mounted) {
            visibleText(firstGap, in: mounted.host) == nil
                && visibleText(secondGap, in: mounted.host) == nil
                && visibleText(incompleteReason, in: mounted.host) == nil ? true : nil
        }

        let openComplete = try await button(completeLabel, in: mounted)
        try #require(openComplete.accessibilityPerformPress())
        _ = try await wait("Reported success reason was not revealed", in: mounted) {
            guard visibleText(reasonTitle, in: mounted.host) != nil else { return nil as (any NSAccessibilityProtocol)? }
            return visibleText(completeReason, in: mounted.host)
        }
        #expect(visibleText(firstGap, in: mounted.host) == nil)
        #expect(visibleText(secondGap, in: mounted.host) == nil)
        #expect(visibleText(incompleteReason, in: mounted.host) == nil)
        #expect(visibleText(reasonTitle, in: mounted.host) != nil)
        let expandedComplete = try await button(completeLabel, in: mounted)
        #expect(expandedComplete.accessibilityLabel()?.contains(notice) == true)
        _ = try await button(incompleteLabel, in: mounted)
    }

    private func button(_ label: String, in mounted: Mount) async throws -> any NSAccessibilityProtocol {
        try await wait("No visible report button labelled \(label)", in: mounted) {
            nodes(in: mounted.host).first {
                $0.accessibilityRole() == .button && $0.accessibilityLabel() == label
                    && visibleFrame($0)
            }
        }
    }

    private func visibleText(_ text: String, in root: NSView) -> (any NSAccessibilityProtocol)? {
        nodes(in: root).first { element in
            guard element.accessibilityRole() == .staticText, visibleFrame(element) else { return false }
            let value = element.accessibilityValue()
            return element.accessibilityLabel() == text || (value as? String) == text
                || (value as? NSAttributedString)?.string == text
        }
    }

    private func visibleFrame(_ element: any NSAccessibilityProtocol) -> Bool {
        let frame = element.accessibilityFrame()
        return frame.width > 1 && frame.height > 1 && !frame.isInfinite
    }

    private func nodes(in root: NSView) -> [any NSAccessibilityProtocol] {
        var pending: [Any] = [root]
        var visited: Set<ObjectIdentifier> = []
        var result: [any NSAccessibilityProtocol] = []
        while let item = pending.popLast(), result.count < 500 {
            guard let node = item as? any NSAccessibilityProtocol,
                  visited.insert(ObjectIdentifier(node)).inserted else { continue }
            result.append(node)
            pending.append(contentsOf: node.accessibilityChildren() ?? [])
            if let view = item as? NSView { pending.append(contentsOf: view.subviews) }
        }
        return result
    }

    private func wait<T>(_ description: String, in mounted: Mount, _ sample: () -> T?) async throws -> T {
        let deadline = ContinuousClock.now + .seconds(2)
        repeat {
            mounted.host.layoutSubtreeIfNeeded()
            mounted.window.displayIfNeeded()
            if let value = sample() { return value }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        return try #require(sample(), Comment(rawValue: description))
    }

    @MainActor
    private final class Mount {
        let host: NSView
        let window: NSWindow

        init<V: View>(_ root: V) {
            _ = NSApplication.shared
            let frame = NSRect(x: -20_000, y: -20_000, width: 480, height: 540)
            host = NSHostingView(rootView: root)
            window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            window.orderBack(nil)
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}
