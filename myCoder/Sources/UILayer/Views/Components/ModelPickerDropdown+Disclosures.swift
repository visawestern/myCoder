import SwiftUI

extension ModelPickerDropdown {
    /// - Input: ключ группы, префикс, число моделей.
    /// - Output: кнопка-заголовок группы.
    /// - What: раскрывает/сворачивает группу с анимацией.
    /// - Dependencies: `presentation`.
    func groupHeader(key: String, prefix: String?, count: Int) -> some View {
        let isExpanded = presentation.expandedGroups.contains(key)
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                presentation.toggleGroup(key)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .interfaceFont(size: 9, weight: .bold)
                    .foregroundColor(ink(\.brand, Color.mimo.brand))
                    .frame(width: 10)
                Image(systemName: "cube.fill")
                    .interfaceFont(size: 9)
                    .foregroundColor(ink(\.textMuted, Color.mimo.textMuted))
                Text(prefix ?? caption(.locAllModels))
                    .interfaceFont(size: 10, weight: .semibold, design: .monospaced)
                    .foregroundColor(ink(\.textSecondary, Color.mimo.textSecondary))
                Text(caption(.locModelsCount, count: count))
                    .interfaceFont(size: 9)
                    .foregroundColor(ink(\.textMuted, Color.mimo.textMuted))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ink(\.backgroundAlt, Color.mimo.backgroundAlt))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(HandCursorButtonStyle())
    }

    /// Второй уровень: семейство моделей внутри категории провайдера.
    /// По умолчанию закрыто — открытие родителя не раскрывает семейства.
    /// - Input: `key` — String, `family` — String, `count` — Int
    /// - Output: some View
    /// - What: Второй уровень: семейство моделей внутри категории провайдера. По умолчанию закрыто — открытие родителя не раскрывает семейства.
    /// - Dependencies: `View`, `Button`, `HStack`, `Image`, `Color.mimo`, `Text`
    func familyHeader(key: String, family: String, count: Int) -> some View {
        let isExpanded = presentation.expandedFamilies.contains(key)
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                presentation.toggleFamily(key)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .interfaceFont(size: 8, weight: .bold)
                    .foregroundColor(ink(\.textMuted, Color.mimo.textMuted))
                    .frame(width: 9)
                Text(family)
                    .interfaceFont(size: 10, weight: .medium, design: .monospaced)
                    .foregroundColor(ink(\.textSecondary, Color.mimo.textSecondary))
                Text("\(count)")
                    .interfaceFont(size: 8, weight: .medium, design: .monospaced)
                    .foregroundColor(ink(\.textMuted, Color.mimo.textMuted))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(ink(\.surface, Color.mimo.surface))
                    .clipShape(Capsule())
                Spacer(minLength: 0)
            }
            .padding(.leading, 18)
            .padding(.trailing, 6)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(HandCursorButtonStyle())
    }

}
