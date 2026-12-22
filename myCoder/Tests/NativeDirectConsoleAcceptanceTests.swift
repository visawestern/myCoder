import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Testing
import Vision
import MyCoderCore
import MyCoderServices
import MyCoderServicesLogging
import MyCoderStorage
import MyCoderUI
import MyCoderTestSupport

/// Manual, offline UI acceptance. The runner supplies a synthetic home and
/// fixture directory, denies network/user-home access, and sets MIMO_TEST_MODE.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_DIRECT_CONSOLE"] == "1"))
struct NativeDirectConsoleAcceptanceTests {
    @Test func mountedConsoleReadsOnlyItsOwnLiveAndPreviousEntries() async throws {
        let process = ProcessInfo.processInfo.environment
        try #require(process["MIMO_TEST_MODE"] == "1")
        let base = try #require(process["MYCODER_QA_FIXTURE_ROOT"])
        let fixtureDirectory = URL(fileURLWithPath: base, isDirectory: true).resolvingSymlinksInPath()
        let temporaryRoot = URL(fileURLWithPath: "/private/tmp", isDirectory: true).resolvingSymlinksInPath()
        try #require(fixtureDirectory.path.hasPrefix(temporaryRoot.path + "/"))
        let root = fixtureDirectory.appendingPathComponent("console-ui-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionID = "same-chat"
        let aHome = root.appendingPathComponent("a", isDirectory: true)
        let bHome = root.appendingPathComponent("b", isDirectory: true)
        await ChatConsoleFileSink.appLogs(homeDirectory: aHome)
            .append(sessionID: sessionID, line: "ALPHAOLDMARKER", date: Date())
        await ChatConsoleFileSink.appLogs(homeDirectory: bHome)
            .append(sessionID: sessionID, line: "BETAOLDMARKER", date: Date())

        let a = makeState(home: aHome)
        let b = makeState(home: bHome)
        let panelA = ChatConsolePanel(console: a.environment.console, sessionID: sessionID)
        let panelB = ChatConsolePanel(console: b.environment.console, sessionID: sessionID)
        #expect(panelA.allEntries.isEmpty && panelB.allEntries.isEmpty)
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let aWindow = mount(panelA, state: a, offscreenX: -19000)
        let bWindow = mount(panelB, state: b, offscreenX: -20000)
        defer {
            for window in [aWindow, bWindow] {
                window.contentView = nil
                window.close()
            }
        }

        // The actual panel .task loads the old lines. The test must not call
        // loadPreviousRun directly or it would miss broken panel wiring.
        let loaded = await until {
            panelA.allEntries.contains { $0.fromPreviousRun && $0.text == "ALPHAOLDMARKER" }
                && panelB.allEntries.contains { $0.fromPreviousRun && $0.text == "BETAOLDMARKER" }
        }
        try #require(loaded)
        let resultA = try await runProvider("alpha", state: a, sessionID: sessionID)
        let resultB = try await runProvider("beta", state: b, sessionID: sessionID)
        #expect(resultA.contains(.text("ALPHAMOCKANSWER")))
        #expect(resultB.contains(.text("BETAMOCKANSWER")))
        #expect(resultA.contains(.finish(reason: "ALPHAPROVIDER")))
        #expect(resultB.contains(.finish(reason: "stop")))
        // Wire reasons are retained, but only allowlisted labels reach user logs.
        let aFinish = "finish_reason=other"
        let bFinish = "finish_reason=stop"
        let recorded = await until {
            panelA.allEntries.contains { !$0.fromPreviousRun && $0.text.contains(aFinish) }
                && panelB.allEntries.contains { !$0.fromPreviousRun && $0.text.contains(bFinish) }
        }
        try #require(recorded)
        #expect(panelA.allEntries.allSatisfy { !$0.text.contains("ALPHAPROVIDER") && !$0.text.contains(bFinish) })
        #expect(panelB.allEntries.allSatisfy { !$0.text.contains("ALPHAPROVIDER") && !$0.text.contains(aFinish) })
        a.environment.console.store.setStatus(sessionID: sessionID, "ALPHARETRYMARKER")
        b.environment.console.store.setStatus(sessionID: sessionID, "BETARETRYMARKER")
        #expect(panelA.allEntries.count == 2 && panelA.allEntries.first?.text == "ALPHAOLDMARKER")
        #expect(panelB.allEntries.count == 2 && panelB.allEntries.first?.text == "BETAOLDMARKER")
        let aFile = try #require(a.environment.console.logURL(sessionID: sessionID))
        let bFile = try #require(b.environment.console.logURL(sessionID: sessionID))
        expectText(try String(contentsOf: aFile, encoding: .utf8), includes: ["ALPHAOLDMARKER", aFinish],
                   excludes: ["BETA", bFinish, "ALPHAPROVIDER"])
        expectText(try String(contentsOf: bFile, encoding: .utf8), includes: ["BETAOLDMARKER", bFinish],
                   excludes: ["ALPHA", aFinish])
        let aBefore = try await renderText(aWindow)
        let bBefore = try await renderText(bWindow)
        expectText(aBefore, includes: ["ALPHAOLDMARKER", "reason=other", "ALPHARETRYMARKER"],
                   excludes: ["BETA", "reason=stop", "ALPHAPROVIDER"])
        expectText(bBefore, includes: ["BETAOLDMARKER", "reason=stop", "BETARETRYMARKER"],
                   excludes: ["ALPHA", "reason=other"])

        // Exercise the scoped retry-state mutation that the Stop/retry
        // path uses, not the Stop network abort itself.
        a.environment.console.store.setStatus(sessionID: sessionID, nil)
        let aAfter = try await renderText(aWindow)
        let bAfter = try await renderText(bWindow)
        expectText(aAfter, includes: ["ALPHAOLDMARKER", "reason=other"],
                   excludes: ["ALPHARETRYMARKER", "BETA", "reason=stop", "ALPHAPROVIDER"])
        expectText(bAfter, includes: ["BETAOLDMARKER", "reason=stop", "BETARETRYMARKER"],
                   excludes: ["ALPHA", "reason=other"])
    }

    // The real Direct transport writes into the injected console after
    // decoding SSE. URLProtocol supplies a strict synthetic response in
    // memory; there are no sockets and no live provider credentials.
    private func runProvider(_ name: String, state: AppState, sessionID: String) async throws -> [TransportEvent] {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockConsoleProvider.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let transport = RotatingChatTransport(
            targets: [RotationTarget(providerID: "qa-" + name, baseURL: "https://" + name + ".console-qa.invalid/v1",
                                     apiKey: nil, model: "console-qa")],
            session: session, consoleSessionID: sessionID, console: state.environment.console)
        let stream = try await transport.stream(TurnRequest(
            messages: [DirectChatMessage(role: "user", content: "synthetic console test")], model: "console-qa"))
        var events: [TransportEvent] = []
        for try await event in stream { events.append(event) }
        return events
    }

    private final class MockConsoleProvider: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".console-qa.invalid") == true
        }

        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url, request.httpMethod == "POST",
                  request.value(forHTTPHeaderField: "Authorization") == nil,
                  let host = url.host, ["alpha.console-qa.invalid", "beta.console-qa.invalid"].contains(host),
                  let response = HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/event-stream"]) else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            let marker = host.hasPrefix("alpha.") ? "ALPHA" : "BETA"
            let finishReason = marker == "ALPHA" ? "ALPHAPROVIDER" : "stop"
            let body = """
            data: {"choices":[{"delta":{"content":"\(marker)MOCKANSWER"}}]}

            data: {"choices":[{"delta":{},"finish_reason":"\(finishReason)"}]}

            """ + "\n"
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private func makeState(home: URL) -> AppState {
        let database = DatabaseBridge(db: DatabaseManager(inMemory: true), projectHomeDirectory: home)
        let environment = AppEnvironment(consoleFileSink: .appLogs(homeDirectory: home))
        return AppState(defaults: TestDefaults("mounted-console"), databaseBridge: database, environment: environment)
    }

    private func content(_ panel: ChatConsolePanel, state: AppState) -> some View {
        panel.environmentObject(state)
            .environment(state.environment)
            .environment(state.uiServices)
            .frame(width: 880, height: 380)
    }

    private func mount(_ panel: ChatConsolePanel, state: AppState, offscreenX: CGFloat) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 380),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: content(panel, state: state))
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: offscreenX, y: -19000))
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        _ = host.fittingSize
        _ = host.intrinsicContentSize
        return window
    }

    private func until(_ predicate: () -> Bool) async -> Bool {
        let end = ContinuousClock.now + .seconds(2)
        while !predicate() && ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return predicate()
    }

    // Capture the existing off-screen NSHostingView. ImageRenderer creates
    // a detached view, so it cannot materialize the rows of a native ScrollView.
    private func renderText(_ window: NSWindow) async throws -> String {
        let host = try #require(window.contentView)
        for _ in 0..<9 {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(12))
        }
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let image = try #require(bitmap.cgImage)
        let recognition = VNRecognizeTextRequest()
        recognition.recognitionLevel = .accurate
        recognition.recognitionLanguages = ["en-US"]
        recognition.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([recognition])
        let lines = try #require(recognition.results)
        return lines.compactMap { $0.topCandidates(1).first?.string }
            .map { $0.filter { !$0.isWhitespace } }.joined(separator: "\n")
    }

    private func expectText(_ text: String, includes: [String], excludes: [String]) {
        for marker in includes { #expect(text.contains(marker), "\(marker) missing from \(text)") }
        for marker in excludes { #expect(!text.contains(marker), "\(marker) leaked into \(text)") }
    }
}
