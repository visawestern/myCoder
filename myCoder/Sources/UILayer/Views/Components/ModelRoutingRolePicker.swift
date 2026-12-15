import SwiftUI

/// Выбор модели для одной роли (S12, owner 2026-12-12).
///
/// Зачем: раньше у каждой из девяти ролей было вложенное меню со ВСЕМИ
/// моделями ВСЕХ провайдеров. AppKit строит такие меню целиком при показе
/// панели — тысячи пунктов, поэтому список открывался секундами. Теперь
/// у роли только кнопка; список строится лениво (`LazyVStack`) и только
/// когда открыт, с поиском.
package struct ModelRoutingRolePicker: View {
    package let role: ModelRole
    /// Явное назначение роли; nil — роль на основной модели.
    package let override: ModelAssignment?
    package let primary: ModelAssignment
    package let available: [String: [String]]
    package let providerNames: [String: String]
    package let onSelect: (ModelAssignment?) -> Void

    @State private var isOpen = false
    @State private var query = ""

    package var body: some View {
        Button {
            isOpen.toggle()
        } label: {
            HStack(spacing: 3) {
                Text(label)
                    .interfaceFont(size: 10)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.up.chevron.down")
                    .interfaceFont(size: 7, weight: .semibold)
            }
            .foregroundColor(override == nil ? Color.mimo.textMuted : Color.mimo.textPrimary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .frame(maxWidth: 170, alignment: .trailing)
            .background(RoundedRectangle(cornerRadius: 5)
                .stroke(Color.mimo.textMuted.opacity(0.4), lineWidth: 0.5))
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(label)
        .popover(isPresented: $isOpen, arrowEdge: .trailing) {
            list
        }
    }

    /// «Провайдер · модель» или «основная · …» для роли без назначения.
    private var label: String {
        if let override {
            return ModelRoutingPanelLogic.assignmentLabel(override, names: providerNames)
        }
        let main = ModelRoutingPanelLogic.assignmentLabel(primary, names: providerNames)
        return main.isEmpty ? L.t("Select…") : L.t("main · %@", main)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(L.t("Search models"), text: $query)
                .textFieldStyle(.roundedBorder)
                .interfaceFont(size: 11)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    row(title: L.t("Main model (%@)",
                                   ModelRoutingPanelLogic.assignmentLabel(primary, names: providerNames)),
                        selected: override == nil) {
                        onSelect(nil)
                    }
                    let catalog = ModelRoutingPanelLogic.filteredCatalog(available, names: providerNames, query: query)
                    if catalog.isEmpty {
                        Text(L.t("No models found"))
                            .interfaceFont(size: 10)
                            .foregroundColor(Color.mimo.textMuted)
                            .padding(6)
                    }
                    ForEach(catalog) { group in
                        Text(ModelRoutingPanelLogic.providerName(group.providerID, names: providerNames))
                            .interfaceFont(size: 9, weight: .semibold)
                            .foregroundColor(Color.mimo.textMuted)
                            .padding(.top, 6)
                            .padding(.horizontal, 6)
                        ForEach(group.models, id: \.self) { modelID in
                            row(title: modelID,
                                selected: override?.providerID == group.providerID && override?.modelID == modelID) {
                                onSelect(ModelAssignment(
                                    providerID: group.providerID,
                                    modelID: modelID,
                                    parameters: ModelCallParametersStore.parameters(for: modelID)
                                ))
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 300)
        }
        .padding(8)
        .frame(width: 300)
        .background(Color.mimo.background)
    }

    /// - Input: подпись, выбран ли пункт, действие.
    /// - Output: строка списка моделей.
    /// - What: выбор закрывает список.
    /// - Dependencies: `HandCursorButtonStyle`.
    private func row(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            isOpen = false
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .interfaceFont(size: 9, weight: .semibold)
                    .opacity(selected ? 1 : 0)
                Text(title)
                    .interfaceFont(size: 11)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .foregroundColor(selected ? Color.mimo.brand : Color.mimo.textPrimary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(HandCursorButtonStyle())
    }
}
