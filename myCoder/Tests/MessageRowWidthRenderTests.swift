import AppKit
import SwiftUI
import Testing

@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Регрессия раскладки чата (owner report 2026-12-14): завершённые строки
/// ассистента рендерили текст узкой колонкой (~140 pt) с наползанием на
/// карточки инструментов, а стримящаяся строка — на всю ширину.
///
/// Тест кладёт настоящий `MessageRow` в `NSHostingView` внутри окна,
/// даёт SwiftUI/AppKit разложить дерево и читает фактические ширины
/// текстовых поверхностей (`frame` и TextKit-контейнер) — никаких
/// заглушек вместо вью.
@MainActor
struct MessageRowWidthRenderTests {

    // MARK: - Данные

    private func longProse() -> String {
        let paragraph = "Модель должна заполнить аквариум рыбками, камнями и "
            + "растениями, управление камерой и светом остаётся за пользователем."
        return Array(repeating: paragraph, count: 12).joined(separator: "\n\n")
    }

    private func assistant(_ text: String, streaming: Bool = false) -> Message {
        Message(id: "width-\(streaming)-\(text.count)", role: .assistant,
                content: text, isStreaming: streaming, isFinished: !streaming)
    }

    // MARK: - Хелперы

    private func makeWindow<V: View>(_ view: V,
                                     size: CGSize) -> (NSWindow, NSHostingView<V>) {
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame,
                              styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        host.layoutSubtreeIfNeeded()
        return (window, host)
    }

    private func close(_ window: NSWindow) {
        window.contentView = nil
        window.close()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }

    private func textViews(in view: NSView) -> [NSTextView] {
        var result: [NSTextView] = []
        for sub in view.subviews {
            if let textView = sub as? NSTextView { result.append(textView) }
            result.append(contentsOf: textViews(in: sub))
        }
        return result
    }

    /// Самая широкая строка TextKit: если текст завёрнут узкой колонкой,
    /// usedRect тоже узкий, даже когда frame растянут родителем.
    private func widestLine(_ textView: NSTextView) -> CGFloat {
        guard let container = textView.textContainer,
              let layout = textView.layoutManager else { return 0 }
        return layout.usedRect(for: container).width
    }

    /// Настоящий текст из чата `aqua_test_qwen4_35b_a3b` (owner report):
    /// таблица + проза. Именно такие строки сворачивались в узкую колонку.
    private func realReportText() -> String {
        """
        Сначала изучу текущее состояние проекта и подготовлю план.

        Проект пуст — чистый лист. Составлю план и начну реализацию.

        ---

        ## 📋 План: 3D Standalone HTML Аквариум

        | # | Задача | Описание |
        |---|--------|----------|
        | 1 | Контракт и структура | Один HTML-файл, встроенный Three.js (CDN + fallback), офлайн-готовность, без внешних моделей/текстур |
        | 2 | Сцена и окружение | Грунт, стекло аквариума, вода с эффектом преломления, освещение |
        | 3 | Процедурные рыбы | Тело с параметрической сеткой, плавники, хвост, глаза; материалы с блеском чешуи |
        | 4 | Анимация плавания | Boids-подобное поведение, волнистое изгибание тела, вращение плавников |
        | 5 | Растения и камушки | Травка с волновым движением, песок, декор |
        | 6 | Поднимающиеся пузырьки, каустика | (световые узоры на дне) |
        | 7 | Камера и управление | OrbitControls, автовращение, зум |
        | 8 | Валидация | Проверка в браузере, скриншоты, тест офлайн-режима |

        ---

        Перехожу к реализации. Это большой файл — начну писать полный standalone HTML с процедурными 3D-моделями.

        Файл создан, но он был обрезан. Напишу полный файл целиком — это будет один большой standalone HTML со всеми компонентами: процедурные рыбы с детальной анимацией, растения, камни, пузырьки, каустика и управление камерой.

        Due to the file length, I'll write it in sections. Let me create the complete file:
        """
    }

    // MARK: - Тесты

