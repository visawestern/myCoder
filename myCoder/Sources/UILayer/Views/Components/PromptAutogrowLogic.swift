import AppKit

/// Высота авторастущего поля ввода сообщения.
///
/// Высота считается здесь, в чистой функции, а не внутри `NSViewRepresentable`:
/// AppKit-слой не имеет права менять собственный frame — иначе его правки
/// дерутся с layout-циклом SwiftUI. Живой дефект 2026-12-05: поле залипало на
/// двух строках (`minHeight`), text view рос и прокручивался к каретке, а
/// карточка «дёргалась» на каждом символе.
package enum PromptAutogrowLogic {

    /// - Input: `usedHeight` — высота набранного текста; `pointSize` — кегль.
    /// - Output: высота в пределах `[minHeight, maxHeight]`, не меньше строки.
    /// - What: +4 pt — запас под descender и курсор; `pointSize * 1.25` не
    ///   даёт схлопнуть поле ниже одной строки при пустом тексте.
    /// - Dependencies: только CoreGraphics-арифметика, чистая функция.
    package static func clampedHeight(usedHeight: CGFloat, pointSize: CGFloat,
                              minHeight: CGFloat, maxHeight: CGFloat) -> CGFloat {
        let layoutHeight = max(usedHeight + 4, pointSize * 1.25)
        let ceiling = max(maxHeight, minHeight)
        return min(max(layoutHeight, minHeight), ceiling)
    }

    /// Высота поля для текста при заданной ширине.
    ///
    /// - Input: `text` — содержимое поля; `width` — доступная ширина контента
    ///   (та же, что получит text view); `fontSize` — кегль поля; границы.
    /// - Output: высота с переносами, зажатая в границы.
    /// - What: измеряет тот же системный шрифт и ту же ширину, что у text view;
    ///   перевод строки в конце учитывается как отдельная видимая строка.
    /// - Dependencies: AppKit (`NSFont`, `NSAttributedString.boundingRect`),
    ///   `clampedHeight`.
    package static func height(text: String, width: CGFloat, fontSize: CGFloat,
                       minHeight: CGFloat, maxHeight: CGFloat) -> CGFloat {
        guard width > 0 else { return minHeight }
        let font = NSFont.systemFont(ofSize: fontSize)
        let measured = NSAttributedString(string: text, attributes: [.font: font])
            .boundingRect(
                with: NSSize(width: width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            .height
        return clampedHeight(usedHeight: ceil(measured), pointSize: font.pointSize,
                             minHeight: minHeight, maxHeight: maxHeight)
    }
}
