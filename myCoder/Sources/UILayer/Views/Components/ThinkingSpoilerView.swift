import SwiftUI

package struct ThinkingSpoilerView: View {
    /// Выборы пользователя по спойлерам окна (книга, п. 3.4); nil — без памяти
    /// (вью вне окна приложения).
    private let spoilers: ChatSpoilerStore?
    package let reasoning: String
    package let duration: TimeInterval?
    package let isThinking: Bool
    /// Стабильный ключ выбора пользователя (сообщение + сегмент).
    package let spoilerID: String
    /// Догрузка тяжёлых частей сообщения (reasoning скрыт до раскрытия).
    package var onExpand: (() -> Void)?
    @State private var isExpanded: Bool

    /// - Input: `reasoning` — текст рассуждения; `duration` — длительность
    ///   или nil; `isThinking` — идёт ли стрим рассуждения; `spoilerID` —
    ///   стабильный ключ выбора пользователя.
    /// - Output: вью спойлера; начальное раскрытие — из `ChatSpoilerStore`.
    /// - What: нетронутый спойлер при стриме раскрыт (рассуждение пишется
    ///   на глазах), в истории закрыт; выбор пользователя — из store.
    /// - Dependencies: `ChatSpoilerStore`.
    package init(
        reasoning: String,
        duration: TimeInterval?,
        isThinking: Bool,
        spoilerID: String = "thinking-standalone",
        onExpand: (() -> Void)? = nil,
        spoilers: ChatSpoilerStore? = nil
    ) {
        self.spoilers = spoilers
        self.reasoning = ToolProtocolStripping.stripMiniMaxTokens(reasoning)
        self.duration = duration
        self.isThinking = isThinking
        self.spoilerID = spoilerID
        self.onExpand = onExpand
        // Нетронутый спойлер при стриме раскрыт (рассуждение пишется
        // на глазах), в истории закрыт; выбор пользователя — из store.
        _isExpanded = State(initialValue: ChatSpoilerStateLogic.isExpanded(
            userValue: spoilers?.userValue(for: spoilerID),
            isActiveDefault: isThinking
        ))
    }

    /// Раскрытый спойлер с ещё не догруженным текстом просит части сразу:
    /// выбор пользователя живёт в store между запусками, и после перезапуска
    /// спойлер открывается пустым без этого запроса.
    private var needsHydrationOnAppear: Bool {
        isExpanded && reasoning.isEmpty && onExpand != nil
    }

    private var canExpand: Bool {
        // Пустой reasoning при включённой догрузке всё равно раскрывается:
        // нажатие просит части у хранилища (слоистая загрузка чата).
        !reasoning.isEmpty || onExpand != nil
    }

    /// Первая строка рассуждения для закрытой шапки.
    ///
    /// - Input: `reasoning` — свой текст (уже в памяти).
    /// - Output: первая непустая строка или nil.
    /// - What: только из уже загруженного текста, загрузку ради превью
    ///   не запускаем.
    /// - Dependencies: `SpoilerHeaderPreviewLogic`.
    private var headerPreview: String? {
        SpoilerHeaderPreviewLogic.firstLine(of: reasoning)
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: {
                guard canExpand else { return }
                if !isExpanded { onExpand?() }
                let newValue = !isExpanded
                spoilers?.setExpanded(newValue, spoilerID: spoilerID)
                withAnimation(SpoilerExpandLogic.animation) { isExpanded = newValue }
            }) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .interfaceFont(size: 10, weight: .semibold)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .opacity(canExpand ? 1 : 0)
                        .frame(width: 10)

                    if isThinking {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.7)
                    } else {
                        Image(systemName: "brain")
                            .interfaceFont(size: 11)
                    }

                    // Закрыт: название + первая строка до конца шапки.
                    // Открыт: только название (и длительность, как раньше).
                    Text(L.t(AppLocalizationKey.locThinking)
                        + SpoilerHeaderPreviewLogic.headerSuffix(
                            isExpanded: isExpanded, preview: headerPreview))
                        .interfaceFont(size: 12, weight: .medium)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)

                    if let duration = duration, !isThinking, isExpanded {
                        Text(String(format: "%.1fs", duration))
                            .interfaceFont(size: 10)
                            .foregroundColor(Color.mimo.textMuted.opacity(0.6))
                    }

                    Spacer(minLength: 0)
                }
                .foregroundColor(Color.mimo.thinking)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(HandCursorButtonStyle())
            .disabled(!canExpand && !isThinking)

            // Закрытый спойлер не рендерит тело вовсе: ни парсинга
            // markdown, ни 4-строчного среза (owner report 2026-12-06).
            if canExpand, isExpanded {
                MarkdownText(text: reasoning, fontSize: 12, textColor: Color.mimo.thinking)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.top, 2)
                    .padding(.bottom, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color.mimo.thinking.opacity(0.06))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.mimo.thinking.opacity(0.35), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .animation(SpoilerExpandLogic.animation, value: isExpanded)
        .onAppear {
            // Раскрытый ранее спойлер после перезапуска пуст: просим части.
            if needsHydrationOnAppear { onExpand?() }
        }
        .onChange(of: isThinking) { _, thinking in
            // Нетронутый следует за стримом; тронутый пользователем —
            // остаётся как он решил: сам не закрывается и не открывается.
            // Только при реальной смене — иначе лишние инвалидации циклами.
            if spoilers?.userValue(for: spoilerID) == nil,
               isExpanded != thinking {
                isExpanded = thinking
            }
        }
    }
}

