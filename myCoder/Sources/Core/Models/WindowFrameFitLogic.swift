import CoreGraphics

/// Приведение восстановленного frame окна к видимой области экрана.
///
/// Зачем: SwiftUI/AppKit восстанавливает сохранённый frame как есть. Если окно
/// сохранилось шире экрана (например, из-за intrinsic-ширины длинной метки в
/// композере), macOS центрирует его, и оба сайдбара уходят за края дисплея
/// (живой прогон 2026-11-21: обрезаны левый сайдбар, правый сайдбар и блок
/// «Цель»). Логика чистая и не знает про AppKit — её проверяют тесты, а
/// `MyCoderAppDelegate` применяет результат к настоящему `NSWindow`.
///
/// Правила:
/// - frame уже влезает — возвращается байт-в-байт как есть (позиция
///   пользователя не трогается);
/// - frame больше экрана — ужимается до размера видимой области;
/// - frame влезает по размеру, но свисает за край — сдвигается внутрь;
/// - окно никогда не увеличивается;
/// - при неизвестной/пустой видимой области frame не меняется.
package enum WindowFrameFitLogic {

    /// Влезает ли frame целиком в видимую область.
    ///
    /// Вход: frame окна и видимая область экрана (`NSScreen.visibleFrame`).
    /// Выход: `true`, если frame полностью внутри и не больше области.
    /// - What: предикат для `fits`/`needsFit` и мультиэкранной подгонки.
    /// Зависимости: только `CoreGraphics`.
    package static func fits(_ frame: CGRect, visible: CGRect) -> Bool {
        guard isUsable(visible) else { return false }
        return frame.minX >= visible.minX
            && frame.minY >= visible.minY
            && frame.maxX <= visible.maxX
            && frame.maxY <= visible.maxY
    }

    /// Нужно ли править frame (обратное к `fits`, но `false` при неизвестном
    /// экране — тогда трогать окно нельзя).
    ///
    /// Вход: frame окна и видимая область экрана.
    /// Выход: `true`, если frame надо привести к области.
    /// Зависимости: `fits`.
    /// - Input: `frame` — CGRect, `visible` — CGRect
    /// - Output: Bool
    /// - What: Нужно ли править frame (обратное к `fits`, но `false` при неизвестном экране — тогда трогать окно нельзя).
    /// - Dependencies: `CGRect`
    package static func needsFit(_ frame: CGRect, visible: CGRect) -> Bool {
        guard isUsable(visible) else { return false }
        return !fits(frame, visible: visible)
    }

    /// Ужимает и/или сдвигает frame так, чтобы он целиком лежал в `visible`.
    ///
    /// Вход: frame окна и видимая область экрана.
    /// Выход: frame, который помещается в область; исходный frame, если
    /// область неизвестна (нулевая/отрицательная).
    /// Зависимости: только `CoreGraphics`.
    package static func fit(_ frame: CGRect, visible: CGRect) -> CGRect {
        guard isUsable(visible) else { return frame }

        let width = min(frame.width, visible.width)
        let height = min(frame.height, visible.height)

        let maxX = visible.maxX - width
        let maxY = visible.maxY - height
        let x = min(max(frame.minX, visible.minX), maxX)
        let y = min(max(frame.minY, visible.minY), maxY)

        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Подгонка под набор экранов: окно, целиком влезающее хотя бы на один
    /// экран или намеренно растянутое на несколько, не трогается; иначе
    /// ужимается/сдвигается в первый пересекающийся экран (или главный).
    ///
    /// Вход: frame окна и видимые области всех экранов.
    /// Выход: исходный frame, если он уже допустим, иначе подогнанный.
    /// Зависимости: `fits`, `fit`.
    /// - Input: `frame` — CGRect, `visibles` — [CGRect]
    /// - Output: CGRect
    /// - What: Подгонка под набор экранов: окно, целиком влезающее хотя бы на один экран или намеренно растянутое на несколько, не трогается; иначе ужимается/сдвигается в первый пересекающийся экран (или главный).
    /// - Dependencies: `CGRect`
    package static func fittedFrame(_ frame: CGRect, visibles: [CGRect]) -> CGRect {
        let usable = visibles.filter(isUsable)
        guard let first = usable.first else { return frame }
        if usable.contains(where: { fits(frame, visible: $0) }) { return frame }
        let intersecting = usable.filter { frame.intersects($0) }
        if intersecting.count > 1 { return frame }
        return fit(frame, visible: intersecting.first ?? first)
    }

    /// Экран известен и имеет положительные размеры.
    /// - Input: `visible` — CGRect
    /// - Output: Bool
    /// - What: Экран известен и имеет положительные размеры.
    /// - Dependencies: `CGRect`
    private static func isUsable(_ visible: CGRect) -> Bool {
        visible.width > 0 && visible.height > 0
    }
}
