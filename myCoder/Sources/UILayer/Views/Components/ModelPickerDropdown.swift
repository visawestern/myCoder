import SwiftUI

/// Custom model dropdown for the composer. Models are grouped by provider
/// prefix exactly like the settings model list, and every model carries a
/// second line with small capability badges and its context window.
package struct ModelPickerDropdown: View {
    @EnvironmentObject package var appState: AppState
    /// Модели внутренних запросов приложения (`@Observable`).
    private var internalStore: InternalModelStore { appState.environment.internalModels }
    @State var presentation = ModelDropdownPresentationState()

    private struct RevealInput: Equatable {
        let providerID: String
        let selected: String
        let models: [String]

        // Distinct provider/model bytes are distinct inventory visits.
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.providerID.utf8.elementsEqual(rhs.providerID.utf8)
                && lhs.selected.utf8.elementsEqual(rhs.selected.utf8)
                && lhs.models.count == rhs.models.count
                && zip(lhs.models, rhs.models).allSatisfy { $0.0.utf8.elementsEqual($0.1.utf8) }
        }
    }

    private var search: String { presentation.query(for: appState.selectedProviderID) }
    private var matching: [String] { ModelDropdownPresentationState.matching(models, query: search) }
    private var currentModel: String { appState.effectiveSelectedModel() }
    private var revealInput: RevealInput {
        RevealInput(providerID: appState.selectedProviderID, selected: currentModel, models: models)
    }

    private var models: [String] {
        appState.modelsForSelectedProvider
    }

    private var groups: [(prefix: String?, models: [String])] {
        ModelGroupingLogic.groupedModels(matching)
    }

    /// Flat list of headers and rows for the dropdown. A single flat list keeps
    /// EVERY row individually lazy: a nested `VStack` per group built all rows
    /// of that group at once, which froze the composer on large catalogs.
    private var dropdownItems: [ModelDropdownItem] {
        ModelDropdownItemsLogic.items(
            groups: groups,
            providerID: appState.selectedProviderID,
            expandedGroups: presentation.expandedGroups,
            expandedFamilies: presentation.expandedFamilies
        )
    }

    private var displayName: String? {
        ModelSelectionPresentationLogic.displayModel(
            selectedModel: appState.selectedModel,
            effectiveModel: appState.effectiveSelectedModel()
        )
    }

    private var selectedInternalRef: InternalModelRef? {
        let model = appState.effectiveSelectedModel()
        guard !appState.selectedProviderID.isEmpty, !model.isEmpty else { return nil }
        return InternalModelRef(providerID: appState.selectedProviderID, modelID: model)
    }

    private var selectedIsInternal: Bool {
        selectedInternalRef.map(internalStore.contains) ?? false
    }

    package var body: some View {
        Button {
            presentation.isPresented.toggle()
            revealSelection(revealInput)
        } label: {
            HStack(spacing: 4) {
                if selectedIsInternal {
                    Image(systemName: "brain.head.profile")
                        .interfaceFont(size: 9, weight: .semibold)
                        .foregroundColor(Color.mimo.brand)
                        .help(L.t(AppLocalizationKey.locInternalModelBadge))
                }
                Text(ComposerSelectorLabelLogic.truncateModel(displayName ?? L.t(AppLocalizationKey.locModelPlaceholder)))
                    .interfaceFont(size: 11)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .interfaceFont(size: 8, weight: .semibold)
            }
            .foregroundColor(displayName == nil ? Color.mimo.textMuted : Color.mimo.textSecondary)
            .composerChip()
        }
        .buttonStyle(HandCursorButtonStyle())
        .accessibilityIdentifier("composerModelChip")
        .accessibilityLabel(displayName ?? L.t(AppLocalizationKey.locModelPlaceholder))
        .help(displayName ?? L.t(AppLocalizationKey.locModelPlaceholder))
        .popover(isPresented: $presentation.isPresented, arrowEdge: .bottom) {
            dropdownContent
        }
    }

    /// - Input: Current provider, selection and inventory.
    /// - Output: Updated disclosure groups for the current search draft.
    /// - What: Recompute on opening or whenever the provider input changes.
    /// - Dependencies: ModelDropdownPresentationState.
    private func revealSelection(_ input: RevealInput) {
        presentation.refreshDisclosure(models: input.models, providerID: input.providerID, selected: input.selected)
    }

    private var searchBar: some View {
        let providerID = appState.selectedProviderID
        let query = Binding(
            get: { presentation.query(for: providerID) },
            set: { value in
                guard presentation.isPresented,
                      appState.selectedProviderID.utf8.elementsEqual(providerID.utf8) else { return }
                presentation.setQuery(value, providerID: providerID, selected: currentModel, models: models)
            }
        )
        return HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundColor(Color.mimo.textMuted)
            TextField(L.t(.locFilterModels), text: query)
                .textFieldStyle(.plain)
                .accessibilityIdentifier("composerModelSearch")
            if !search.isEmpty {
                Button { query.wrappedValue = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .help(L.t(.locClear))
                    .accessibilityLabel(L.t(.locClear))
            }
        }
        .interfaceFont(size: 12)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.mimo.subtleFill, in: RoundedRectangle(cornerRadius: 8))
        .padding(8)
    }

    private var modelList: some View {
        let disclosure = presentation
        let revision = disclosure.scrollRevision
        let input = revealInput
        let rows = dropdownItems
        let rowMeta = buildRowMetadata(for: matching)
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if matching.isEmpty {
                        Text(L.t(.locNoModelsMatchFilter)).padding(12)
                    }
                    ForEach(rows) { item in
                        switch item {
                        case .groupHeader(let key, let prefix, let count):
                            groupHeader(key: key, prefix: prefix, count: count)
                        case .familyHeader(let key, let family, let count):
                            familyHeader(key: key, family: family, count: count)
                        case .model(let modelID):
                            modelRow(modelID, rowMeta[modelID] ?? ModelPickerRowMetadata(),
                                     input: input,
                                     receipt: disclosure.rowReceipt(providerID: input.providerID, modelID: modelID))
                        }
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 320)
            .task(id: revision) {
                await Task.yield()
                guard !Task.isCancelled, presentation.isPresented,
                      presentation.scrollRevision == revision,
                      presentation.actionRevision == disclosure.actionRevision,
                      revealInput == input else { return }
                switch ModelDropdownPresentationState.scrollTarget(in: self.dropdownItems, selected: input.selected) {
                case .selected(let id): reader.scrollTo(id, anchor: .center)
                case .first(let id): reader.scrollTo(id, anchor: .top)
                case nil: break
                }
            }
        }
    }

    private var dropdownContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if appState.selectedProviderID.isEmpty {
                Text(L.t(AppLocalizationKey.locSelectProviderFirst))
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textMuted)
                    .padding(12)
            } else if models.isEmpty {
                Text(L.t(AppLocalizationKey.locModelsForThisProvider))
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textMuted)
                    .padding(12)
            } else {
                searchBar
                Divider()
                modelList
                Divider()
                Button {
                    presentation.isPresented = false
                    appState.showSettings = true
                    appState.settingsTab = .providers
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                            .interfaceFont(size: 10)
                        Text(L.t(AppLocalizationKey.locManageModels))
                            .interfaceFont(size: 11)
                        Spacer()
                    }
                    .foregroundColor(Color.mimo.brand)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HandCursorButtonStyle())
            }
        }
        .frame(width: 430)
        .background(Color.mimo.background)
        .onChange(of: revealInput) { _, input in revealSelection(input) }
    }

    /// - Input: id модели и метаданные строки.
    /// - Output: строка модели.
    /// - What: выбирает модель по нажатию и показывает бейджи и параметры.
    /// - Dependencies: `InternalModelRef`, `appState`, `ModelPickerRowMetadata`.
    private func modelRow(_ modelID: String, _ meta: ModelPickerRowMetadata, input: RevealInput,
                          receipt: ModelDropdownPresentationState.RowReceipt?) -> some View {
        let ref = InternalModelRef(providerID: input.providerID, modelID: modelID)
        return HStack(alignment: .top, spacing: 2) {
            Button {
                guard revealInput == input, let receipt, presentation.permitsRowAction(receipt,
                    providerID: appState.selectedProviderID, rows: dropdownItems) else { return }
                appState.selectModel(modelID)
                presentation.isPresented = false
            } label: {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: meta.isSelected ? "checkmark.circle.fill" : "circle")
                        .interfaceFont(size: 10)
                        .foregroundColor(meta.isSelected ? Color.mimo.brand : Color.mimo.textMuted.opacity(0.6))
                        .frame(width: 12)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            ModelPickerRowName(
                                name: ModelGroupingLogic.splitModelID(modelID).name,
                                isSelected: meta.isSelected,
                                foreground: meta.isSelected ? Color.mimo.brand : Color.mimo.textPrimary)
                            // Здоровье провайдера рядом с моделью (книга, п. 7.3).
                            ProviderHealthDot(
                                providerID: appState.selectedProviderID,
                                fallbackConnected: nil, language: appState.appLanguage, size: 6)
                        }
                        if meta.isInternal || !meta.badges.isEmpty || meta.context != nil {
                            HStack(spacing: 4) {
                                if meta.isInternal {
                                    internalBadge
                                }
                                ForEach(meta.badges) { badge in
                                    badgeView(badge)
                                }
                                if let context = meta.context {
                                    Text(ModelCapabilityLogic.contextLabel(for: context))
                                        .interfaceFont(size: 8, weight: .medium, design: .monospaced)
                                        .foregroundColor(Color.mimo.textMuted)
                                        .padding(.horizontal, 3)
                                        .padding(.vertical, 1)
                                        .background(Color.mimo.textMuted.opacity(0.12))
                                        .clipShape(RoundedRectangle(cornerRadius: 3))
                                        .help(L.t("Context window: %@", ModelCapabilityLogic.contextLabel(for: context)))
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(HandCursorButtonStyle())

            Button {
                guard revealInput == input, let receipt, presentation.permitsRowAction(receipt,
                    providerID: appState.selectedProviderID, rows: dropdownItems),
                    let current = buildRowMetadata(for: [modelID])[modelID],
                    current.canBeInternal, current.isInternal == meta.isInternal else { return }
                if meta.isInternal {
                    internalStore.remove(ref)
                } else {
                    internalStore.add(ref)
                }
            } label: {
                Image(systemName: "brain.head.profile")
                    .interfaceFont(size: 10, weight: .medium)
                    .foregroundColor(meta.isInternal ? Color.mimo.brand : Color.mimo.textMuted.opacity(0.55))
                    .frame(width: 20, height: 20)
                    .background(meta.isInternal ? Color.mimo.brand.opacity(0.12) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
            }
            .buttonStyle(HandCursorButtonStyle())
            .disabled(!meta.canBeInternal)
            .help(internalToggleHelp(isInternal: meta.isInternal, canBeInternal: meta.canBeInternal))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(meta.isSelected ? Color.mimo.brand.opacity(0.08) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    /// Everything a model row needs, computed once per dropdown open instead of
    /// per row per render. The old per-row path scanned every provider and
    /// re-decoded local provider configs from UserDefaults for each of
    /// thousands of rows — which froze the UI on large catalogs (user report
    /// 2026-11-12).

    /// - Input: id моделей.
    /// - Output: метаданные по каждой модели.
    /// - What: делегирует `ModelPickerRowMetadataBuilder`.
    /// - Dependencies: `ModelPickerRowMetadataBuilder`, `appState`.
    private func buildRowMetadata(for modelIDs: [String]) -> [String: ModelPickerRowMetadata] {
        ModelPickerRowMetadataBuilder.build(
            modelIDs: modelIDs,
            providerID: appState.selectedProviderID,
            selectedModel: appState.selectedModel,
            effectiveModel: appState.effectiveSelectedModel(),
            serverProviders: appState.serverProviders,
            isInternal: { modelID in
                internalStore.contains(InternalModelRef(
                    providerID: appState.selectedProviderID,
                    modelID: modelID
                ))
            },
            canBeInternalForProvider: ModelPickerRowMetadataBuilder.canBeInternalForProvider(
                providerID: appState.selectedProviderID,
                modelIDs: modelIDs,
                customProviders: appState.customProviders,
                localProviders: LocalProviderLogic.load(),
                serverProviders: appState.serverProviders
            )
        )
    }

    private var internalBadge: some View {
        HStack(spacing: 2) {
            Image(systemName: "brain.head.profile")
                .interfaceFont(size: 7, weight: .bold)
            Text(L.t(AppLocalizationKey.locInternalModelBadge))
                .interfaceFont(size: 8, weight: .bold)
        }
        .foregroundColor(Color.mimo.brand)
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .background(Color.mimo.brand.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .help(L.t(AppLocalizationKey.locInternalModelBadgeHelp))
    }

    /// - Input: флаги внутренней модели и возможности.
    /// - Output: подсказка действия.
    /// - What: при недоступности объясняет, иначе даёт текст пометки/снятия.
    /// - Dependencies: `L.t`, `AppLocalizationKey`.
    private func internalToggleHelp(isInternal: Bool, canBeInternal: Bool) -> String {
        if !canBeInternal { return L.t(AppLocalizationKey.locInternalModelUnavailable) }
        return L.t(isInternal
            ? AppLocalizationKey.locUnmarkAsInternalModel
            : AppLocalizationKey.locMarkAsInternalModel)
    }

    /// - Input: бейдж возможности.
    /// - Output: иконка бейджа.
    /// - What: рисует SF Symbol с компактным паддингом.
    /// - Dependencies: `ModelCapabilityBadge`, `Color.mimo`.
    private func badgeView(_ badge: ModelCapabilityBadge) -> some View {
        Image(systemName: badge.systemImage)
            .interfaceFont(size: 8, weight: .medium)
            .foregroundColor(Color.mimo.textMuted)
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .background(Color.mimo.textMuted.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .help(badge.label)
    }
}

/// A dropdown row shows the full model name even under a short height proposal.
package struct ModelPickerRowName: View {
    package let name: String
    package let isSelected: Bool
    package let foreground: Color

    package var body: some View {
        Text(name)
            .interfaceFont(size: 11, weight: isSelected ? .semibold : .regular, design: .monospaced)
            .foregroundColor(foreground)
            .fixedSize(horizontal: false, vertical: true)
    }
}
