import SwiftUI

/// «Хакерская консоль» одного чата (owner request 2026-12-14): журнал
/// действий генерации со звёздочки рядом с «Генерация». Фильтр по
/// подстроке, кнопка «Сброс», БЕЗ автоскролла — новые записи не дёргают
/// список, пока пользователь его читает.
package struct GenerationLogView: View {
    package let sessionID: String

    @ObservedObject private var store = GenerationLogStore.shared
    @State private var filterText = ""
    @Environment(\.dismiss) private var dismiss

    private var visibleEntries: [GenerationLogEntry] {
        GenerationLogLogic.filtered(
            store.entries(sessionID: sessionID), query: filterText)
    }

    package var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sparkle")
                    .foregroundColor(Color.mimo.brand)
                Text(L.t("Generation log"))
                    .interfaceFont(size: 13, weight: .semibold)
                    .foregroundColor(Color.mimo.textPrimary)
                Spacer()
                Text("\(store.entries(sessionID: sessionID).count)")
                    .interfaceFont(size: 11, design: .monospaced)
                    .foregroundColor(Color.mimo.textMuted)
                Button(L.t("Clear")) {
                    store.clear(sessionID: sessionID)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .interfaceFont(size: 11, weight: .semibold)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(L.t("Close"))
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("generationLogClose")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            TextField(L.t("Filter…"), text: $filterText)
                .textFieldStyle(.roundedBorder)
                .interfaceFont(size: 12, design: .monospaced)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)

            Divider()

            if visibleEntries.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "sparkle.magnifyingglass")
                        .foregroundColor(Color.mimo.textMuted)
                    Text(L.t("No events"))
                        .interfaceFont(size: 12)
                        .foregroundColor(Color.mimo.textMuted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Обычный List без единой команды скролла: автоскролла нет.
                List(visibleEntries) { entry in
                    HStack(alignment: .top, spacing: 8) {
                        Text(GenerationLogLogic.stamp(entry.date))
                            .interfaceFont(size: 11, design: .monospaced)
                            .foregroundColor(Color.mimo.textMuted)
                            .lineLimit(1)
                        Text(entry.displayText)
                            .interfaceFont(size: 11, design: .monospaced)
                            .foregroundColor(Color.mimo.textPrimary)
                            .textSelection(.enabled)
                    }
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
            }
        }
        .frame(width: 640, height: 460)
        .background(Color.mimo.surface)
    }
}
