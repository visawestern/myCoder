import Testing
import Foundation
@testable import myCoder

/// TDD для расширения курсорных прямоугольников «пальца». Rect'ы ссылок из
/// TextKit покрывают ровно глифы; между/по краям глифов остаются зазоры, где
/// AppKit рисует текстовый курсор — отсюда мерцание «то палец, то текст».
/// Расширение + кламппинг к bounds убирает зазоры.
struct CursorRectGeometryTests {

    @Test("Расширение добавляет отступ со всех сторон")
    func expandsOnAllSides() {
        let bounds = NSRect(x: 0, y: 0, width: 200, height: 100)
        let result = CursorRectGeometry.expanded(
            NSRect(x: 10, y: 20, width: 30, height: 12),
            by: 2,
            within: bounds
        )
        #expect(result.origin.x == 8)
        #expect(result.origin.y == 18)
        #expect(result.width == 34)
        #expect(result.height == 16)
    }

    @Test("Результат обрезается по границам bounds")
    func clampsToBounds() {
        let bounds = NSRect(x: 0, y: 0, width: 100, height: 50)
        let result = CursorRectGeometry.expanded(
            NSRect(x: -5, y: -5, width: 10, height: 10),
            by: 3,
            within: bounds
        )
        #expect(result == NSRect(x: 0, y: 0, width: 8, height: 8))
    }

    @Test("Нулевой отступ не меняет прямоугольник")
    func zeroInsetIsIdentity() {
        let bounds = NSRect(x: 0, y: 0, width: 100, height: 100)
        let rect = NSRect(x: 5, y: 5, width: 20, height: 20)
        #expect(CursorRectGeometry.expanded(rect, by: 0, within: bounds) == rect)
    }
}
