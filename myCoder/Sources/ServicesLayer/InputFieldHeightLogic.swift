import CoreGraphics

import MyCoderCore
import MyCoderStorage
package enum InputFieldHeightLogic {
    /// - Input: `text`.
    /// - Output: число строк, минимум 1.
    /// - What: считает переводы строк.
    /// - Dependencies: нет.
    package static func lineCount(for text: String) -> Int {
        if text.isEmpty { return 1 }
        return text.components(separatedBy: "\n").count
    }

    /// - Input: текст, шрифт, мин/макс высота, отступ.
    /// - Output: высота поля ввода в заданных границах.
    /// - What: оценивает высоту по числу строк и зажимает в min...max.
    /// - Dependencies: `lineCount`.
    package static func preferredHeight(
        text: String,
        fontSize: CGFloat,
        minHeight: CGFloat,
        maxHeight: CGFloat,
        verticalPadding: CGFloat = 4
    ) -> CGFloat {
        let lines = lineCount(for: text)
        let lineHeight = fontSize * 1.25
        let content = CGFloat(lines) * lineHeight + verticalPadding
        return min(max(ceil(content), minHeight), maxHeight)
    }
}
