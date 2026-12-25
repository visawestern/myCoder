import AppKit
import Foundation
import SwiftUI
import Testing
import WebKit
import MyCoderCore
import MyCoderStorage
import MyCoderUI

/// Only synthetic about:blank documents can navigate in this fixture.
@MainActor
fileprivate final class OfflineSkillGuideNavigation: NSObject, WKNavigationDelegate {
    var finished = false
    var failure: String?
    var rejectedNavigation = false

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        if navigationAction.request.url?.absoluteString == "about:blank",
           navigationAction.targetFrame?.isMainFrame == true {
            decisionHandler(.allow)
        } else {
            rejectedNavigation = true
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failure = String(describing: error)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        failure = String(describing: error)
    }
}

fileprivate final class OfflineSkillGuideWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Actual nonpersistent native WebKit, with no external URL, active browser
/// tool, provider, user data or skill installation. Manual guide selections
/// are precisely the user's existing local catalog controls, not an agent.
@MainActor
@Suite("Offline static source versus JavaScript-rendered guide example", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_NATIVE_REFERENCE_METADATA"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeOfflineSkillGuideRenderingTests {
    @Test("Synthetic local source and actual visible DOM require distinct manually selected guides")
    func staticAndRenderedExamples() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let staticMarker = "STATIC_VISIBLE_MARKER"
        let hiddenMarker = "STATIC_HIDDEN_MARKER"
        let generatedMarker = "GENERATED_DOM_MARKER"
        let staticHTML = document("""
            <main><p id="output">STATIC_VISIBLE_MARKER</p><p hidden>STATIC_HIDDEN_MARKER</p></main>
            """)
        let generatedHTML = document("""
            <main><p id="output">Waiting for local script</p></main>
            <script>
              document.getElementById('output').textContent = ['GENERATED', 'DOM', 'MARKER'].join('_');
            </script>
            """)
        #expect(staticHTML.contains(staticMarker) && staticHTML.contains(hiddenMarker))
        #expect(!generatedHTML.contains(generatedMarker))
        let staticObservation = try await render(staticHTML)
        let generatedObservation = try await render(generatedHTML)
        #expect(staticObservation.output == staticMarker && staticObservation.visibleText.contains(staticMarker))
        #expect(!staticObservation.visibleText.contains(hiddenMarker))
        #expect(staticObservation.hasVisibleGeometry)
        #expect(generatedObservation.output == generatedMarker && generatedObservation.visibleText.contains(generatedMarker))
        #expect(!generatedObservation.visibleText.contains("Waiting for local script"))
        #expect(generatedObservation.hasVisibleGeometry)

        let bundle = AgentResourceCatalog.catalogBundle
        let catalog = try #require(SkillCatalogReferenceBundleLogic.read(bundle))
        let active = try AgentResourceCatalog.loadBundled(bundle: bundle)
        #expect(catalog.catalog == active && active.skills.count == 52 && active.mcpServers.count == 26)
        let inventory = SkillCatalogManualInventory(skills: catalog.skills, updatedAt: catalog.updatedAt,
            referenceHistory: catalog.referenceHistory, manualReferences: catalog.manualReferences)
        var browser = SkillCatalogManualBrowseState(inventory: inventory)
        let sourceID = "manual-reference:manual-static-html-source-reading@1.0"
        let renderID = "manual-reference:manual-pwa-render-planning@1.0"
        // Explicit manual selection of declared stack/task, not auto-recognition
        // or an assertion that source bytes prove what is visible.
        browser.setVersionFilter(.declared("1.0"))
        browser.setStack("static-html")
        browser.setTask("source-reading")
        #expect(browser.page.cards.map(\.id) == [sourceID])
        browser.setTask("render-planning")
        #expect(browser.page.totalMatches == 0)
        browser.setStack("pwa")
        #expect(browser.page.cards.map(\.id) == [renderID])
        browser.setTask("source-reading")
        #expect(browser.page.totalMatches == 0)
        browser.setTask("render-planning")
        browser.setVersionFilter(.declared("1.0.0"))
        #expect(browser.page.totalMatches == 0)
        #expect(!active.skills.contains { $0.id == sourceID || $0.id == renderID })
    }

    private struct DOMObservation: Decodable {
        let visibleText: String
        let output: String
        let hasVisibleGeometry: Bool
    }

    /// Each document is created in the test. No URL, external assets, frame,
    /// form, connection, base URI or window open is needed or permitted.
    private func document(_ body: String) -> String {
        """
        <!doctype html>
        <html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; connect-src 'none'; img-src 'none'; style-src 'none'; font-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'">
        </head><body>\(body)</body></html>
        """
    }

    private func render(_ html: String) async throws -> DOMObservation {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let frame = NSRect(x: -20_000, y: -20_000, width: 480, height: 300)
        let webView = WKWebView(frame: NSRect(origin: .zero, size: frame.size), configuration: configuration)
        #expect(!webView.configuration.websiteDataStore.isPersistent)
        let delegate = OfflineSkillGuideNavigation()
        webView.navigationDelegate = delegate
        let window = OfflineSkillGuideWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.contentView = webView
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer {
            webView.stopLoading()
            webView.navigationDelegate = nil
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        try #require(webView.loadHTMLString(html, baseURL: nil) != nil)
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            webView.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if delegate.finished || delegate.failure != nil || delegate.rejectedNavigation { break }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        try #require(delegate.failure == nil && !delegate.rejectedNavigation && delegate.finished)
        let value = try await webView.evaluateJavaScript("""
            (() => {
              const output = document.getElementById('output');
              const rect = output.getBoundingClientRect();
              const style = getComputedStyle(output);
              return JSON.stringify({
                visibleText: document.body.innerText,
                output: output.innerText,
                hasVisibleGeometry: rect.width > 0 && rect.height > 0 &&
                  style.display !== 'none' && style.visibility === 'visible'
              });
            })()
            """)
        try #require(!delegate.rejectedNavigation)
        let observation = try #require(value as? String)
        return try JSONDecoder().decode(DOMObservation.self, from: Data(observation.utf8))
    }
}
