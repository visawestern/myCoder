import SwiftUI

/// Assigns the ordered list of models used for myCoder's background work
/// (user directive 2026-10-30: no auto-free models — only assigned internal
/// models, taken from configured custom/local/server providers).
package struct InternalModelsSection: View {
    @EnvironmentObject package var appState: AppState
    /// Модели внутренних запросов приложения (`@Observable`).
    private var store: InternalModelStore { appState.environment.internalModels }
    /// Уровни иерархии меню добавления (owner directive 2026-12-03):
    /// провайдер → семейство → модель. Свёрнуты по умолчанию, сбрасываются при
    /// каждом открытии — как в селекте композера. `expandedGroups` здесь
    /// держит и ключи провайдеров, и ключи категорий (`ModelDropdownItemsLogic`).
    @State private var expandedGroups: Set<String> = []
    @State private var expandedFamilies: Set<String> = []
    @State private var isAddPopoverOpen = false
    @Environment(\.interfaceFontScale) private var fontScale

    private var customProviders: [CustomProvider] {
        appState.customProviders.filter { $0.type.supportsDirectAPI }
    }

    private var localProviders: [LocalProviderConfig] {
        LocalProviderLogic.load(defaults: appState.defaults).filter { $0.kind.supportsDirectAPI }
    }

    /// Live server catalog while connected, persisted catalog otherwise so
    /// internal server models survive a restart before the server reconnects.
    private var serverProviders: [MimoProviderResponse]? {
        appState.serverProviders.isEmpty ? nil : appState.serverProviders
    }

    private var availableRefs: [InternalModelRef] {
        InternalModelResolver.availableModels(
            customProviders: customProviders,
            localProviders: localProviders,
            serverProviders: serverProviders
        )
    }

    private var unselectedRefs: [InternalModelRef] {
        availableRefs.filter { !store.contains($0) }
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L.t(AppLocalizationKey.locInternalModels))
                        .interfaceFont(size: 18, weight: .semibold)
                        .foregroundColor(Color.mimo.textPrimary)
                    Text(L.t(AppLocalizationKey.locInternalModelsDescription))
                        .interfaceFont(size: 12)
                        .foregroundColor(Color.mimo.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                addMenu
            }

            if store.models.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L.t(AppLocalizationKey.locNoInternalModels))
                        .interfaceFont(size: 12, weight: .semibold)
                        .foregroundColor(Color.mimo.textPrimary)
                    Text(L.t(AppLocalizationKey.locInternalModelsHint))
                        .interfaceFont(size: 10)
                        .foregroundColor(Color.mimo.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.mimo.background)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.mimo.border, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                VStack(spacing: 4) {
                    ForEach(Array(store.models.enumerated()), id: \.element.id) { index, ref in
                        modelRow(ref, index: index)
                    }
                }
            }

            Text(L.t(AppLocalizationKey.locInternalModelsHint))
                .interfaceFont(size: 10)
                .foregroundColor(Color.mimo.textMuted)
        }
        .padding(16)
        .background(Color.mimo.surface)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.mimo.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onReceive(NotificationCenter.default.publisher(for: .providersChanged)) { _ in
            pruneMissingModels()
        }
    }

    private var addMenu: some View {
        Button {
            // Каждое открытие — с чистого листа: все уровни свёрнуты.
            if !isAddPopoverOpen {
                expandedGroups.removeAll()
                expandedFamilies.removeAll()
            }
            isAddPopoverOpen.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "plus")
                Text(L.t(AppLocalizationKey.locAddInternalModel))
            }
            .interfaceFont(size: 12, weight: .medium)
            .foregroundColor(Color.mimo.brand)
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(L.t(AppLocalizationKey.locAddInternalModel))
        .popover(isPresented: $isAddPopoverOpen, arrowEdge: .bottom) {
            addPopover
        }
    }

    /// Иерархическое меню добавления: провайдер → семейство → модель.
    ///
    /// ЕДИНЫЙ модуль списка моделей (owner directive 2026-12-03): группировка
    /// и плоские предметы берутся из тех же `ModelGroupingLogic` /
    /// `ModelDropdownItemsLogic`, что рисуют селект в карточке чата и колонку
    /// «Модели» настроек провайдеров. Своей копии этой логики здесь нет и быть
    /// не должно.
    private var addPopover: some View {
        VStack(alignment: .leading, spacing: 0) {
            if unselectedRefs.isEmpty {
                Text(L.t(AppLocalizationKey.locAllModelsAssigned))
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textMuted)
                    .padding(12)
            } else {
                let choices = unselectedRefs
                let providers = providerIDs
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: InternalModelListLayout.spacing) {
                        ForEach(providers, id: \.self) { providerID in
                            let models = choices
                                .filter { $0.providerID == providerID }
                                .map(\.modelID)
                            let groups = ModelGroupingLogic.groupedModels(models)
                            let items = ModelDropdownItemsLogic.items(
                                groups: groups,
                                providerID: providerID,
                                expandedGroups: expandedGroups,
                                expandedFamilies: expandedFamilies
                            )
                            // Заголовок провайдера — уровень 1 иерархии. Свёрнут по умолчанию:
                            // его категории рисуются только когда провайдер
                            // раскрыт (owner directive 2026-12-03).
                            providerHeader(providerID: providerID, count: models.count)
                            ForEach(InternalModelsSection.providerRows(
                                providerID: providerID,
                                items: items,
                                expandedGroups: expandedGroups
                            )) { item in
                                switch item {
                                case .groupHeader(let key, let prefix, let count):
                                    internalGroupHeader(key: key, prefix: prefix, count: count)
                                case .familyHeader(let key, let family, let count):
                                    internalFamilyHeader(key: key, family: family, count: count)
                                case .model(let modelID):
                                    internalModelRow(providerID: providerID, modelID: modelID)
                                }
                            }
                        }
                    }
                    .lineLimit(1)
                    .padding(InternalModelListLayout.inset)
                }
                .frame(height: InternalModelListLayout.height(models: choices.count, providers: providers.count, scale: fontScale))
                .accessibilityIdentifier("settings.internalModelChoices")
            }
        }
        .frame(width: 380)
        .background(Color.mimo.background)
    }

    /// Провайдеры, у которых есть неназначенные модели: порядок как в их
    /// настройках (кастомные → локальные → серверные).
    private var providerIDs: [String] {
        var order: [String] = []
        for ref in unselectedRefs where !order.contains(ref.providerID) {
            order.append(ref.providerID)
        }
        return order
    }

    /// - Input: id провайдера и число моделей.
    /// - Output: кнопка-заголовок группы провайдера.
    /// - What: раскрывает/сворачивает группу с анимацией.
    /// - Dependencies: `providerKey`, `expandedGroups`.
    private func providerHeader(providerID: String, count: Int) -> some View {
        let key = InternalModelsSection.providerKey(providerID)
        let isExpanded = expandedGroups.contains(key)
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                if isExpanded { expandedGroups.remove(key) } else { expandedGroups.insert(key) }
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
                Text(providerTitle(for: providerID) ?? providerID)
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

    /// Категория (префикс) провайдера — уровень 2, те же `groupKey`, что в
    /// селекте композера.
    /// - Input: `key` — String, `prefix` — String?, `count` — Int
    /// - Output: some View
    /// - What: Категория (префикс) провайдера — уровень 2, те же `groupKey`, что в селекте композера.
    /// - Dependencies: `View`, `Button`, `HStack`, `Image`, `Color.mimo`, `Text`
    private func internalGroupHeader(key: String, prefix: String?, count: Int) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                if expandedGroups.contains(key) { expandedGroups.remove(key) }
                else { expandedGroups.insert(key) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: expandedGroups.contains(key) ? "chevron.down" : "chevron.right")
                    .interfaceFont(size: 9, weight: .bold)
                    .foregroundColor(Color.mimo.brand)
                    .frame(width: 10)
                Text(prefix ?? L.t(AppLocalizationKey.locAllModels))
                    .interfaceFont(size: 10, weight: .semibold, design: .monospaced)
                    .foregroundColor(Color.mimo.textSecondary)
                Text(L.t(AppLocalizationKey.locModelsCount, count))
                    .interfaceFont(size: 9)
                    .foregroundColor(Color.mimo.textMuted)
                Spacer(minLength: 0)
            }
            .padding(.leading, 12)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(HandCursorButtonStyle())
    }

    /// Семейство модели внутри категории — уровень 3, те же `familyGroupKey`.
    /// - Input: `key` — String, `family` — String, `count` — Int
    /// - Output: some View
    /// - What: Семейство модели внутри категории — уровень 3, те же `familyGroupKey`.
    /// - Dependencies: `View`, `Button`, `HStack`, `Image`, `Color.mimo`, `Text`
    private func internalFamilyHeader(key: String, family: String, count: Int) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                if expandedFamilies.contains(key) { expandedFamilies.remove(key) }
                else { expandedFamilies.insert(key) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: expandedFamilies.contains(key) ? "chevron.down" : "chevron.right")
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
            .padding(.leading, 26)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(HandCursorButtonStyle())
    }

    /// - Input: id провайдера и модели.
    /// - Output: строка добавления внутренней модели.
    /// - What: по нажатию добавляет модель в store.
    /// - Dependencies: `store.add`, `InternalModelRef`.
    private func internalModelRow(providerID: String, modelID: String) -> some View {
        Button {
            store.add(InternalModelRef(providerID: providerID, modelID: modelID))
            // Модель добавлена — она исчезает из списка доступных, поэтому
            // иерархия остаётся закрытой и не показывает пустые уровни.
            expandedGroups.remove(InternalModelsSection.providerKey(providerID))
            expandedFamilies = expandedFamilies.filter { !$0.hasPrefix(providerID + "::") }
        } label: {
            Text(ModelGroupingLogic.splitModelID(modelID).name)
                .interfaceFont(size: 11, design: .monospaced)
                .foregroundColor(Color.mimo.textPrimary)
                .lineLimit(1)
                .padding(.leading, 44)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(HandCursorButtonStyle())
    }

    /// - Input: id провайдера.
    /// - Output: отображаемое имя провайдера или nil.
    /// - What: делегирует `InternalModelResolver.displayName`.
    /// - Dependencies: `InternalModelResolver`, `customProviders`, `localProviders`.
    private func providerTitle(for providerID: String) -> String? {
        InternalModelResolver.displayName(
            for: InternalModelRef(providerID: providerID, modelID: ""),
            customProviders: customProviders,
            localProviders: localProviders,
            serverProviders: serverProviders
        )
    }

    /// - Input: ссылка на модель и индекс.
    /// - Output: строка выбранной внутренней модели.
    /// - What: показывает имя провайдера/модели и кнопку удаления.
    /// - Dependencies: `InternalModelResolver.displayName`, `store`.
    private func modelRow(_ ref: InternalModelRef, index: Int) -> some View {
        let providerName = InternalModelResolver.displayName(
            for: ref,
            customProviders: customProviders,
            localProviders: localProviders,
            serverProviders: serverProviders
        )
        let isAvailable = InternalModelResolver.route(
            for: ref,
            customProviders: customProviders,
            localProviders: localProviders,
            serverProviders: serverProviders
        ) != nil

        return HStack(spacing: 8) {
            Text("\(index + 1)")
                .interfaceFont(size: 10, weight: .bold, design: .monospaced)
                .foregroundColor(Color.mimo.textMuted)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text(ref.modelID)
                    .interfaceFont(size: 12, weight: .medium, design: .monospaced)
                    .foregroundColor(Color.mimo.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(providerName)
                        .interfaceFont(size: 9)
                        .foregroundColor(Color.mimo.textMuted)
                    if !isAvailable {
                        Text(L.t(AppLocalizationKey.locUnavailable))
                            .interfaceFont(size: 8, weight: .medium)
                            .foregroundColor(Color.mimo.warning)
                    }
                }
            }

            Spacer(minLength: 6)

            Button {
                store.move(ref, offset: -1)
            } label: {
                Image(systemName: "chevron.up")
                    .interfaceFont(size: 9, weight: .semibold)
                    .foregroundColor(index == 0 ? Color.mimo.textMuted.opacity(0.35) : Color.mimo.textMuted)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HandCursorButtonStyle())
            .disabled(index == 0)
            .help(L.t(AppLocalizationKey.locMoveUp))

            Button {
                store.move(ref, offset: 1)
            } label: {
                Image(systemName: "chevron.down")
                    .interfaceFont(size: 9, weight: .semibold)
                    .foregroundColor(index == store.models.count - 1 ? Color.mimo.textMuted.opacity(0.35) : Color.mimo.textMuted)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HandCursorButtonStyle())
            .disabled(index == store.models.count - 1)
            .help(L.t(AppLocalizationKey.locMoveDown))

            Button(role: .destructive) {
                store.remove(ref)
            } label: {
                Image(systemName: "xmark")
                    .interfaceFont(size: 9, weight: .semibold)
                    .foregroundColor(Color.mimo.error)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(HandCursorButtonStyle())
            .help(L.t(AppLocalizationKey.locRemoveProvider))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(isAvailable ? Color.mimo.background : Color.gray.opacity(0.13))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.mimo.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .opacity(isAvailable ? 1 : 0.78)
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: удаляет из store модели, которых больше нет среди доступных.
    /// - Dependencies: `availableRefs`, `store`.
    private func pruneMissingModels() {
        let valid = Set(availableRefs)
        let filtered = store.models.filter { valid.contains($0) }
        if filtered.count != store.models.count {
            store.replaceAll(filtered)
        }
    }
}

// MARK: - Уровни иерархии меню (чистая логика, покрыт тестами)

extension InternalModelsSection {
    /// Ключ уровня 1 — провайдера. Единая точка правды: её же снимает
    /// `providerHeader`, поэтому заголовок и содержимое не могут разойтись.
    /// - Input: `providerID` — String
    /// - Output: String
    /// - What: Ключ уровня 1 — провайдера. Единая точка правды: её же снимает `providerHeader`, поэтому заголовок и содержимое не могут разойтись.
    /// - Dependencies: нет
    package static func providerKey(_ providerID: String) -> String {
        "provider::" + providerID
    }

    /// Строки провайдера для отрисовки: пока провайдер свёрнут — пусто.
    ///
    /// - Input: `providerID` — провайдер; `items` — плоские строки его
    ///   категорий/семейств/моделей из `ModelDropdownItemsLogic`;
    ///   `expandedGroups` — раскрытые ключи.
    /// - Output: те же строки, если провайдер раскрыт, иначе пустой массив.
    /// - What: без этого гейта категории провайдера рисовались всегда, и
    ///   «свёрнутый по умолчанию» провайдер выглядел раскрытым (owner
    ///   report 2026-12-03).
    /// - Dependencies: `providerKey` (чистая функция).
    package static func providerRows(
        providerID: String,
        items: [ModelDropdownItem],
        expandedGroups: Set<String>
    ) -> [ModelDropdownItem] {
        guard expandedGroups.contains(providerKey(providerID)) else { return [] }
        return items
    }
}


/// Reserve the viewport before SwiftUI measures the initially collapsed tree.
/// The menu stays still when a provider, group or family expands.
package enum InternalModelListLayout {
    package static let inset: CGFloat = 8
    package static let spacing: CGFloat = 2

    /// - Input: unassigned models, provider count and current interface scale.
    /// - Output: a stable scroll viewport including both insets and row gaps.
    /// - What: allow four full single-line rows even with long localized headers.
    /// - Dependencies: largest picker font (11 pt) and largest vertical insets (5 pt).
    package static func height(models: Int, providers: Int, scale: CGFloat) -> CGFloat {
        let line = ceil(InterfaceTypography.scaled(11, scale: scale) * 1.6)
        let row = line + 10
        let rows = CGFloat(max(4, models + providers + 1))
        let minimum = 2 * inset + 4 * row + 3 * spacing
        return min(max(360, minimum), 2 * inset + rows * row + (rows - 1) * spacing)
    }
}
