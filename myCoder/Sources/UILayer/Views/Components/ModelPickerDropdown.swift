import SwiftUI

/// Custom model dropdown for the composer. Models are grouped by provider
/// prefix exactly like the settings model list, and every model carries a
/// second line with small capability badges and its context window.
package struct ModelPickerDropdown: View {
    @EnvironmentObject package var appState: AppState
    /// Модели внутренних запросов приложения (`@Observable`).
    private var internalStore: InternalModelStore { appState.environment.internalModels }
    @State private var isOpen = false
    /// Пустые наборы = все категории и семейства свёрнуты. Это состояние
    /// сбрасывается при каждом открытии: пользователь всегда видит сначала
    /// только родительские категории (owner directive 2026-12-03).
    @State private var expandedGroups: Set<String> = []
    @State private var expandedFamilies: Set<String> = []

    private var models: [String] {
        appState.modelsForSelectedProvider
    }

    private var groups: [(prefix: String?, models: [String])] {
        ModelGroupingLogic.groupedModels(models)
    }

    /// Flat list of headers and rows for the dropdown. A single flat list keeps
    /// EVERY row individually lazy: a nested `VStack` per group built all rows
    /// of that group at once, which froze the composer on large catalogs.
    private var dropdownItems: [ModelDropdownItem] {
        ModelDropdownItemsLogic.items(
            groups: groups,
            providerID: appState.selectedProviderID,
            expandedGroups: expandedGroups,
            expandedFamilies: expandedFamilies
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
            if !isOpen {
                // Каждое открытие — с чистого листа: все спойлеры закрыты.
                expandedGroups.removeAll()
                expandedFamilies.removeAll()
            }
            isOpen.toggle()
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
            .frame(maxWidth: InputLayout.modelSelectorMaxWidth)
            .clipped()
            .foregroundColor(displayName == nil ? Color.mimo.textMuted : Color.mimo.textSecondary)
            .help(displayName ?? "")
        }
        .buttonStyle(HandCursorButtonStyle())
        // Без fixedSize: метку урезает фрейм тулбара (минимум ~10 символов
        // гарантирован InputLayout.selectorMinWidth), а не вылезает за него
        // поверх кнопки отправки (owner 2026-12-12).
        .layoutPriority(1)
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            dropdownContent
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
                let rowMeta = buildRowMetadata(for: models)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(dropdownItems) { item in
                            switch item {
                            case .groupHeader(let key, let prefix, let count):
                                groupHeader(key: key, prefix: prefix, count: count)
                            case .familyHeader(let key, let family, let count):
                                familyHeader(key: key, family: family, count: count)
                            case .model(let modelID):
                                modelRow(modelID, rowMeta[modelID] ?? ModelPickerRowMetadata())
                            }
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: 320)
                Divider()
                Button {
                    isOpen = false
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
    }

    /// - Input: ключ группы, префикс, число моделей.
    /// - Output: кнопка-заголовок группы.
    /// - What: раскрывает/сворачивает группу с анимацией.
    /// - Dependencies: `expandedGroups`.
    private func groupHeader(key: String, prefix: String?, count: Int) -> some View {
        let isExpanded = expandedGroups.contains(key)
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                if isExpanded {
                    expandedGroups.remove(key)
                } else {
                    expandedGroups.insert(key)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .interfaceFont(size: 9, weight: .bold)
                    .foregroundColor(Color.mimo.brand)
                    .frame(width: 10)
                Image(systemName: "cube.fill")
                    .interfaceFont(size: 9)
                    .foregroundColor(Color.mimo.textMuted)
                Text(prefix ?? L.t(AppLocalizationKey.locAllModels))
                    .interfaceFont(size: 10, weight: .semibold, design: .monospaced)
                    .foregroundColor(Color.mimo.textSecondary)
                Text(L.t(AppLocalizationKey.locModelsCount, count))
                    .interfaceFont(size: 9)
                    .foregroundColor(Color.mimo.textMuted)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.mimo.backgroundAlt)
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
    private func familyHeader(key: String, family: String, count: Int) -> some View {
        let isExpanded = expandedFamilies.contains(key)
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                if isExpanded {
                    expandedFamilies.remove(key)
                } else {
                    expandedFamilies.insert(key)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .interfaceFont(size: 8, weight: .bold)
                    .foregroundColor(Color.mimo.textMuted)
                    .frame(width: 9)
                Text(family)
                    .interfaceFont(size: 10, weight: .medium, design: .monospaced)
                    .foregroundColor(Color.mimo.textSecondary)
                Text("\(count)")
                    .interfaceFont(size: 8, weight: .medium, design: .monospaced)
                    .foregroundColor(Color.mimo.textMuted)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.mimo.surface)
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

    /// - Input: id модели и метаданные строки.
    /// - Output: строка модели.
    /// - What: выбирает модель по нажатию и показывает бейджи и параметры.
    /// - Dependencies: `InternalModelRef`, `appState`, `ModelPickerRowMetadata`.
    private func modelRow(_ modelID: String, _ meta: ModelPickerRowMetadata) -> some View {
        let ref = InternalModelRef(providerID: appState.selectedProviderID, modelID: modelID)
        return HStack(alignment: .top, spacing: 2) {
            Button {
                appState.selectModel(modelID)
                isOpen = false
            } label: {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: meta.isSelected ? "checkmark.circle.fill" : "circle")
                        .interfaceFont(size: 10)
                        .foregroundColor(meta.isSelected ? Color.mimo.brand : Color.mimo.textMuted.opacity(0.6))
                        .frame(width: 12)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(ModelGroupingLogic.splitModelID(modelID).name)
                                .interfaceFont(size: 11, weight: meta.isSelected ? .semibold : .regular, design: .monospaced)
                                .foregroundColor(meta.isSelected ? Color.mimo.brand : Color.mimo.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            // Здоровье провайдера рядом с моделью (книга, п. 7.3).
                            ProviderHealthDot(
                                providerID: appState.selectedProviderID,
                                fallbackConnected: nil, size: 6)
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

