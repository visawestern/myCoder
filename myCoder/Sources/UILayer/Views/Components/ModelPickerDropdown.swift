import SwiftUI

/// Custom model dropdown for the composer. Models are grouped by provider
/// prefix exactly like the settings model list, and every model carries a
/// second line with small capability badges and its context window.
package struct ModelPickerDropdown: View {
    @EnvironmentObject package var appState: AppState
    /// Модели внутренних запросов приложения (`@Observable`).
    private var internalStore: InternalModelStore { appState.environment.internalModels }
    @State var presentation = ModelDropdownPresentationState()
    let fixture: ModelPickerMountedFixture?

    package init() { fixture = nil }

    /// Test-only: mount the real picker content inline, without a popover or app state.
    init(fixture: ModelPickerMountedFixture) {
        precondition(TestRunDetector.isRunningTests)
        self.fixture = fixture
    }

    private var providerID: String { fixture?.providerID ?? appState.selectedProviderID }
    private var selectedModel: String { fixture?.selectedModel ?? appState.selectedModel }
    private var activeLanguage: AppLanguage { fixture?.appearance.language ?? appState.appLanguage }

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

    private var search: String { presentation.query(for: providerID) }
    private var matching: [String] { ModelDropdownPresentationState.matching(models, query: search) }
    private var currentModel: String { fixture?.selectedModel ?? appState.effectiveSelectedModel() }
    private var revealInput: RevealInput {
        RevealInput(providerID: providerID, selected: currentModel, models: models)
    }

    private var models: [String] {
        fixture?.models ?? appState.modelsForSelectedProvider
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
            providerID: providerID,
            expandedGroups: presentation.expandedGroups,
            expandedFamilies: presentation.expandedFamilies
        )
    }

    private var displayName: String? {
        ModelSelectionPresentationLogic.displayModel(
            selectedModel: selectedModel,
            effectiveModel: currentModel
        )
    }

    private var selectedInternalRef: InternalModelRef? {
        let model = currentModel
        guard !providerID.isEmpty, !model.isEmpty else { return nil }
        return InternalModelRef(providerID: providerID, modelID: model)
    }

    private var selectedIsInternal: Bool {
        guard fixture == nil else { return false }
        return selectedInternalRef.map(internalStore.contains) ?? false
    }

    package var body: some View {
        if fixture != nil {
            VStack(alignment: .leading, spacing: 0) {
                pickerButton
                if presentation.isPresented { dropdownContent }
            }
            .coordinateSpace(name: ModelPickerMountedFixture.coordinateSpace)
        } else {
            pickerButton
                .popover(isPresented: $presentation.isPresented, arrowEdge: .bottom) { dropdownContent }
        }
    }

    private var pickerButton: some View {
        Button {
            presentation.isPresented.toggle()
            revealSelection(revealInput)
        } label: {
            HStack(spacing: 4) {
                if selectedIsInternal {
                    Image(systemName: "brain.head.profile")
                        .interfaceFont(size: 9, weight: .semibold)
                        .foregroundColor(ink(\.brand, Color.mimo.brand))
                        .help(caption(.locInternalModelBadge))
                }
                Text(ComposerSelectorLabelLogic.truncateModel(displayName ?? caption(.locModelPlaceholder)))
                    .interfaceFont(size: 11)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .interfaceFont(size: 8, weight: .semibold)
            }
            .foregroundColor(displayName == nil ? ink(\.textMuted, Color.mimo.textMuted) : ink(\.textSecondary, Color.mimo.textSecondary))
            .composerChip(appearance: fixture?.appearance)
        }
        .modifier(ModelPickerFixtureButton(
            fixture: fixture, control: .chip(presentation.actionRevision)))
        .accessibilityIdentifier("composerModelChip")
        .accessibilityLabel(displayName ?? caption(.locModelPlaceholder))
        .help(displayName ?? caption(.locModelPlaceholder))
    }

    /// - Input: Current provider, selection and inventory.
    /// - Output: Updated disclosure groups for the current search draft.
    /// - What: Recompute on opening or whenever the provider input changes.
    /// - Dependencies: ModelDropdownPresentationState.
    private func revealSelection(_ input: RevealInput) {
        presentation.refreshDisclosure(models: input.models, providerID: input.providerID, selected: input.selected)
    }

    private var searchBar: some View {
        let capturedProvider = providerID
        let query = Binding(
            get: { presentation.query(for: capturedProvider) },
            set: { value in
                guard presentation.isPresented,
                      providerID.utf8.elementsEqual(capturedProvider.utf8) else { return }
                presentation.setQuery(value, providerID: capturedProvider, selected: currentModel, models: models)
            }
        )
        return HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundColor(ink(\.textMuted, Color.mimo.textMuted))
            TextField(caption(.locFilterModels), text: query)
                .textFieldStyle(.plain)
                .accessibilityIdentifier("composerModelSearch")
                .modifier(ModelPickerFixtureQuery(fixture: fixture, providerID: capturedProvider,
                    label: caption(.locFilterModels), binding: query))
            if !search.isEmpty {
                Button { query.wrappedValue = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .modifier(ModelPickerFixtureButton(fixture: fixture,
                        control: .clear(presentation.actionRevision), plain: true))
                    .help(caption(.locClear))
                    .accessibilityLabel(caption(.locClear))
            }
        }
        .interfaceFont(size: 12)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(ink(\.subtleFill, Color.mimo.subtleFill), in: RoundedRectangle(cornerRadius: 8))
        .padding(8)
        .modifier(ModelPickerFixtureGeometry(fixture: fixture, region: .search(presentation.actionRevision)))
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
                        Text(caption(.locNoModelsMatchFilter)).padding(12)
                            .onAppear { fixture?.empty(caption(.locNoModelsMatchFilter)) }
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
            .modifier(ModelPickerFixtureGeometry(fixture: fixture, region: .viewport(disclosure.actionRevision)))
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
            if providerID.isEmpty {
                Text(caption(.locSelectProviderFirst))
                    .interfaceFont(size: 11)
                    .foregroundColor(ink(\.textMuted, Color.mimo.textMuted))
                    .padding(12)
            } else if models.isEmpty {
                Text(caption(.locModelsForThisProvider))
                    .interfaceFont(size: 11)
                    .foregroundColor(ink(\.textMuted, Color.mimo.textMuted))
                    .padding(12)
            } else {
                searchBar
                Divider()
                modelList
                Divider()
                Button {
                    presentation.isPresented = false
                    if fixture == nil {
                        appState.showSettings = true
                        appState.settingsTab = .providers
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                            .interfaceFont(size: 10)
                        Text(caption(.locManageModels))
                            .interfaceFont(size: 11)
                        Spacer()
                    }
                    .foregroundColor(ink(\.brand, Color.mimo.brand))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HandCursorButtonStyle())
            }
        }
        .frame(width: 430)
        .background(ink(\.background, Color.mimo.background))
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
                    providerID: providerID, rows: dropdownItems) else { return }
                if let fixture { fixture.select(modelID) } else { appState.selectModel(modelID) }
                presentation.isPresented = false
            } label: {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: meta.isSelected ? "checkmark.circle.fill" : "circle")
                        .interfaceFont(size: 10)
                        .foregroundColor(meta.isSelected ? ink(\.brand, Color.mimo.brand) : ink(\.textMuted, Color.mimo.textMuted).opacity(0.6))
                        .frame(width: 12)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            ModelPickerRowName(
                                name: ModelGroupingLogic.splitModelID(modelID).name,
                                isSelected: meta.isSelected,
                                foreground: meta.isSelected ? ink(\.brand, Color.mimo.brand) : ink(\.textPrimary, Color.mimo.textPrimary))
                            // Здоровье провайдера рядом с моделью (книга, п. 7.3).
                            ProviderHealthDot(
                                providerID: providerID,
                                fallbackConnected: nil, language: activeLanguage, size: 6)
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
                                        .foregroundColor(ink(\.textMuted, Color.mimo.textMuted))
                                        .padding(.horizontal, 3)
                                        .padding(.vertical, 1)
                                        .background(ink(\.textMuted, Color.mimo.textMuted).opacity(0.12))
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
            .modifier(ModelPickerFixtureButton(fixture: fixture,
                control: .select(presentation.actionRevision, input.providerID, modelID)))

            Button {
                guard fixture == nil, revealInput == input, let receipt, presentation.permitsRowAction(receipt,
                    providerID: providerID, rows: dropdownItems),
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
                    .foregroundColor(meta.isInternal ? ink(\.brand, Color.mimo.brand) : ink(\.textMuted, Color.mimo.textMuted).opacity(0.55))
                    .frame(width: 20, height: 20)
                    .background(meta.isInternal ? ink(\.brand, Color.mimo.brand).opacity(0.12) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
            }
            .buttonStyle(HandCursorButtonStyle())
            .disabled(!meta.canBeInternal)
            .help(internalToggleHelp(isInternal: meta.isInternal, canBeInternal: meta.canBeInternal))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(meta.isSelected ? ink(\.brand, Color.mimo.brand).opacity(0.08) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .modifier(ModelPickerFixtureGeometry(fixture: fixture,
            region: .row(presentation.actionRevision, input.providerID, modelID)))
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
        if let fixture {
            return ModelPickerRowMetadataBuilder.build(modelIDs: modelIDs, providerID: fixture.providerID,
                selectedModel: fixture.selectedModel, effectiveModel: fixture.selectedModel,
                serverProviders: [], isInternal: { _ in false }, canBeInternalForProvider: false)
        }
        return ModelPickerRowMetadataBuilder.build(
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
            Text(caption(.locInternalModelBadge))
                .interfaceFont(size: 8, weight: .bold)
        }
        .foregroundColor(ink(\.brand, Color.mimo.brand))
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .background(ink(\.brand, Color.mimo.brand).opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .help(caption(.locInternalModelBadgeHelp))
    }

    /// - Input: флаги внутренней модели и возможности.
    /// - Output: подсказка действия.
    /// - What: при недоступности объясняет, иначе даёт текст пометки/снятия.
    /// - Dependencies: `L.t`, `AppLocalizationKey`.
    private func internalToggleHelp(isInternal: Bool, canBeInternal: Bool) -> String {
        if !canBeInternal { return caption(.locInternalModelUnavailable) }
        return caption(isInternal ? .locUnmarkAsInternalModel : .locMarkAsInternalModel)
    }

    /// - Input: бейдж возможности.
    /// - Output: иконка бейджа.
    /// - What: рисует SF Symbol с компактным паддингом.
    /// - Dependencies: `ModelCapabilityBadge`, `Color.mimo`.
    private func badgeView(_ badge: ModelCapabilityBadge) -> some View {
        Image(systemName: badge.systemImage)
            .interfaceFont(size: 8, weight: .medium)
            .foregroundColor(ink(\.textMuted, Color.mimo.textMuted))
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .background(ink(\.textMuted, Color.mimo.textMuted).opacity(0.12))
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
