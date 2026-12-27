import CoreGraphics
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

/// Renders the real cache report in a synthetic bitmap, not a window or
/// the live chat. The independent expected bitmap uses literal label values,
/// so this exercises the displayed strings without accessibility or OCR.
@MainActor
@Suite("Offscreen native provider cache report", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                    && ProcessInfo.processInfo.environment["MYCODER_NATIVE_PROVIDER_CACHE_USAGE"] == "1"))
struct NativeProviderCacheUsageDetailsTests {
    @Test("Reported counts and cost, unknown values and explicit zero are distinct, with no aggregate")
    func rendersExactRecordedEvidence() throws {
        try #require(TestRunDetector.isRunningTests)
        let events = [
            #"{"id":"chatcmpl-fixture-1","usage":{"prompt_tokens":6,"prompt_tokens_details":{"cached_tokens":4},"cost_usd":0.25}}"#,
            #"{"error":true,"usage":{"prompt_tokens":999,"prompt_cache_hit_tokens":999}}"#,
            #"{"usage":{"prompt_tokens":11,"prompt_tokens_details":false,"prompt_cache_hit_tokens":7}}"#,
            "[DONE]",
            #"{"id":"chatcmpl-fixture-2","usage":{"prompt_tokens":12,"prompt_cache_hit_tokens":0,"cost_usd":0}}"#
        ]
        let reports = CapturedProviderCacheUsageReader.recentReports(events: events)
        #expect(reports.map(\.eventNumber) == [1, 3, 5])
        #expect(reports.map { $0.usage.cacheReadTokens } == [4, nil, 0])
        #expect(reports.map { $0.usage.costUSD } == [0.25, nil, 0])
        let russian = LocalizationRuntime.currentLanguage == .russian
        let expected: [ExpectedRow]
        if russian {
            expected = [
                .init(heading: "Событие 1 · ID ответа: chatcmpl-fixture-1",
                      values: "Из кэша: 4 · Вход: 6 · Стоимость по данным провайдера (USD): 0.25"),
                .init(heading: "Событие 3 · ID ответа: Не указано",
                      values: "Из кэша: Не указано · Вход: 11 · Стоимость по данным провайдера (USD): Не указано"),
                .init(heading: "Событие 5 · ID ответа: chatcmpl-fixture-2",
                      values: "Из кэша: 0 · Вход: 12 · Стоимость по данным провайдера (USD): 0.0")
            ]
        } else {
            expected = [
                .init(heading: "Event 1 · Response ID: chatcmpl-fixture-1",
                      values: "Read from cache: 4 · Input: 6 · Reported cost (USD): 0.25"),
                .init(heading: "Event 3 · Response ID: Not reported",
                      values: "Read from cache: Not reported · Input: 11 · Reported cost (USD): Not reported"),
                .init(heading: "Event 5 · Response ID: chatcmpl-fixture-2",
                      values: "Read from cache: 0 · Input: 12 · Reported cost (USD): 0.0")
            ]
        }
        let actual = try rendered(ProviderCacheUsageDetails(reports: reports))
        let expectedBitmap = try rendered(ExpectedCard(russian: russian, rows: expected))
        #expect(actual == expectedBitmap)
        // Negative control: same layout, with just a different displayed count.
        // An empty render, an invisible label or the wrong count must not pass.
        var wrong = expected
        wrong[0] = .init(heading: expected[0].heading,
                         values: expected[0].values.replacingOccurrences(of: russian ? "Из кэша: 4" : "Read from cache: 4",
                                                                     with: russian ? "Из кэша: 5" : "Read from cache: 5"))
        let wrongBitmap = try rendered(ExpectedCard(russian: russian, rows: wrong))
        #expect(actual != wrongBitmap)
    }

    @Test("Only malformed or error envelopes render an explicit absent-report label")
    func rendersUnknownInsteadOfInventedZero() throws {
        try #require(TestRunDetector.isRunningTests)
        let reports = CapturedProviderCacheUsageReader.recentReports(events: [
            #"{"error":false,"usage":{"prompt_cache_hit_tokens":9}}"#,
            #"{"usage":{"prompt_tokens_details":{"cached_tokens":false}}}"#,
            "{broken"
        ])
        #expect(reports.isEmpty)
        let russian = LocalizationRuntime.currentLanguage == .russian
        let actual = try rendered(ProviderCacheUsageDetails(reports: reports))
        let expectedBitmap = try rendered(ExpectedCard(russian: russian, rows: []))
        #expect(actual == expectedBitmap)
        let wrong = [ExpectedRow(heading: russian ? "Событие 1" : "Event 1",
                                 values: russian ? "Из кэша: 0" : "Read from cache: 0")]
        let wrongBitmap = try rendered(ExpectedCard(russian: russian, rows: wrong))
        #expect(actual != wrongBitmap)
    }

    private struct ExpectedRow {
        let heading: String
        let values: String
    }

    private struct ExpectedCard: View {
        let russian: Bool
        let rows: [ExpectedRow]

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: russian ? "Отчёт провайдера о кэше (последние записанные события)"
                    : "Provider cache report (recent captured events)")
                    .fontWeight(.semibold)
                if rows.isEmpty {
                    Text(verbatim: russian ? "Нет пригодных записанных данных провайдера"
                        : "No usable provider usage recorded")
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { entry in
                    Text(verbatim: entry.element.heading)
                    Text(verbatim: entry.element.values)
                }
            }
            .interfaceFont(size: 11)
            .foregroundColor(Color.mimo.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// - Input: actual or independently constructed synthetic SwiftUI content.
    /// - Output: same-size sRGB pixels, not a desktop screenshot.
    /// - What: normalizes pixel format; renders without window, focus, UI
    ///   automation, provider calls, app state, or profile mutation.
    /// - Dependencies: SwiftUI.ImageRenderer and a local bitmap CGContext.
    private func rendered<V: View>(_ view: V) throws -> Data {
        let renderer = ImageRenderer(content: view
            .frame(width: 768, height: 220, alignment: .topLeading)
            .background(Color.white)
            .environment(\.interfaceFontScale, 1)
            .environment(\.colorScheme, .light)
            .environment(\.layoutDirection, .leftToRight))
        renderer.scale = 1
        renderer.isOpaque = true
        let image = try #require(renderer.cgImage)
        #expect(image.width == 768 && image.height == 220)
        let stride = image.width * 4
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmap = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: stride, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setBlendMode(.copy)
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
        return Data(bytes: try #require(bitmap.data), count: stride * image.height)
    }
}
