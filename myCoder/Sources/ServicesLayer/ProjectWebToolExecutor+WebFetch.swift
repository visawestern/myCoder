import Foundation
import ImageIO

import MyCoderCore
import MyCoderStorage

extension ProjectWebToolExecutor {
    // MARK: - Web fetch (Claude Code WebFetch parity)

    /// Fetch a page as bounded plain text. http/https only; localhost allowed
    /// (the tool runs on the user's own machine under their approval policy).
    /// - Input: `urlString` — String, `limit` — Int?, `session` — URLSession
    /// - Output: String
    /// - What: Fetch a page as bounded plain text. http/https only; localhost allowed (the tool runs on the user's own machine under their approval policy).
    /// - Dependencies: `URLSession`, `URLRequest`, `User`, `Agent`, `Accept`, `HTTPURLResponse`
    package func fetchWebPage(urlString: String, limit: Int? = nil,
                      session: URLSession = .shared) async -> String {
        guard let url = Self.validatedFetchURL(urlString) else {
            return "error: invalid URL '\(urlString)' (http/https only)"
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("myCoder/1.0 (tool web_fetch)", forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,text/plain,*/*", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return "error: no HTTP response from \(urlString)"
            }
            guard (200..<300).contains(http.statusCode) else {
                return "error: HTTP \(http.statusCode) from \(urlString)"
            }
            guard let html = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1) else {
                return "error: undecodable response body from \(urlString)"
            }
            let text = Self.stripHTMLToText(html)
            guard !text.isEmpty else {
                return "error: no readable text at \(urlString)"
            }
            return Self.truncateFetch(text, limit: limit)
        } catch {
            return "error: fetch failed for \(urlString): \(error.localizedDescription)"
        }
    }

    /// - Input: this already-admitted browser tool's original owner and delegation receipts.
    /// - Output: typed refusal if the original dispatch cannot continue, else nil.
    /// - What: rechecks before the next browser operation and before publishing its result.
    /// - Dependencies: delegatedDispatchRefusal, capturedExecutionFence and task cancellation.
    func browserSubstepRefusal() async -> String? {
        if let refusal = await delegatedDispatchRefusal() { return refusal }
        if let refusal = await capturedExecutionFence?.currentSubstepRefusal() { return refusal }
        guard !Task.isCancelled else {
            return capturedExecutionFence?.refuse(.cancelled) ?? ToolCallSkipReason.cancelled.text
        }
        return nil
    }

    /// Advanced browser fetch through the AntiBrowser REST engine: navigate,
    /// optionally click a selector, then read (page text | selector text |
    /// JS expression) and optionally return a screenshot. Pure parts
    /// (planning/rendering) live in BrowserFetchTool.swift and are tested
    /// by BrowserFetchToolTests.
    /// - Input: `arguments` — [String: String]
    /// - Output: String
    /// - What: Advanced browser fetch through the AntiBrowser REST engine: navigate, optionally click a selector, then read (page text | selector text | JS expression) and optionally return a screenshot. Pure parts (planning/rendering) live in BrowserFetchTool.swift and are tested by BrowserFetchToolTests.
    /// - Dependencies: `BrowserFetchPlanner.parse`, `NotificationCenter.default`, `BrowserFetchRendering.render`
    package func fetchBrowserPage(arguments: [String: String], didCaptureImage: () -> Void = {}) async -> String {
        switch BrowserFetchPlanner.parse(arguments) {
        case .failure(let err):
            return err.message
        case .success(let plan):
            guard let bridge else {
                return "error: browser_fetch requires an active browser session (bridge not available)"
            }
            if let concrete = bridge as? AntiBrowserAutomationBridge, let fence = capturedExecutionFence {
                let scope = CapturedBrowserRESTScope(bridgeID: ObjectIdentifier(concrete), fence: fence)
                return await CapturedBrowserRESTScope.$current.withValue(scope) {
                    await executeBrowserFetch(plan, bridge: bridge, didCaptureImage: didCaptureImage)
                }
            }
            return await executeBrowserFetch(plan, bridge: bridge, didCaptureImage: didCaptureImage)
        }
    }

    /// - Input: parsed browser request, already-selected bridge and image receipt.
    /// - Output: a current result or the captured owner's refusal.
    /// - What: keeps high-level checks for generic bridges as well as the real REST client.
    /// - Dependencies: browserSubstepRefusal, BrowserFetchRendering.
    private func executeBrowserFetch(_ plan: BrowserFetchPlan, bridge: BrowserAutomationBridge,
                                     didCaptureImage: () -> Void) async -> String {
        do {
            if let refusal = await browserSubstepRefusal() { return refusal }
            try await bridge.navigate(to: plan.url)
            if let refusal = await browserSubstepRefusal() { return refusal }
            if let selector = plan.clickSelector {
                try await bridge.click(selector: selector)
                if let refusal = await browserSubstepRefusal() { return refusal }
            }
            var mainText = ""
            var scriptResult: Any? = nil
            var didEvaluateScript = false
            if let script = plan.script {
                scriptResult = try await bridge.evaluateJS(script)
                didEvaluateScript = true
            } else if let selector = plan.readSelector {
                mainText = try await bridge.readText(selector: selector)
            } else {
                mainText = try await bridge.pageText()
            }
            if let refusal = await browserSubstepRefusal() { return refusal }
            var png: Data? = nil
            if plan.screenshot {
                let screenshot = try? await bridge.screenshot(selector: nil)
                if let refusal = await browserSubstepRefusal() { return refusal }
                if let data = screenshot,
                   let source = CGImageSourceCreateWithData(data as CFData, nil),
                   CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
                   CGImageSourceCreateImageAtIndex(source, 0, nil) != nil {
                    png = data
                    didCaptureImage()
                }
            }
            return BrowserFetchRendering.render(
                text: mainText,
                scriptResult: scriptResult,
                includeScript: didEvaluateScript,
                screenshotPNG: png,
                limit: plan.limit
            )
        } catch {
            if let refusal = await browserSubstepRefusal() { return refusal }
            return "error: browser_fetch failed for \(plan.url): \(error.localizedDescription)"
        }
    }

    /// http/https URLs only — no file:, ftp:, data:, javascript: schemes.
    /// - Input: `raw` — String
    /// - Output: URL?
    /// - What: http/https URLs only — no file:, ftp:, data:, javascript: schemes.
    /// - Dependencies: нет
    package static func validatedFetchURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              url.host != nil else {
            return nil
        }
        return url
    }

    /// Strip scripts/styles/tags to readable text. Pure and unit-tested;
    /// intentionally simple (block tags → newlines, entities decoded).
    /// - Input: `html` — String
    /// - Output: String
    /// - What: Strip scripts/styles/tags to readable text. Pure and unit-tested; intentionally simple (block tags → newlines, entities decoded).
    /// - Dependencies: `NSRegularExpression`
    package static func stripHTMLToText(_ html: String) -> String {
        var text = html
        for pattern in ["(?s)<script.*?</script>",
                        "(?s)<style.*?</style>",
                        "(?s)<!--.*?-->",
                        "(?s)<noscript.*?</noscript>"] {
            if let regex = try? NSRegularExpression(pattern: pattern,
                                                    options: [.caseInsensitive]) {
                text = regex.stringByReplacingMatches(
                    in: text,
                    range: NSRange(text.startIndex..., in: text),
                    withTemplate: " ")
            }
        }
        text = text.replacingOccurrences(of: "(?i)<\\s*br\\s*/?\\s*>",
                                         with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "(?i)</\\s*(p|div|h[1-6]|li|tr|section|article|header|footer|blockquote)\\s*>",
                                         with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let entities: [(String, String)] = [
            ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
            ("&#39;", "'"), ("&apos;", "'"), ("&nbsp;", " "),
        ]
        for (entity, char) in entities {
            text = text.replacingOccurrences(of: entity, with: char)
        }
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }
}