    @Test("Настоящий текст с таблицей: ширина строки не схлопывается")
    func realTableTextUsesAvailableWidth() throws {
        let size = CGSize(width: 1100, height: 900)
        let (window, host) = makeWindow(
            MessageRow(message: assistant(realReportText()),
                       projectRoot: "/Users/apple/projects/aqua_test_qwen4_35b_a3b",
                       sessionID: "9592E5AF-A35D-4A16-ABBE-08D85942C289", pairIndex: 0),
            size: size)
        defer { close(window) }

        let views = textViews(in: host)
        for (index, textView) in views.enumerated() {
            print("WIDTH-DIAG[\(index)] frame=\(textView.frame.size) "
                + "container=\(String(describing: textView.textContainer?.size)) "
                + "usedLine=\(widestLine(textView))")
        }
        for textView in views {
            #expect(widestLine(textView) > 600,
                    "текст завёрнут на \(widestLine(textView)) pt, frame \(textView.frame.width)")
        }
    }


    @Test("Завершённая строка: текст занимает доступную ширину")
    func finishedRowUsesAvailableWidth() throws {
        let size = CGSize(width: 1100, height: 900)
        let (window, host) = makeWindow(
            MessageRow(message: assistant(longProse())), size: size)
        defer { close(window) }

        let views = textViews(in: host)
        let textView = try #require(views.first, "в строке нет NSTextView")
        #expect(textView.frame.width > 700,
                "frame текста \(textView.frame.width) pt при доступных ~1060")
        #expect(widestLine(textView) > 600,
                "ширина строки \(widestLine(textView)) pt: текст завёрнут узкой колонкой")
        #expect((textView.textContainer?.size.width ?? 0) >= textView.frame.width - 1,
                "контейнер \(textView.textContainer?.size.width ?? 0) не совпал с frame \(textView.frame.width)")
    }

    @Test("Стримящаяся строка: та же полная ширина, что и завершённая")
    func streamingRowMatchesFinishedWidth() throws {
        let size = CGSize(width: 1100, height: 900)
        let (w1, host1) = makeWindow(
            MessageRow(message: assistant(longProse(), streaming: true)), size: size)
        defer { close(w1) }
        let (w2, host2) = makeWindow(
            MessageRow(message: assistant(longProse())), size: size)
        defer { close(w2) }

        let streaming = try #require(textViews(in: host1).first)
        let finished = try #require(textViews(in: host2).first)
        #expect(abs(streaming.frame.width - finished.frame.width) < 2,
                "стрим \(streaming.frame.width) vs готово \(finished.frame.width)")
        #expect(streaming.frame.width > 700)
    }

    @Test("Рост окна: первая узкая раскладка не замораживает текст")
    func narrowFirstLayoutThenGrow() throws {
        let (window, host) = makeWindow(
            MessageRow(message: assistant(longProse())),
            size: CGSize(width: 300, height: 900))
        defer { close(window) }

        host.frame = CGRect(x: 0, y: 0, width: 1100, height: 900)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        host.layoutSubtreeIfNeeded()

        let textView = try #require(textViews(in: host).first)
        #expect(textView.frame.width > 700,
                "после роста окна текст остался \(textView.frame.width) pt")
        #expect(widestLine(textView) > 600,
                "после роста окна текст завёрнут на \(widestLine(textView)) pt")
    }

    /// Структура как в живом чате: ScrollView + LazyVStack + `.equatable()`.
    private func chatFeed(text: String) -> some View {
        ScrollView {
            LazyVStack(spacing: 16) {
                ForEach(0..<3, id: \.self) { index in
                    MessageRow(message: assistant(text),
                               projectRoot: "/Users/apple/projects/aqua_test_qwen4_35b_a3b",
                               sessionID: "feed-session", pairIndex: index)
                        .equatable()
                        .id("row-\(index)")
                }
            }
            .padding(.top, 16)
        }
    }

    @Test("Лента чата: после смены ширины контейнер совпадает с frame")
    func chatFeedWidthStaysConsistent() throws {
        let (window, host) = makeWindow(
            chatFeed(text: realReportText()), size: CGSize(width: 1100, height: 900))
        defer { close(window) }

        func report(_ label: String) {
            for (index, textView) in textViews(in: host).enumerated() {
                print("FEED-DIAG \(label)[\(index)] frame=\(textView.frame.size) "
                    + "container=\(String(describing: textView.textContainer?.size.width)) "
                    + "line=\(widestLine(textView))")
            }
        }
        report("initial")

        // Живой чат проходит через промежуточные ширины (панель, ресайз
        // окна): прогоняем их и возвращаемся к широкой раскладке.
        for width in [700.0, 400.0, 900.0, 1100.0] {
            host.frame = CGRect(x: 0, y: 0, width: width, height: 900)
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
            host.layoutSubtreeIfNeeded()
            report("w=\(width)")
        }

        for textView in textViews(in: host) {
            #expect((textView.textContainer?.size.width ?? 0) >= textView.frame.width - 1,
                    "контейнер \(textView.textContainer?.size.width ?? 0) при frame \(textView.frame.width)")
            #expect(widestLine(textView) > 600,
                    "текст завёрнут на \(widestLine(textView)) pt при frame \(textView.frame.width)")
        }
    }

    /// Обёртка с анимируемой шириной: так в живом приложении появляется
    /// правая панель/сайдбар, и чат проходит через промежуточные ширины.
    private final class WidthModel: ObservableObject {
        @Published var width: CGFloat
        init(_ width: CGFloat) { self.width = width }
    }

    private struct AnimatedWidthFeed: View {
        @ObservedObject var model: WidthModel
        let text: String
        var body: some View {
            chatFeedStatic(text: text)
                .frame(width: model.width, height: 700)
        }
    }

    private static func chatFeedStatic(text: String) -> some View {
        ScrollView {
            LazyVStack(spacing: 16) {
                ForEach(0..<3, id: \.self) { index in
                    MessageRow(message: Message(id: "anim-\(index)", role: .assistant,
                                                content: text, isFinished: true),
                               sessionID: "anim-session", pairIndex: index)
                        .equatable()
                        .id("anim-row-\(index)")
                }
            }
            .padding(.top, 16)
        }
    }

    @Test("Анимированная смена ширины: текст не застревает в промежуточной")
    func animatedWidthChangeKeepsTextWide() throws {
        let model = WidthModel(420)
        let (window, host) = makeWindow(
            AnimatedWidthFeed(model: model, text: realReportText()),
            size: CGSize(width: 1100, height: 760))
        defer { close(window) }

        func report(_ label: String) {
            for (index, textView) in textViews(in: host).enumerated() {
                print("ANIM-DIAG \(label)[\(index)] frame=\(textView.frame.size) "
                    + "container=\(String(describing: textView.textContainer?.size.width)) "
                    + "line=\(widestLine(textView))")
            }
        }
        report("narrow")

        // Меняем ширину через SwiftUI-транзакцию с анимацией.
        withAnimation(.easeInOut(duration: 0.25)) { model.width = 1000 }
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        host.layoutSubtreeIfNeeded()
        report("wide")

        for textView in textViews(in: host) {
            #expect(textView.frame.width > 700,
                    "текст остался на \(textView.frame.width) pt")
            #expect((textView.textContainer?.size.width ?? 0) >= textView.frame.width - 1,
                    "контейнер \(textView.textContainer?.size.width ?? 0) при frame \(textView.frame.width)")
            #expect(widestLine(textView) > 600,
                    "текст завёрнут на \(widestLine(textView)) pt")
        }
    }

    @Test("Пул NSTextView: view из узкой раскладки не сжимает широкую строку")
    func pooledTextViewDoesNotFreezeWidth() throws {
        let text = longProse()
        // 1. Узкая строка отдаёт свой text view в пул при снятии с окна.
        let (narrowWindow, _) = makeWindow(
            MessageRow(message: assistant(text)), size: CGSize(width: 300, height: 900))
        close(narrowWindow)

        // 2. Та же строка (тот же текст и профиль рендера) на широком окне
        //    получает view из пула — ширина обязана быть актуальной.
        let (window, host) = makeWindow(
            MessageRow(message: assistant(text)), size: CGSize(width: 1100, height: 900))
        defer { close(window) }

        let textView = try #require(textViews(in: host).first)
        #expect(textView.frame.width > 700,
                "view из пула остался \(textView.frame.width) pt")
        #expect(widestLine(textView) > 600,
                "view из пула завёрнут на \(widestLine(textView)) pt")
    }

    // MARK: - Генерация частями (живой сценарий owner report 2026-12-14)

    /// Части как в БД чата aqua (seq 0..9): чередование текста и tools,
    /// lite-вариант (result = nil + meta), финальный text — полная проза.
    private func dbLikeParts(lite: Bool) -> [MessagePartContent] {
        func tool(_ name: String, _ id: String, _ args: String) -> MessagePartContent {
            .toolCall(name: name, args: args,
                      result: lite ? nil : "ok", callID: id)
        }
        return [
            .text("Сначала изучу текущее состояние проекта и подготовлю план."),
            tool("list_dir", "392F3ECE-AE45-4C87-9CB6-D0FBBC825858", "{}"),
            .text(realReportText()),
            tool("write_file", "7116B157-123C-44BF-8AE9-E3619EAF79D9",
                 "{\"path\":\"aquarium.html\",\"content\":\"<html>\"}"),
            .text("Файл создан, но он был обрезан. Напишу полный файл целиком — "
                + "это будет один большой standalone HTML со всеми компонентами: "
                + "процедурные рыбы с детальной анимацией, растения, камни, "
                + "пузырьки, каустика и управление камерой."),
            tool("write_file", "D357ED4C-A027-4203-BA3B-43AC9CAB3962",
                 "{\"path\":\"aquarium.html\"}"),
            .text("The file is getting truncated. I'll write the complete "
                + "standalone aquarium as a single comprehensive file. "
                + "Let me build it properly:"),
            tool("write_file", "A120D318-5EAC-49CA-9E31-E1A32F2AC494",
                 "{\"path\":\"aquarium.html\"}"),
            tool("run_command", "A15D17A7-8056-4190-B49B-66C452EE9526", ""),
            .text(realReportText()),
        ]
    }

    private func dbLikeMeta() -> [String: ToolResultMeta] {
        ["392F3ECE-AE45-4C87-9CB6-D0FBBC825858": ToolResultMeta(
            callID: "392F3ECE-AE45-4C87-9CB6-D0FBBC825858", hasStoredResult: true, length: 9),
         "7116B157-123C-44BF-8AE9-E3619EAF79D9": ToolResultMeta(
            callID: "7116B157-123C-44BF-8AE9-E3619EAF79D9", hasStoredResult: true, length: 38),
         "D357ED4C-A027-4203-BA3B-43AC9CAB3962": ToolResultMeta(
            callID: "D357ED4C-A027-4203-BA3B-43AC9CAB3962", hasStoredResult: true, length: 37),
         "A120D318-5EAC-49CA-9E31-E1A32F2AC494": ToolResultMeta(
            callID: "A120D318-5EAC-49CA-9E31-E1A32F2AC494", hasStoredResult: true, length: 37),
         "A15D17A7-8056-4190-B49B-66C452EE9526": ToolResultMeta(
            callID: "A15D17A7-8056-4190-B49B-66C452EE9526", hasStoredResult: true, length: 124)]
    }

    @Test("Сегменты lite-сообщения: tool-спойлеры не теряются")
    func liteSegmentsKeepToolSpoilers() {
        let segments = MessageContentSegment.build(
            from: MessageRowPartsLogic.displayParts(
                parts: MessageDisplayLogic.withoutImageParts(
                    MessageDisplayLogic.chatDisplayParts(dbLikeParts(lite: true))),
                content: realReportText()),
            toolResultMeta: dbLikeMeta())
        for (index, segment) in segments.enumerated() {
            print("SEG-DIAG[\(index)] \(segment.id)")
        }
        let toolGroups = segments.filter {
            if case .toolCalls = $0 { return true }; return false
        }
        #expect(toolGroups.count >= 3,
                "теряются спойлеры тулов: групп \(toolGroups.count) из \(segments.count)")
    }

    @Test("Генерация по частям: ранние текстовые части не ужимаются")
    func growingPartsKeepEarlyTextWide() throws {
        final class Model: ObservableObject {
            @Published var message: Message
            init(_ message: Message) { self.message = message }
        }
        let model = Model(assistant(""))
        let allParts = dbLikeParts(lite: false)
        let feed = ScrollView {
            LazyVStack(spacing: 16) {
                MessageRow(message: model.message,
                           projectRoot: "/Users/apple/projects/aqua_test_qwen4_35b_a3b",
                           sessionID: "gen-session", pairIndex: 0)
                    .equatable()
                    .id("gen-row")
            }
            .padding(.top, 16)
        }
        let (window, host) = makeWindow(feed, size: CGSize(width: 1100, height: 900))
        defer { close(window) }

        // Шаги генерации: части появляются по очереди, последняя растёт.
        for step in 0..<allParts.count {
            var message = assistant(realReportText())
            message.parts = Array(allParts.prefix(step + 1))
            message.isStreaming = step < allParts.count - 1
            message.isFinished = !message.isStreaming
            model.message = message
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            host.layoutSubtreeIfNeeded()
            for (index, textView) in textViews(in: host).enumerated() {
                print("GEN-DIAG step=\(step)[\(index)] frame=\(textView.frame.size) "
                    + "container=\(String(describing: textView.textContainer?.size.width)) "
                    + "line=\(widestLine(textView))")
            }
        }

        for textView in textViews(in: host) {
            #expect(textView.frame.width > 700,
                    "текстовая часть осталась на \(textView.frame.width) pt после генерации")
            #expect(widestLine(textView) > 600,
                    "текст завёрнут на \(widestLine(textView)) pt, frame \(textView.frame.width)")
        }
    }
}
