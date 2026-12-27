import AppKit
import CoreGraphics
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

/// Exercises only the already persisted, read-only leaves. Only a synthetic
/// offscreen fixture window is constructed; no app state, provider, user
/// profile, active turn or command is involved.
@MainActor
@Suite("Native recorded message provenance", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                    && ProcessInfo.processInfo.environment["MYCODER_NATIVE_RECORDED_PROVENANCE"] == "1"))
struct NativeRecordedMessageProvenanceTests {
    @Test("Actual recorded mode and local preparations render exact labels; historical absence stays unknown")
    func rendersRecordedAndUnknownFacts() throws {
        try #require(TestRunDetector.isRunningTests)
        let stored = try storedPairs()
        let knownNotice = [
            "Recorded mode at collection entry: Point context · Point collection entered · 2001-01-01T00:00:00.125Z (UTC)",
            "This is only the observed collection decision. No shift ID, retry attempt, provider call or result is established."
        ]
        let absentNotice = ["The context mode, shift ID and retry attempt are not recorded in these send details."]
        for language in [AppLanguage.english, .russian] {
            let actualA = try rendered(ActualPair(stored.a, preparationLanguage: language))
            let actualB = try rendered(ActualPair(stored.b, preparationLanguage: language))
            let known = preparationCopy(known: true, language: language)
            let unknown = preparationCopy(known: false, language: language)
            let expectedA = ExpectedPair(info: stored.a.info, notices: knownNotice, preparation: known)
            let expectedB = ExpectedPair(info: stored.b.info, notices: absentNotice, preparation: unknown)
            let expectedPixelsA = try rendered(expectedA)
            let expectedPixelsB = try rendered(expectedB)
            #expect(actualA == expectedPixelsA)
            #expect(actualB == expectedPixelsB)
            #expect(actualA != actualB)

            // Independent negative controls: neither a wrong mode/branch nor
            // a wrong retry ordinal may be invisible and still pass.
            var wrongNotice = knownNotice
            wrongNotice[0] = wrongNotice[0].replacingOccurrences(of: "Point collection entered", with: "Point collection not entered")
            let wrongModePixels = try rendered(ExpectedPair(info: stored.a.info,
                notices: wrongNotice, preparation: known))
            #expect(actualA != wrongModePixels)
            var wrongPreparation = known
            wrongPreparation.details[1] = wrongPreparation.details[1].replacingOccurrences(of: "#2", with: "#3")
            let wrongPreparationPixels = try rendered(ExpectedPair(info: stored.a.info,
                notices: knownNotice, preparation: wrongPreparation))
            #expect(actualA != wrongPreparationPixels)
        }
    }

