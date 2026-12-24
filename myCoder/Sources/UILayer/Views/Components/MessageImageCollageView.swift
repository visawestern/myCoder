import SwiftUI

/// Коллаж картинок одного сообщения (C5).
///
/// Одна картинка остаётся обычным предпросмотром, две рисуются парой, три и
/// больше — большая картинка слева + колонка миниатюр справа. Лишние
/// миниатюры сворачиваются в счётчик `+N` на последней плитке, поэтому
/// сообщение с семью вложениями больше не растягивается на семь экранов.
package struct MessageImageCollageView: View {
    package let images: [ClipboardImage]

    package var browserScreenshots = false
    private let totalImageCount: Int

    /// Existing callers with the complete image array retain their behavior.
    package init(images: [ClipboardImage], browserScreenshots: Bool = false) {
        self.images = images
        self.browserScreenshots = browserScreenshots
        self.totalImageCount = images.count
    }

    /// Only the tiles from this trusted display projection are needed to paint
    /// the collage. The complete count keeps the same +N badge.
    package init(projection: MessageImageCollageProjection, browserScreenshots: Bool = false) {
        self.images = projection.visibleImages
        self.browserScreenshots = browserScreenshots
        self.totalImageCount = projection.totalImageCount
    }

    private var scale: CGFloat { browserScreenshots ? 0.5 : 1 }
    private var spacing: CGFloat { 6 * scale }
    private var featuredSize: CGSize { CGSize(width: 210 * scale, height: 204 * scale) }
    private var sideSize: CGSize { CGSize(width: 64 * scale, height: 64 * scale) }
    private var pairSize: CGSize { CGSize(width: 150 * scale, height: 120 * scale) }

    private var layout: MessageImageCollageLayout {
        MessageImageCollageLogic.layout(imageCount: totalImageCount)
    }

    package var body: some View {
        switch layout {
        case .empty:
            EmptyView()
        case .single:
            TappableChatImage(image: images[0], maxWidth: 300 * scale, maxHeight: 200 * scale)
        case .pair:
            HStack(spacing: spacing) {
                TappableChatImage(image: images[0], fixedSize: pairSize)
                TappableChatImage(image: images[1], fixedSize: pairSize)
            }
        case .featured(let sideCount, let hiddenCount):
            HStack(alignment: .top, spacing: spacing) {
                featuredTile(hiddenCount: sideCount == 0 ? hiddenCount : 0)
                if sideCount > 0 {
                    VStack(spacing: spacing) {
                        ForEach(0..<sideCount, id: \.self) { index in
                            sideTile(
                                image: images[index + 1],
                                hiddenCount: index == sideCount - 1 ? hiddenCount : 0
                            )
                        }
                    }
                }
            }
        }
    }

    /// Большая картинка коллажа.
    ///
    /// Вход: `hiddenCount` — сколько картинок свернуть в счётчик поверх
    /// большой (используется только когда боковая колонка отключена).
    /// Выход: плитка с картинкой и, при необходимости, затемнением `+N`.
    /// Зависимости: `TappableChatImage`.
    @ViewBuilder
    /// - Input: `hiddenCount` — Int
    /// - Output: some View
    /// - What: Большая картинка коллажа.
    /// - Dependencies: `View`, `ZStack`, `TappableChatImage`
    private func featuredTile(hiddenCount: Int) -> some View {
        ZStack {
            TappableChatImage(image: images[0], fixedSize: featuredSize)
            if hiddenCount > 0 {
                overflowBadge(count: hiddenCount, size: featuredSize, cornerRadius: 8)
            }
        }
    }

    /// Миниатюра боковой колонки.
    ///
    /// Вход: `image` — картинка; `hiddenCount` — сколько вложений скрыто
    /// (рисуется затемнением `+N` поверх последней миниатюры).
    /// Выход: плитка миниатюры.
    /// Зависимости: `TappableChatImage`.
    @ViewBuilder
    /// - Input: `image` — ClipboardImage, `hiddenCount` — Int
    /// - Output: some View
    /// - What: Миниатюра боковой колонки.
    /// - Dependencies: `ClipboardImage`, `View`, `ZStack`, `TappableChatImage`
    private func sideTile(image: ClipboardImage, hiddenCount: Int) -> some View {
        ZStack {
            TappableChatImage(image: image, fixedSize: sideSize)
            if hiddenCount > 0 {
                overflowBadge(count: hiddenCount, size: sideSize, cornerRadius: 8)
            }
        }
    }

    /// Затемнение со счётчиком скрытых картинок.
    ///
    /// Вход: `count` — число скрытых; `size` — размер плитки; `cornerRadius`.
    /// Выход: полупрозрачный слой `+N`, не перехватывающий клик (клик
    /// открывает последнюю видимую картинку).
    /// Зависимости: `Color.mimo`.
    /// - Input: `count` — Int, `size` — CGSize, `cornerRadius` — CGFloat
    /// - Output: some View
    /// - What: Затемнение со счётчиком скрытых картинок.
    /// - Dependencies: `CGSize`, `View`, `ZStack`, `RoundedRectangle`, `Color.black`, `Text`
    private func overflowBadge(
        count: Int,
        size: CGSize,
        cornerRadius: CGFloat
    ) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(Color.black.opacity(0.6))
                .frame(width: size.width, height: size.height)
            Text("+\(count)")
                .interfaceFont(size: min(20, max(12, size.height / 4)), weight: .semibold)
                .foregroundColor(.white)
        }
        .allowsHitTesting(false)
    }
}
