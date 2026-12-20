import AppKit
import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Пул готовых `PathClickTextView` с сохранённой TextKit-раскладкой:
/// при пересоздании строки view берётся из пула, а не создаётся заново.
/// Защита от повторного родительства: в пул/из пула не попадают view,
/// у которых есть superview/window.
@MainActor
@Suite("RenderedTextViewPool: пул текстовых view", .serialized)
struct RenderedTextViewPoolTests {

    /// Свой пул на тест (книга, п. 3.4): счётчики не делятся с соседями.
    private let pool: RenderedTextViewPool

    /// - Input: нет.
    /// - Output: suite с пустым собственным пулом.
    /// - What: соседние suites не трогают этот пул.
    /// - Dependencies: `RenderedTextViewPool`.
    init() {
        pool = RenderedTextViewPool()
    }

    private func key(text: String = "hello") -> MarkdownAttributedStringBuilder.RenderKey {
        MarkdownAttributedStringBuilder.key(
            text: text,
            fontSize: 14,
            textColor: .black,
            projectRoot: nil,
            codeSettings: .default,
            isLightInterface: true
        )
    }

    @Test("Пустой пул возвращает nil")
    func emptyPoolReturnsNil() {
        #expect(pool.dequeue(key: key()) == nil)
    }

    @Test("Возвращённый view отдаётся снова (тот же экземпляр)")
    func enqueueThenDequeueReturnsSameView() {
        // Сверяем дельту вокруг пары enqueue/dequeue.
        let beforeReturns = pool.returns
        let beforeDequeues = pool.dequeues
        let view = PathClickTextView()
        let k = key()
        pool.enqueue(view, key: k)
        let out = pool.dequeue(key: k)
        #expect(out === view)
        #expect(pool.returns - beforeReturns == 1)
        #expect(pool.dequeues - beforeDequeues == 1)
    }

    @Test("View с родителем не возвращается в пул и не выдаётся")
    func managedViewsAreSkipped() {
        let view = PathClickTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        let container = NSView(frame: view.frame)
        container.addSubview(view)
        #expect(view.superview === container)

        let k = key()
        pool.enqueue(view, key: k)
        #expect(pool.discards >= 1)
        #expect(pool.dequeue(key: k) == nil)
    }

    @Test("Ключи (профили рендера) независимы")
    func keysAreIndependent() {
        let k1 = key(text: "one")
        let k2 = key(text: "two")
        let view = PathClickTextView()
        pool.enqueue(view, key: k1)
        #expect(pool.dequeue(key: k2) == nil)
        #expect(pool.dequeue(key: k1) === view)
    }

    @Test("Повторные возвраты накапливают несколько view одного ключа")
    func multipleReturnsStackUp() {
        let k = key()
        let v1 = PathClickTextView()
        let v2 = PathClickTextView()
        pool.enqueue(v1, key: k)
        pool.enqueue(v2, key: k)
        guard let first = pool.dequeue(key: k),
              let second = pool.dequeue(key: k) else {
            Issue.record("ожидались два view из пула")
            return
        }
        #expect(Set([ObjectIdentifier(first), ObjectIdentifier(second)])
            == Set([ObjectIdentifier(v1), ObjectIdentifier(v2)]))
        #expect(pool.dequeue(key: k) == nil)
    }

    @Test("reset очищает пул и счётчики")
    func resetClearsEverything() {
        let k = key()
        pool.enqueue(PathClickTextView(), key: k)
        pool.reset()
        #expect(pool.dequeue(key: k) == nil)
        #expect(pool.returns == 0)
        #expect(pool.dequeues == 0)
        #expect(pool.discards == 0)
    }

    @Test("Лимит пула: сверх maxCachedViews вытесняется самый старый view")
    func evictionCapsPoolSize() {
        let limit = RenderedTextViewPool.maxCachedViews
        // Заполняем пул до лимита разными ключами.
        for i in 0..<limit {
            let view = PathClickTextView()
            pool.enqueue(view, key: key(text: "k\(i)"))
        }
        // Ещё один возврат — должен вытеснить самый старый view.
        let extra = PathClickTextView()
        pool.enqueue(extra, key: key(text: "extra"))

        // Самый старый ключ ("k0") больше не отдаёт свой view.
        #expect(pool.dequeue(key: key(text: "k0")) == nil)
        // Новый view в пуле.
        #expect(pool.dequeue(key: key(text: "extra")) === extra)
        // Оставшиеся ключи (кроме k0) живы.
        #expect(pool.dequeue(key: key(text: "k1")) != nil)
    }
}
