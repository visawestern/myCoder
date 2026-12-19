import AppKit
import Foundation

import MyCoderCore
import MyCoderServices

/// Веб-сессии чата: живая трансляция вкладки браузера, сессии с уже
/// отправленной затравкой инструментов и шов остановки для тестов.
/// Свой владелец вместо полей `AppState` (книга, п. 3.2). Трансляция сама
/// публикует свои изменения (`WebBrowserCastStore`).
@MainActor
package final class WebSessionState {
    /// Always-on cast of the active browser tab. It survives hiding the chat
    /// panel, so the right-sidebar CHROMECAST PiP keeps showing the live page.
    package let webBrowserCast = WebBrowserCastStore()
    /// Window that hid this cast. AppState is shared by native windows,
    /// but the Browser toolbar may only reopen a tab in its original window.
    package weak var browserPanelHiddenByWindow: NSWindow?
    /// DI-шов для тестов `stopWebGeneration` вместо реальных синглтонов.
    /// nil в проде — поведение не меняется.
    package var webStopHook: (@MainActor (String) -> Bool)? = nil
    /// Web providers whose chat session has already been seeded with the tool
    /// preamble this app run — so we send the preamble only on the first turn
    /// (audit P2). Reset when the session is (re)started/logged out.
    package var webSessionStarted: Set<String> = []

    /// - Input: нет.
    /// - Output: пустое состояние.
    /// - What: трансляция создаётся сразу и живёт с приложением.
    /// - Dependencies: `WebBrowserCastStore`.
    package init() {}
}

/// Индекс файлов проекта: очередь обновлений, наблюдатель FSEvents и
/// поколение запусков. Свой владелец вместо полей `AppState` (книга, п. 3.2).
@MainActor
package final class ProjectFileIndexState {
    /// Serializes baseline builds and event-driven updates: two batches must
    /// never load the same snapshot, apply different changes and overwrite
    /// each other (last-writer-wins would silently lose an edit).
    package let projectIndexUpdateQueue = DispatchQueue(
        label: "com.mycoder.project-index-update",
        qos: .utility
    )
    package var projectFileIndexWatcher: ProjectFileIndexWatcher?
    package var projectFileIndexGeneration: UInt64 = 0

    /// - Input: нет.
    /// - Output: состояние без наблюдателя.
    /// - What: наблюдатель запускает `updateProjectFileIndexWatcher`.
    /// - Dependencies: нет.
    package init() {}
}

/// Прежние имена полей (книга, п. 3.2).
extension AppState {
    package var webBrowserCast: WebBrowserCastStore { webSession.webBrowserCast }
    package var webStopHook: (@MainActor (String) -> Bool)? {
        get { webSession.webStopHook }
        set { webSession.webStopHook = newValue }
    }
    package var webSessionStarted: Set<String> {
        get { webSession.webSessionStarted }
        set { webSession.webSessionStarted = newValue }
    }
    package var projectIndexUpdateQueue: DispatchQueue { fileIndex.projectIndexUpdateQueue }
    package var projectFileIndexWatcher: ProjectFileIndexWatcher? {
        get { fileIndex.projectFileIndexWatcher }
        set { fileIndex.projectFileIndexWatcher = newValue }
    }
    package var projectFileIndexGeneration: UInt64 {
        get { fileIndex.projectFileIndexGeneration }
        set { fileIndex.projectFileIndexGeneration = newValue }
    }

    package static let providerConnectedCacheTTL: TimeInterval = 5
    /// Кэш статуса выбранного провайдера (5 с) — у `ProviderStatusState`.
    package var providerConnectedCache: (key: String, value: Bool, at: Date)? {
        get { providerStatus.connectedCache }
        set { providerStatus.connectedCache = newValue }
    }
    /// DI-швы для headless-тестов: подменяют реальные git-процессы.
    /// Дефолт nil — прод-поведение `GitRepository.commitAll/push`.
    package var gitCommitRunner: (@Sendable (String, String) async throws -> GitOperationResult)? {
        get { git.commitRunner }
        set { git.commitRunner = newValue }
    }
    package var gitPushRunner: (@Sendable (String) async throws -> GitOperationResult)? {
        get { git.pushRunner }
        set { git.pushRunner = newValue }
    }
}
