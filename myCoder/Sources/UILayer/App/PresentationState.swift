import Foundation
import Observation

import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Показ окон, листов и всплывающих панелей: поиск, создание проекта, настройки, удалённый доступ, уведомления, мастер спецификации, фокус ввода.
///
/// Свой владелец вместо полей `AppState` (книга, п. 3.2): изменение не будит
/// подписчиков `AppState`, а представление, прочитавшее поле, следит именно
/// за ним (`@Observable`).
@MainActor
@Observable
package final class PresentationState {
    package var showSearch: Bool = false
    package var showProjectCreation: Bool = false
    /// Distinguishes the two entries in the sidebar's New Project dropdown:
    /// gated until the project specification is finished or force-finished).
    package var projectCreationMode: ProjectCreationMode = .empty
    package var showSettings: Bool = false
    package var showRemoteConnection: Bool = false
    /// Панель защищённого соединения myCoder ↔ myCoder.
    package var showMyCoderRemote: Bool = false
    package var settingsTab: SettingsTab = .general
    /// Keeps an observed reset failure visible when the Storage tab is reopened.
    package var storageResetObservation = StorageResetObservation()
    /// Invalidates a project-less picker whenever its captured app selection changes.
    @ObservationIgnored package var projectlessBindingSelectionGeneration = UUID()
    /// Quick archive popover from the sidebar (plan Раздел 11 Блок 2 п.16).
    package var showArchivePopover: Bool = false
    package var showNotifications: Bool = false
    package var showWorkspacesOverview: Bool = false
    package var showBranchPicker: Bool = false
    package var showRemoveProviderConfirmation: Bool = false
    package var pendingProviderToDelete: CustomProvider? = nil
    /// One-shot "show this message" request raised by a notification tap.
    /// ChatPanelView consumes it after the target chat's history is loaded.
    package var messageFocusRequest: MessageFocusRequest? = nil
    package var transientProviderNotification: AppNotification? = nil
    /// Short-lived feedback for shell actions such as Cmd+Option+Z.
    package var shellActionNotice: String? = nil
    package var shellActionNoticeTone: UndoActionFeedbackTone = .success
    /// Monotonic counter; incremented to move keyboard focus into the message input.
    package var inputFocusRequest: Int = 0
    /// Project whose spec wizard is currently blocking the chat area.
    package var activeSpecWizardProjectPath: String? = nil
    /// Чат, поверх которого открыт визард (nil — стартовый экран проекта).
    package var specWizardHostSessionID: String? = nil
    /// Незаконченные визарды: путь проекта → id его чата (пометка на вкладке).
    package var unfinishedWizardChats: [String: String] = [:]
    /// Coder prompt that must be sent once the selected chat is loaded.
    package var pendingSpecNodePrompt: PendingSpecNodePrompt? = nil
    /// Pending message from local API. ChatPanelView observes this to trigger sends.
    package var apiPendingMessage: String? = nil

    /// - Input: нет.
    /// - Output: состояние по умолчанию.
    /// - What: значения задаёт `AppState` и его расширения.
    /// - Dependencies: нет.
    package init() {}
}

/// Прежние имена полей для кода и привязок `$appState.…` (книга, п. 3.2).
extension AppState {
    package var showSearch: Bool {
        get { presentation.showSearch }
        set { presentation.showSearch = newValue }
    }
    package var showProjectCreation: Bool {
        get { presentation.showProjectCreation }
        set { presentation.showProjectCreation = newValue }
    }
    package var projectCreationMode: ProjectCreationMode {
        get { presentation.projectCreationMode }
        set { presentation.projectCreationMode = newValue }
    }
    package var showSettings: Bool {
        get { presentation.showSettings }
        set { presentation.showSettings = newValue }
    }
    package var showRemoteConnection: Bool {
        get { presentation.showRemoteConnection }
        set { presentation.showRemoteConnection = newValue }
    }
    package var showMyCoderRemote: Bool {
        get { presentation.showMyCoderRemote }
        set { presentation.showMyCoderRemote = newValue }
    }
    package var settingsTab: SettingsTab {
        get { presentation.settingsTab }
        set { presentation.settingsTab = newValue }
    }
    package var showArchivePopover: Bool {
        get { presentation.showArchivePopover }
        set { presentation.showArchivePopover = newValue }
    }
    package var showNotifications: Bool {
        get { presentation.showNotifications }
        set { presentation.showNotifications = newValue }
    }
    package var showWorkspacesOverview: Bool {
        get { presentation.showWorkspacesOverview }
        set { presentation.showWorkspacesOverview = newValue }
    }
    package var showBranchPicker: Bool {
        get { presentation.showBranchPicker }
        set { presentation.showBranchPicker = newValue }
    }
    package var showRemoveProviderConfirmation: Bool {
        get { presentation.showRemoveProviderConfirmation }
        set { presentation.showRemoveProviderConfirmation = newValue }
    }
    package var pendingProviderToDelete: CustomProvider? {
        get { presentation.pendingProviderToDelete }
        set { presentation.pendingProviderToDelete = newValue }
    }
    package var messageFocusRequest: MessageFocusRequest? {
        get { presentation.messageFocusRequest }
        set { presentation.messageFocusRequest = newValue }
    }
    package var transientProviderNotification: AppNotification? {
        get { presentation.transientProviderNotification }
        set { presentation.transientProviderNotification = newValue }
    }
    package var shellActionNotice: String? {
        get { presentation.shellActionNotice }
        set { presentation.shellActionNotice = newValue }
    }
    package var shellActionNoticeTone: UndoActionFeedbackTone {
        get { presentation.shellActionNoticeTone }
        set { presentation.shellActionNoticeTone = newValue }
    }
    package var inputFocusRequest: Int {
        get { presentation.inputFocusRequest }
        set { presentation.inputFocusRequest = newValue }
    }
    package var activeSpecWizardProjectPath: String? {
        get { presentation.activeSpecWizardProjectPath }
        set { presentation.activeSpecWizardProjectPath = newValue }
    }
    package var specWizardHostSessionID: String? {
        get { presentation.specWizardHostSessionID }
        set { presentation.specWizardHostSessionID = newValue }
    }
    package var unfinishedWizardChats: [String: String] {
        get { presentation.unfinishedWizardChats }
        set { presentation.unfinishedWizardChats = newValue }
    }
    package var pendingSpecNodePrompt: PendingSpecNodePrompt? {
        get { presentation.pendingSpecNodePrompt }
        set { presentation.pendingSpecNodePrompt = newValue }
    }
    package var apiPendingMessage: String? {
        get { presentation.apiPendingMessage }
        set { presentation.apiPendingMessage = newValue }
    }
}
