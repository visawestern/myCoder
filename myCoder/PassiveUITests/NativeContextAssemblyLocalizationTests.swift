#if DEBUG
import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

@MainActor
private final class ContextLocaleFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class ContextAssemblyLocaleRenderedLabels {
    struct Sample {
        let caption: String
        let size: CGSize
    }

    private(set) var values: [ContextAssemblyLabelSlot: Sample] = [:]

    func record(_ slot: ContextAssemblyLabelSlot, _ caption: String, _ size: CGSize) {
        values[slot] = Sample(caption: caption, size: size)
    }
}

/// Each assertion observes the actual mounted Text's caption and positive
/// allocated layout size. No native accessibility API, duplicate text or
/// system permissions are involved in this offscreen fixture.
@MainActor
@Suite("Mounted context assembly window-local language", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeContextAssemblyLocalizationTests {
    @Test("Live progress and saved journal use the window locale without changing multilingual data",
          arguments: [AppLanguage.english, .russian, .german])
    func actualWindowLocale(language: AppLanguage) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let originalKey = NSApp.keyWindow
        let originalLocale = LocalizationRuntime.currentLanguage
        let human = #"ไทย русский user_é {"literal":"Чтение файлов"}"#
        let result = #"let fixture = "ไทย_RESULT_é"; // русский"#
        let suffix = "/synthetic/ไทย_Читаю индекс проекта_e\u{0301}"
        let current = ContextStageLogLogic.line(for: .index)
        let recordedProcessing = ContextStageLogLogic.line(for: .files, detail: suffix)
        let unknown = "Diagnostic: Читаю индекс проекта · ไทย e\u{0301}"
        let opaqueTitle = "Скиллы"
        let opaqueProcessing = "Внутренняя модель выбирает файлы и символы"
        var log = ContextAssemblyLogLogic.begin(message: human, projectRoot: "")
        log = ContextAssemblyLogLogic.start(key: ContextAssemblyLogLogic.filesKey,
            title: ContextAssemblyLogLogic.title(for: .files), request: human, processing: recordedProcessing, in: log)
        log = ContextAssemblyLogLogic.finish(key: ContextAssemblyLogLogic.filesKey, result: result, in: log)
        log = ContextAssemblyLogLogic.start(key: "opaque-fixture", title: opaqueTitle,
            request: unknown, processing: opaqueProcessing, in: log)
        let original = ContextAssemblyLogLogic.report(from: log)
        let encoded = try JSONEncoder().encode(original)
        let saved = try JSONDecoder().decode(ContextAssemblyReport.self, from: encoded)
        let rows = ContextAssemblyLogLogic.displayEntries(from: saved)
        let entry = try #require(rows.first { $0.key == ContextAssemblyLogLogic.filesKey })
        let opaque = try #require(rows.first { $0.key == "opaque-fixture" })

        let frame = NSRect(x: -20_000, y: -20_000, width: 760, height: 620)
        try #require(!NSScreen.screens.isEmpty && NSScreen.screens.allSatisfy { !$0.frame.intersects(frame) })
        let rendered = ContextAssemblyLocaleRenderedLabels()
        let probe = ContextAssemblyLabelRenderProbe(observe: { slot, caption, size in
            rendered.record(slot, caption, size)
        })
        let mounted = NSHostingView(rootView: VStack(alignment: .leading, spacing: 10) {
            ContextAssemblyStatusPanel(log: log, isCompiling: true, currentStage: current)
            ContextAssemblyEntryRow(entry: entry, isExpanded: true) {}
            ContextAssemblyEntryRow(entry: opaque, isExpanded: true) {}
            Spacer(minLength: 0)
        }
        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
        .environment(\.contextInterfaceLanguage, language)
        .environment(\.contextAssemblyLabelRenderProbe, probe)
        .environment(\.interfaceFontScale, 1))
        mounted.frame = NSRect(origin: .zero, size: frame.size)
        let window = ContextLocaleFixtureWindow(contentRect: frame, styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.contentView = mounted
        window.setFrameOrigin(frame.origin)
        // Refuse before ordering if WindowServer adjusted the requested frame.
        try #require(NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }

        let expected: (stage: String, title: String, processing: String) = switch language {
        case .russian: ("Читаю индекс проекта", "Чтение файлов", "Читаю выбранные файлы и собираю контекст")
        case .german: ("Projektindex wird gelesen", "Dateien lesen", "Ausgewählte Dateien werden gelesen und der Kontext wird aufgebaut")
        default: ("Reading project index", "Reading files", "Reading selected files and assembling context")
        }
        // The real label views expose the caption that was allocated layout
        // geometry for their own slot; unrelated JSON/path text cannot satisfy
        // an assertion on the header or either stage title.
        let expectedTexts: [ContextAssemblyLabelSlot: String] = [
            .currentStage: expected.stage,
            .entryTitle(entry.id): expected.title,
            .entryRequest(entry.id): human,
            .entryProcessing(entry.id): expected.processing + " · " + suffix,
            .entryResult(entry.id): result,
            .entryTitle(opaque.id): opaqueTitle,
            .entryRequest(opaque.id): unknown,
            .entryProcessing(opaque.id): opaqueProcessing,
            .entryResult(opaque.id): "—"
        ]
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            mounted.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if expectedTexts.keys.allSatisfy({ rendered.values[$0] != nil }) { break }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline
        for (slot, caption) in expectedTexts {
            let sample = try #require(rendered.values[slot], "Actual label did not acquire geometry: \(slot)")
            #expect(sample.size.width > 1 && sample.size.height > 1
                && sample.size.width.isFinite && sample.size.height.isFinite)
            #expect(Data(sample.caption.utf8) == Data(caption.utf8),
                    "Wrong rendered caption for \(slot)")
        }
        #expect(NSApp.keyWindow === originalKey && !window.isKeyWindow && !window.canBecomeKey)
        #expect(NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })
        #expect(LocalizationRuntime.currentLanguage == originalLocale)

        // UI projection is not an edit. Exact persisted content and opaque
        // diagnostic bytes survive the separate localized views and decoding.
        let after = ContextAssemblyLogLogic.report(from: log)
        #expect(after == original && saved == original)
        #expect(Data(entry.request.utf8) == Data(human.utf8))
        #expect(Data(entry.result.utf8) == Data(result.utf8))
        #expect(Data(entry.processing.utf8) == Data(recordedProcessing.utf8))
        #expect(Data(opaque.request.utf8) == Data(unknown.utf8))
        #expect(Data(opaque.title.utf8) == Data(opaqueTitle.utf8))
        #expect(Data(opaque.processing.utf8) == Data(opaqueProcessing.utf8))
        if language != .russian {
            #expect(rendered.values[.currentStage]?.caption != current)
            #expect(rendered.values[.entryTitle(entry.id)]?.caption != entry.title)
            #expect(rendered.values[.entryProcessing(entry.id)]?.caption != recordedProcessing)
        }
    }

}
#endif
