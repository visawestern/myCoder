import CoreGraphics

/// Раскладка нижнего тулбара композера по доступной ширине (S11,
/// owner 2026-12-12): кнопки никогда не вылезают за границы карточки ни
/// на одном из трёх масштабов интерфейса (0,85 / 1,0 / 1,15).
///
/// Широко: у каждого текстового селекта своя метка, не шире потолка.
/// Тесно: второстепенные селекты (режим, доступ, маршрут, провайдер,
/// вариант) сворачиваются в иконки с подсказкой, модель сохраняет текст.
/// Совсем тесно: модель тоже сжимается, но сумма ширин не больше контейнера.
package struct ComposerToolbarLayout: Equatable {
    /// Потолок ширины второстепенного селекта.
    package let selectorWidth: CGFloat
    /// Потолок ширины селекта модели.
    package let modelWidth: CGFloat
    /// true — второстепенные селекты показаны только иконкой.
    package let compactSecondary: Bool

    package init(selectorWidth: CGFloat, modelWidth: CGFloat, compactSecondary: Bool) {
        self.selectorWidth = selectorWidth
        self.modelWidth = modelWidth
        self.compactSecondary = compactSecondary
    }

    /// Базовые размеры элементов при масштабе 1,0 (пункты).
    package static let plusWidth: CGFloat = 22
    package static let contextWidth: CGFloat = 36
    package static let parametersWidth: CGFloat = 28
    package static let sendWidth: CGFloat = 30
    package static let compactSelectorWidth: CGFloat = 34
    package static let minTextSelectorWidth: CGFloat = 72
    package static let minModelWidth: CGFloat = 48
    package static let spacerMin: CGFloat = 8
    package static let trailingInset: CGFloat = 4

    /// - Input: ширина тулбара, масштаб интерфейса, число второстепенных
    ///   селектов, есть ли кнопка параметров, идёт ли генерация (две кнопки
    ///   справа вместо одной).
    /// - Output: потолки ширин и признак свёрнутых селектов.
    /// - What: вычитает фиксированные части (плюс, контекст, параметры,
    ///   отправка/стоп, зазоры), остаток делит между селектами; если доля
    ///   меньше минимума метки — сворачивает второстепенные в иконки.
    ///   Ширина 0 (ещё не измерена) — широкий режим с потолками.
    /// - Dependencies: `InputLayout.composerSelectorMaxWidth`, `InputLayout.toolbarSpacing`.
    package static func make(containerWidth: CGFloat,
                     scale: CGFloat,
                     secondaryCount: Int,
                     hasParameters: Bool,
                     isLoading: Bool) -> ComposerToolbarLayout {
        let cap = InputLayout.composerSelectorMaxWidth * scale
        guard containerWidth > 0 else {
            return ComposerToolbarLayout(selectorWidth: cap, modelWidth: cap, compactSecondary: false)
        }
        let send = isLoading ? sendWidth * 2 + InputLayout.toolbarSpacing : sendWidth
        let fixedItems = 3 + (hasParameters ? 1 : 0)
        let gaps = CGFloat(fixedItems + secondaryCount + 1) * InputLayout.toolbarSpacing
        let fixed = (plusWidth + contextWidth + (hasParameters ? parametersWidth : 0) + send
                     + spacerMin + trailingInset) * scale + gaps
        let available = max(0, containerWidth - fixed)
        let share = available / CGFloat(secondaryCount + 1)
        if share >= minTextSelectorWidth * scale {
            let width = min(share, cap)
            return ComposerToolbarLayout(selectorWidth: width, modelWidth: width, compactSecondary: false)
        }
        let icons = CGFloat(secondaryCount) * compactSelectorWidth * scale
        let model = min(cap, max(available - icons, minModelWidth * scale))
        return ComposerToolbarLayout(selectorWidth: compactSelectorWidth * scale,
                                     modelWidth: model,
                                     compactSecondary: true)
    }

    /// - Input: ширина контейнера и масштаб, остальное как у `make`.
    /// - Output: суммарная ширина всех элементов при этой раскладке.
    /// - What: для тестов — проверка «ничего не вылезает за границы».
    /// - Dependencies: `make` (те же константы).
    package func totalWidth(scale: CGFloat, secondaryCount: Int, hasParameters: Bool, isLoading: Bool) -> CGFloat {
        let send = isLoading ? Self.sendWidth * 2 + InputLayout.toolbarSpacing : Self.sendWidth
        let fixedItems = 3 + (hasParameters ? 1 : 0)
        let gaps = CGFloat(fixedItems + secondaryCount + 1) * InputLayout.toolbarSpacing
        let fixed = (Self.plusWidth + Self.contextWidth + (hasParameters ? Self.parametersWidth : 0) + send
                     + Self.spacerMin + Self.trailingInset) * scale + gaps
        return fixed + CGFloat(secondaryCount) * selectorWidth + modelWidth
    }
}
