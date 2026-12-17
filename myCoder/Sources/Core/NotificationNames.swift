import Foundation

extension Notification.Name {
    package static let apiSendRequested = Notification.Name("apiSendRequested")
    /// Ввод в композер через встроенный API (GUI-автоматизация без
    /// Accessibility): userInfo["sessionId"/"text"/"mode"/"images"/"files"].
    /// Обработчик живёт в ChatPanelView и пишет в настоящее поле ввода.
    package static let composerInputRequested = Notification.Name("composerInputRequested")
    /// Запрос отката диалога к сообщению: userInfo["messageId"] = id запроса.
    package static let rollbackRequested = Notification.Name("rollbackRequested")
    /// Control of the model-switch compaction from outside the app: the
    /// banner's stop / roll back / compact again must be reachable over HTTP
    /// too (the accessibility tree is not always available).
    package static let apiCompactionControlRequested = Notification.Name("apiCompactionControlRequested")
    package static let webToolApprovalResolved = Notification.Name("webToolApprovalResolved")
    package static let localToolApprovalResolved = Notification.Name("localToolApprovalResolved")
    /// Fired after any provider store (custom/local/web) changes so the
    /// unified provider list refreshes even when the store is not an
    /// ObservableObject.
    package static let providersChanged = Notification.Name("com.mycoder.providersChanged")
    /// Fired after a manual model-metadata override changes (context/output/
    /// capabilities). The chat's context badge reads the store directly, so
    /// without this signal a Settings edit would not recalculate the size
    /// until some unrelated event (C6, user report 2026-11-09).
    package static let modelMetadataChanged = Notification.Name("com.mycoder.modelMetadataChanged")
    /// Кнопка «Повторить сейчас» рядом со статусом ожидания (книга, п. 1.2):
    /// прерывает паузу перед следующей попыткой, не дожидаясь её конца.
    package static let retryNow = Notification.Name("com.mycoder.retryNow")
    /// Запрос догрузки тяжёлых частей сообщения (слоистая загрузка чата):
    /// userInfo["messageId"].
    package static let hydrateMessageParts = Notification.Name("com.mycoder.hydrateMessageParts")
}
