import SwiftUI

/// Модульная логика markdown-пузыря сообщения. Вынесена из
/// `MessageRowView` (была приватной функцией `markdownBubble`), чтобы её
/// можно было править и тестировать отдельно от вью, а саму вью —
/// переносить в другие места без привязки к конкретной строке чата.
package enum MessageRowMarkdownLogic {
    /// Фон пузыря markdown-контента по роли сообщения.
    ///
    /// Вход: `isUser` — true для сообщений пользователя.
    /// Выход: цвет фона (brand с прозрачностью — user, surface — остальные).
    /// Зависимости: `Color.mimo.brand`, `Color.mimo.surface`.
    /// - Input: `isUser` — Bool
    /// - Output: Color
    /// - What: Фон пузыря markdown-контента по роли сообщения.
    /// - Dependencies: `Color`, `Color.mimo`
    package static func bubbleBackground(isUser: Bool, appearance: PassiveRenderAppearance? = nil) -> Color {
        if let appearance {
            return isUser ? appearance.color(\.brand).opacity(0.2) : appearance.color(\.surface)
        }
        return isUser ? Color.mimo.brand.opacity(0.2) : Color.mimo.surface
    }

    /// Разрешение темы рендера: явный профиль побеждает системную схему.
    ///
    /// Вход: `explicit` — явно заданный профиль (nil = не задан);
    /// `systemIsLight` — текущая светлая/тёмная схема системы.
    /// Выход: true, если рендер должен использовать светлую палитру.
    /// Зависимости: нет (чистая функция).
    /// - Input: `explicit` — Bool?, `systemIsLight` — Bool
    /// - Output: Bool
    /// - What: Разрешение темы рендера: явный профиль побеждает системную схему.
    /// - Dependencies: нет
    package static func resolvedIsLight(explicit: Bool?, systemIsLight: Bool) -> Bool {
        explicit ?? systemIsLight
    }

    /// Разбиение текста ответа на сегменты (проза/код/картинки) — ровно
    /// то, что рендерит вью. Используется как fallback, когда готовые
    /// сегменты из кэша недоступны (нет сессии/номера пары).
    ///
    /// Вход: `text` — markdown-текст прозы сообщения.
    /// Выход: упорядоченный массив `MarkdownMediaSegment`.
    /// Зависимости: `MarkdownMediaSegmentLogic.segments`.
    package static func segments(from text: String) -> [MarkdownMediaSegment] {
        MarkdownMediaSegmentLogic.segments(from: text)
    }
}

/// Один markdown-пузырь сообщения: проза (selectable), фенс-код
/// (спойлер) и инлайн-картинки. Принимает УЖЕ разобранные сегменты —
/// их готовит `MessageRowView` из `RenderedMessageStore`, поэтому парсинг
/// не повторяется на каждый body-eval.
///
/// Вход: `segments` — сегменты текста; `isUser` — роль для фона;
/// `projectRoot` — корень проекта для путей; `isLightInterface` —
/// явный профиль темы (nil = системный).
/// Выход: пузырь с фоном и скруглением, как в чате.
/// Зависимости: `MessageRowMarkdownLogic`, `SelectableMarkdownTextView`,
/// `CodeBlockSpoilerView`, `MarkdownImageMessageView`.
package struct MessageRowMarkdownView: View {
    package let segments: [MarkdownMediaSegment]
    package var isUser: Bool = false
    package var projectRoot: String? = nil
    package var isLightInterface: Bool? = nil
    package var textPartID: String? = nil
    package var spoilers: ChatSpoilerStore? = nil
    package var appearance: PassiveRenderAppearance? = nil

    @Environment(\.colorScheme) private var colorScheme

    private var resolvedIsLight: Bool {
        appearance?.theme.isLight ?? MessageRowMarkdownLogic.resolvedIsLight(
            explicit: isLightInterface,
            systemIsLight: colorScheme == .light
        )
    }

    package var body: some View {
        // Пузырь ассистента всегда предлагает детям всю доступную ширину:
        // без этого VStack с shrink-wrap измерялась по самому узкому
        // сегменту, и текстовая поверхность застревала в промежуточной
        // ширине (owner report 2026-12-14). Пользовательский пузырь
        // по-прежнему обнимает текст у правого края.
        if isUser {
            bubble
        } else {
            bubble
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var bubble: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                switch segment {
                case .prose(let prose):
                    SelectableMarkdownTextView(
                        text: prose,
                        fontSize: 14,
                        projectRoot: projectRoot,
                        isLightInterface: resolvedIsLight,
                        prefersFullWidth: !isUser,
                        appearance: appearance
                    )
                case .code(let language, let code):
                    let spoilerID = textPartID.map {
                        CodeBlockSpoilerView.spoilerID(textPartID: $0, segmentIndex: index)
                    }
                    CodeBlockSpoilerView(language: language, code: code, spoilers: spoilers, spoilerID: spoilerID,
                                         appearance: appearance)
                        .id(spoilerID)
                case .image(let alt, let source):
                    MarkdownImageMessageView(
                        source: source,
                        alt: alt,
                        projectRoot: projectRoot
                    )
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(MessageRowMarkdownLogic.bubbleBackground(isUser: isUser, appearance: appearance))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
