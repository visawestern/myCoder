import Foundation

import MyCoderCore
import MyCoderStorage
/// Devil's-advocate оценка качества: сравнение ожидаемого и фактического
/// результата по каждому пункту плана и требование >=95%.
package enum CEOAudit {
    /// Средний процент выполнения по пунктам.
    ///
    /// - Input:.items с ожиданием, фактом и оценкой 0...100.
    /// - Output: средний балл (пустой список — 0).
    /// - What: считает среднее арифметическое, не округляя вверх.
    /// - Dependencies:Foundation.
    package static func score(_ items: [CEOAuditItem]) -> Double {
        guard !items.isEmpty else { return 0 }
        return items.map(\.score).reduce(0, +) / Double(items.count)
    }

    /// Нужно ли улучшать результат.
    ///
    /// - Input: пункты аудита.
    /// - Output: true, если любой пункт или весь план ниже 95%.
    /// - What: не позволяет самоотчёту «готово» скрыть слабый пункт.
    /// - Dependencies:`score`.
    package static func needsImprovement(_ items: [CEOAuditItem]) -> Bool {
        score(items) < 95 || items.contains { $0.score < 95 }
    }

    /// Предложение лучшего варианта для конкретного слабого пункта.
    ///
    /// - Input: пункт аудита с ожидаемым и фактическим результатом.
    /// - Output: текст с ID пункта и расхождением.
    /// - What: указывает, что именно не совпало, не подменяя проверку.
    /// - Dependencies:Foundation.
    package static func alternative(for item: CEOAuditItem) -> String {
        "Improve \(item.id): expected \"\(item.expected)\", observed \"\(item.actual)\". " +
        "Propose a stricter alternative and re-check against the expected result."
    }
}
