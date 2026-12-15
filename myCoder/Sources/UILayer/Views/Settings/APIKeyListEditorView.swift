import SwiftUI

/// Список API-ключей провайдера: одно поле на ключ, кнопка «+» добавляет
/// пустое поле, корзина удаляет. Первое поле — основной ключ провайдера,
/// остальные — резервные (пул).
///
/// Модуль не знает о хранилище: он только показывает и меняет массив строк
/// и сообщает о каждом изменении через `onCommit`. Чистая логика
/// (сборка/разбор списка, трим, дедупликация) живёт в
/// `ProviderAPIKeyListLogic` и покрыта тестами.
///
/// Входы: `$keys` — массив строк полей; `onCommit` — сохранение.
/// Выходы: изменённый массив; вызов `onCommit` после каждого изменения.
/// Зависимости: только SwiftUI и локализация `AppLocalizationKey`.
package struct APIKeyListEditorView: View {
    /// Строки полей; первая — основной ключ.
    @Binding package var keys: [String]
    /// Сохранение после изменения (коммит draft'а провайдера).
    package var onCommit: () -> Void = {}

    package var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(keys.indices, id: \.self) { index in
                HStack(spacing: 6) {
                    TextField(L.t(AppLocalizationKey.locAPIKeyPlaceholder), text: field(index))
                        .textFieldStyle(.plain)
                        .interfaceFont(size: 11, design: .monospaced)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .background(Color.mimo.background)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.mimo.border, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .onSubmit(onCommit)
                        // Сохранение при любом изменении текста, а не только
                        // по Enter: иначе потеря фокуса теряла бы ввод.
                        .onChange(of: field(index).wrappedValue) { _, _ in
                            onCommit()
                        }

                    Button(role: .destructive) {
                        guard keys.indices.contains(index) else { return }
                        keys.remove(at: index)
                        onCommit()
                    } label: {
                        Image(systemName: "trash")
                            .interfaceFont(size: 10)
                            .foregroundColor(Color.mimo.error)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(HandCursorButtonStyle())
                    .help(L.t(AppLocalizationKey.locAPIKeyRemove))
                }
            }

            Button {
                keys.append("")
                onCommit()
            } label: {
                Label(L.t(AppLocalizationKey.locAPIKeyAdd), systemImage: "plus")
                    .interfaceFont(size: 11, weight: .medium)
                    .foregroundColor(Color.mimo.brand)
            }
            .buttonStyle(HandCursorButtonStyle())
        }
    }

    /// - Input: row index.
    /// - Output: a binding to that key that stays safe after a removal.
    /// - What: after `remove(at:)` SwiftUI may still render the removed
    ///   row once; `$keys[index]` then crashed with "index out of range"
    ///   (audit 2026-12-11, F36). Out of range reads "" and writes nothing.
    /// - Dependencies: `keys`.
    private func field(_ index: Int) -> Binding<String> {
        Binding(
            get: { keys.indices.contains(index) ? keys[index] : "" },
            set: { newValue in
                if keys.indices.contains(index) { keys[index] = newValue }
            }
        )
    }
}