    @Test("One mounted reader changes exact source A to B and back without retaining the other row's pixels")
    func mountedOwnerRoundtrip() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let stored = try storedPairs()
        let expectedB = try await independentlyMountedBitmap(stored.b)
        let fixture = Selection(stored.a)
        let mount = Mount(Probe(selection: fixture))
        defer { mount.close() }
        let a = try await waitBitmap(mount, selection: fixture, owner: stored.a.owner)
        fixture.pair = stored.b
        let b = try await waitBitmap(mount, selection: fixture, owner: stored.b.owner, differentFrom: a)
        #expect(b != a && b == expectedB)
        fixture.pair = stored.a
        let returned = try await waitBitmap(mount, selection: fixture, owner: stored.a.owner, differentFrom: b)
        #expect(returned == a)
        // Viewing one synthetic pair did not modify either stored record.
        let rereadA = try readPair(stored.bridge, owner: stored.a.owner)
        let rereadB = try readPair(stored.bridge, owner: stored.b.owner)
        #expect(rereadA == stored.a && rereadB == stored.b)
    }

    fileprivate struct Pair: Equatable {
        let owner: Data
        let userID: String
        let assistantID: String
        let info: MessageSendInfo
        let attempts: RecordedLocalPreparationAttempts?
    }

    private func storedPairs() throws -> (bridge: DatabaseBridge, a: Pair, b: Pair) {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let root = "/synthetic-native-message-provenance"
        let a = "chat-e\u{0301}", b = "chat-\u{00e9}"
        try #require(a == b && !a.utf8.elementsEqual(b.utf8))
        try db.insertProject(id: root, name: "Synthetic", path: root)
        try db.insertSession(id: a, projectId: root, title: "A", directory: root)
        try db.insertSession(id: b, projectId: root, title: "B", directory: root)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
        // Identical other parameters; only the new recorded observations differ.
        let base = MessageSendInfo(sentAt: Date(timeIntervalSinceReferenceDate: 0))
        var recorded = base
        recorded.recordedContextCollection = .init(mode: .pointContext, enteredPointCollection: true,
            observedAt: Date(timeIntervalSinceReferenceDate: 0.125))
        let first = try #require(RecordedLocalPreparationAttempt(ordinal: 1, kind: .initial,
            observedAt: Date(timeIntervalSinceReferenceDate: 1.25)))
        let second = try #require(RecordedLocalPreparationAttempt(ordinal: 2, kind: .busyRetry,
            observedAt: Date(timeIntervalSinceReferenceDate: 2.5)))
        let attempts = try #require(RecordedLocalPreparationAttempts([first, second]))
        for (chat, tag, info, preparation) in [(a, "a", recorded, Optional(attempts)), (b, "b", base, nil)] {
            let user = Message(id: "request-\(tag)", role: .user, content: "Synthetic",
                sendInfo: info, timestamp: Date(timeIntervalSinceReferenceDate: 3))
            let assistant = Message(id: "answer-\(tag)", role: .assistant, content: "Synthetic",
                recordedLocalPreparationAttempts: preparation, timestamp: Date(timeIntervalSinceReferenceDate: 4))
            let savedUser = bridge.saveMessageReportingFailure(user, sessionId: chat)
            let savedAssistant = bridge.saveMessageReportingFailure(assistant, sessionId: chat)
            try #require(savedUser && savedAssistant)
        }
        let storedA = try readPair(bridge, owner: Data(a.utf8))
        let storedB = try readPair(bridge, owner: Data(b.utf8))
        #expect(storedA.userID == "request-a" && storedA.assistantID == "answer-a")
        #expect(storedB.userID == "request-b" && storedB.assistantID == "answer-b")
        #expect(storedA.info == recorded && storedA.attempts == attempts)
        #expect(storedB.info == base && storedB.attempts == nil)
        return (bridge, storedA, storedB)
    }

    private func readPair(_ bridge: DatabaseBridge, owner: Data) throws -> Pair {
        let chat = String(decoding: owner, as: UTF8.self)
        let rows = bridge.loadMessagesFull(sessionId: chat)
        try #require(rows.count == 2)
        let user = try #require(rows.first(where: { $0.role == .user }))
        let assistant = try #require(rows.first(where: { $0.role == .assistant }))
        #expect(user.recordedLocalPreparationAttempts == nil && assistant.sendInfo == nil)
        return .init(owner: owner, userID: user.id, assistantID: assistant.id,
                     info: try #require(user.sendInfo), attempts: assistant.recordedLocalPreparationAttempts)
    }

    private struct PreparationCopy {
        let heading: String
        var details: [String]
        let limitation: String
    }

    /// Fixed English/Russian expected labels independent of the production
    /// formatter. Both test languages are supplied explicitly to the view.
    private func preparationCopy(known: Bool, language: AppLanguage) -> PreparationCopy {
        if language == .russian {
            return .init(heading: "Записанная локальная подготовка", details: known ? [
                "Первичная подготовка #1 · 2001-01-01T00:00:01.25Z (UTC)",
                "Подготовка повтора занятой сессии #2 · 2001-01-01T00:00:02.5Z (UTC)"
            ] : ["Нет записанных наблюдений локальной подготовки"],
            limitation: "Это только наблюдения локальной подготовки. Физические попытки провайдера, ID смен и результаты не подтверждены.")
        }
        return .init(heading: "Recorded local preparations", details: known ? [
            "Initial preparation #1 · 2001-01-01T00:00:01.25Z (UTC)",
            "Busy-session retry preparation #2 · 2001-01-01T00:00:02.5Z (UTC)"
        ] : ["No local preparation observation recorded"],
        limitation: "These are observed local preparations only. Physical provider attempts, shift IDs and results are not established.")
    }

    private static let palette = MessageSendInfoPalette(textPrimary: .black, textSecondary: .black,
        textMuted: .gray, surfaceHover: .gray, border: .gray, background: .white)

    private struct ActualPair: View {
        let pair: Pair
        let preparationLanguage: AppLanguage
        init(_ pair: Pair, preparationLanguage: AppLanguage = .english) {
            self.pair = pair
            self.preparationLanguage = preparationLanguage
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                MessageSendInfoCardContent(info: pair.info, language: .english, palette: NativeRecordedMessageProvenanceTests.palette)
                RecordedLocalPreparationDetailsContent(attempts: pair.attempts,
                    language: preparationLanguage, textSecondary: .black)
            }
        }
    }

    /// Independent layout reference for the actual two newly displayed
    /// facts. Old unchanged metadata fields use their existing formatters.
    private struct ExpectedPair: View {
        let info: MessageSendInfo
        let notices: [String]
        let preparation: PreparationCopy
        private let palette = NativeRecordedMessageProvenanceTests.palette
        private let language = AppLanguage.english

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: LocalizationRuntime.t("Message details", language: language))
                        .interfaceFont(size: 13, weight: .semibold)
                        .foregroundColor(palette.textPrimary)
                    if let date = MessageSendMetadataDisplay(sentAt: info.sentAt).recordedDate {
                        row(LocalizationRuntime.t("Sent", language: language), date.formatted(date: .abbreviated, time: .standard))
                    }
                    line(MessageSendMetadataDisplay(sentAt: info.sentAt).timeLabel(language: language))
                    line(MessageSendMetadataDisplay.sourceNotice(language: language))
                    ForEach(Array(notices.enumerated()), id: \.offset) { _, value in line(value) }
                    Group {
                        row(AppLocalization.string(.locProvider, language: language), "Not recorded")
                        row(LocalizationRuntime.t("Model", language: language), "Not recorded")
                        row(AppLocalization.string(.locTemperature, language: language), "Not recorded")
                        row(AppLocalization.string(.locTopP, language: language), "Not recorded")
                        row(AppLocalization.string(.locMaxTokens, language: language), "Not recorded")
                    }
                }
                .padding(14)
                .frame(minWidth: 260)
                .background(palette.background)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: preparation.heading).fontWeight(.semibold)
                    ForEach(Array(preparation.details.enumerated()), id: \.offset) { _, value in Text(verbatim: value) }
                    Text(verbatim: preparation.limitation)
                }
                .interfaceFont(size: 11)
                .foregroundColor(Color.black)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }

        private func line(_ value: String) -> some View {
            Text(verbatim: value)
                .interfaceFont(size: 11)
                .foregroundColor(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }

        private func row(_ label: String, _ value: String) -> some View {
            HStack(alignment: .top) {
                Text(verbatim: label)
                    .interfaceFont(size: 11, weight: .medium)
                    .foregroundColor(palette.textMuted)
                    .frame(width: 78, alignment: .leading)
                Text(verbatim: value)
                    .interfaceFont(size: 11)
                    .foregroundColor(palette.textSecondary)
                    .textSelection(.enabled)
                    .lineLimit(4)
                Spacer(minLength: 0)
            }
        }
    }

    private func canvas<V: View>(_ view: V) -> some View {
        view.frame(width: 768, height: 420, alignment: .topLeading)
            .background(Color.white)
            .environment(\.interfaceFontScale, 1)
            .environment(\.colorScheme, .light)
            .environment(\.layoutDirection, .leftToRight)
    }

    private func rendered<V: View>(_ view: V) throws -> Data {
        let renderer = ImageRenderer(content: canvas(view))
        renderer.scale = 1
        renderer.isOpaque = true
        let image = try #require(renderer.cgImage)
        try #require(image.width == 768 && image.height == 420)
        return try pixels(image)
    }

    private func pixels(_ image: CGImage) throws -> Data {
        let stride = image.width * 4
        let color = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmap = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: stride, space: color,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setBlendMode(.copy)
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
        return Data(bytes: try #require(bitmap.data), count: stride * image.height)
    }

    @MainActor @Observable
    fileprivate final class Selection {
        var pair: Pair
        @ObservationIgnored var visibleOwner: Data?
        init(_ pair: Pair) { self.pair = pair }
    }

    private struct Probe: View {
        let selection: Selection
        var body: some View {
            let pair = selection.pair
            ActualPair(pair)
                .onChange(of: pair.owner, initial: true) { _, owner in selection.visibleOwner = owner }
                .frame(width: 768, height: 420, alignment: .topLeading)
                .background(Color.white)
                .environment(\.interfaceFontScale, 1)
                .environment(\.colorScheme, .light)
                .environment(\.layoutDirection, .leftToRight)
        }
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor
    private final class Mount {
        let window: NSWindow
        let host: NSHostingView<Probe>
        init(_ probe: Probe) {
            let frame = NSRect(x: -20_000, y: -20_000, width: 768, height: 420)
            window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            host = NSHostingView(rootView: probe)
            host.frame = NSRect(origin: .zero, size: frame.size)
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

    /// Fresh owner B, in the same mounted AppKit capture pipeline (not the
    /// separate ImageRenderer reference), to reject an empty or stale switch.
    private func independentlyMountedBitmap(_ pair: Pair) async throws -> Data {
        let selection = Selection(pair)
        let mount = Mount(Probe(selection: selection))
        defer { mount.close() }
        return try await waitBitmap(mount, selection: selection, owner: pair.owner)
    }

    private func waitBitmap(_ mount: Mount, selection: Selection, owner: Data,
                            differentFrom prior: Data? = nil) async throws -> Data {
        let deadline = ContinuousClock.now + .seconds(5)
        var previous: Data?
        var stable = 0
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if selection.visibleOwner == owner {
                let rep = try #require(mount.host.bitmapImageRepForCachingDisplay(in: mount.host.bounds))
                mount.host.cacheDisplay(in: mount.host.bounds, to: rep)
                let image = try #require(rep.cgImage)
                let current = try pixels(image)
                if current != prior {
                    stable = current == previous ? stable + 1 : 1
                    previous = current
                    if stable == 3 { return current }
                }
            }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        Issue.record("The exact selected synthetic provenance did not settle")
        throw CancellationError()
    }
}
