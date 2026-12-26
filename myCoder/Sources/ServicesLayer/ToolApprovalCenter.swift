import Foundation

import MyCoderCore
import MyCoderStorage
/// Process-wide queue of tool calls waiting for the user's verdict.
///
/// Each direct-model turn registers its approvals before rendering the
/// Allow/Deny cards, then awaits them one by one. A verdict may arrive before
/// the loop reaches that call (the user can answer queued cards in any
/// order), so verdicts are buffered. Sessions are tracked independently:
/// stopping one chat denies only that chat's queued calls, while approvals
/// from other chats keep waiting. Registrations also carry the assistant
/// message ID, so switching back to a chat can reattach its still-pending
/// cards after the message history is reloaded from the database.
@MainActor
package final class ToolApprovalCenter {

    private struct Registration {
        package let approval: PendingToolApproval
        package let sessionID: String
        package let assistantID: String
    }

    private var waiters: [String: CheckedContinuation<Bool, Never>] = [:]
    private var bufferedVerdicts: [String: Bool] = [:]
    private var registrations: [String: Registration] = [:]

    /// Шина событий API, куда уходят «ждёт подтверждения» и «решено».
    private let events: AppEventBus

    /// - Input: шина событий приложения.
    /// - Output: пустая очередь подтверждений.
    /// - What: одна очередь на `AppEnvironment` (книга, п. 3.4): у второго
    ///   движка или теста — своя, решения не пересекаются.
    /// - Dependencies: нет.
    package init(events: AppEventBus) {
        self.events = events
    }

    /// Registers an approval before its card becomes visible. Must happen
    /// before the user can resolve it, otherwise the verdict would be lost.
    /// - Input: `approval` — PendingToolApproval, `sessionID` — String, `assistantID` — String
    /// - Output: нет
    /// - What: Registers an approval before its card becomes visible. Must happen before the user can resolve it, otherwise the verdict would be lost.
    /// - Dependencies: `PendingToolApproval`, `Registration`, `SidebarAttentionNotification.post`, `AppEventBus`, `AppEventPayloads.approvalPayload`
    package func register(
        _ approval: PendingToolApproval,
        sessionID: String,
        assistantID: String
    ) {
        registrations[approval.id] = Registration(
            approval: approval,
            sessionID: sessionID,
            assistantID: assistantID
        )
        SidebarAttentionNotification.post()
        events.publish(
            "tool.approval.pending",
            payload: AppEventPayloads.approvalPayload(approval, sessionID: sessionID, assistantID: assistantID))
    }

    /// Suspends until the user resolves this approval. If a verdict was
    /// already buffered, returns it immediately.
    /// - Input: `id` — String
    /// - Output: Bool
    /// - What: Suspends until the user resolves this approval. If a verdict was already buffered, returns it immediately.
    /// - Dependencies: нет
    package func awaitVerdict(id: String) async -> Bool {
        if Task.isCancelled { resolve(id: id, approved: false) }
        if let buffered = bufferedVerdicts.removeValue(forKey: id) {
            registrations.removeValue(forKey: id)
            return !Task.isCancelled && buffered
        }
        guard !Task.isCancelled else { return false }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiters[id] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resolve(id: id, approved: false) }
        }
    }

    /// Delivers one verdict. A verdict for an approval that is not awaited
    /// yet is buffered; later `awaitVerdict(id:)` consumes it.
    /// - Input: `id` — String, `approved` — Bool
    /// - Output: нет
    /// - What: Delivers one verdict. A verdict for an approval that is not awaited yet is buffered; later `awaitVerdict(id:)` consumes it.
    /// - Dependencies: `AppEventBus`, `SidebarAttentionNotification.post`
    package func resolve(id: String, approved: Bool) {
        guard registrations[id] != nil || waiters[id] != nil else { return }
        let sessionID = registrations[id]?.sessionID ?? ""
        registrations.removeValue(forKey: id)
        events.publish(
            "tool.approval.resolved",
            payload: ["id": id, "approved": approved, "sessionId": sessionID])
        if let waiter = waiters.removeValue(forKey: id) {
            waiter.resume(returning: approved)
        } else {
            bufferedVerdicts[id] = approved
        }
        SidebarAttentionNotification.post()
    }

    /// Denies every queued approval belonging to one chat. Other chats keep
    /// their pending approvals untouched.
    /// - Input: `sessionID` — String
    /// - Output: нет
    /// - What: Denies every queued approval belonging to one chat. Other chats keep their pending approvals untouched.
    /// - Dependencies: нет
    package func cancelPending(in sessionID: String) {
        let ids = registrations.compactMap { id, registration in
            registration.sessionID == sessionID ? id : nil
        }
        for id in ids {
            resolve(id: id, approved: false)
        }
    }

    /// - Input: нет.
    /// - Output: все ожидающие разрешения (запрос, сессия, сообщение) по времени создания.
    /// - What: снимок для событийного API (`GET /api/events`, `approval.list`):
    ///   клиент видит, что именно ждёт решения, и отвечает `toolApproval.resolve`.
    /// - Dependencies: нет.
    package func allPendingApprovals() -> [(approval: PendingToolApproval, sessionID: String, assistantID: String)] {
        registrations.values
            .map { ($0.approval, $0.sessionID, $0.assistantID) }
            .sorted { $0.approval.createdAt < $1.approval.createdAt }
    }

    /// - Input: `sessionID`.
    /// - Output: одобрения сессии, старые первыми.
    /// - What: фильтрует регистрации по сессии и сортирует по createdAt.
    /// - Dependencies: `registrations`, `PendingToolApproval`.
    package func pendingApprovals(in sessionID: String) -> [PendingToolApproval] {
        registrations.values
            .filter { $0.sessionID == sessionID }
            .map(\.approval)
            .sorted { $0.createdAt < $1.createdAt }
    }

    /// - Input: `sessionID`.
    /// - Output: одобрения, сгруппированные по id ассистента.
    /// - What: группирует регистрации и сортирует внутри групп.
    /// - Dependencies: `registrations`, `PendingToolApproval`.
    package func pendingApprovalsByAssistant(in sessionID: String) -> [String: [PendingToolApproval]] {
        Dictionary(grouping: registrations.values.filter { $0.sessionID == sessionID },
                   by: \.assistantID)
            .mapValues { registrations in
                registrations.map(\.approval).sorted { $0.createdAt < $1.createdAt }
            }
    }

    /// Pending approvals grouped by assistant message id, matched against the
    /// assistant messages that are actually loaded. Chat history reloads can
    /// happen while the turn's session id is still being swapped, so matching
    /// on the assistant message id keeps the cards attached to their message
    /// instead of silently dropping them.
    /// - Input: `assistantIDs` — Set<String>
    /// - Output: [String: [PendingToolApproval]]
    /// - What: Pending approvals grouped by assistant message id, matched against the assistant messages that are actually loaded. Chat history reloads can happen while the turn's session id is still being swapped, so matching on the assistant message id keeps the cards attached to their message instead of silently dropping them.
    /// - Dependencies: `PendingToolApproval`
    package func pendingApprovals(matchingAssistantIDs assistantIDs: Set<String>) -> [String: [PendingToolApproval]] {
        Dictionary(grouping: registrations.values.filter { assistantIDs.contains($0.assistantID) },
                   by: \.assistantID)
            .mapValues { registrations in
                registrations.map(\.approval).sorted { $0.createdAt < $1.createdAt }
            }
    }

    /// - Input: `approvalID`.
    /// - Output: id ассистента или nil.
    /// - What: ищет регистрацию по approval.
    /// - Dependencies: `registrations`.
    package func assistantID(for approvalID: String) -> String? {
        registrations[approvalID]?.assistantID
    }

    /// - Input: `sessionID`.
    /// - Output: число ожидающих одобрений.
    /// - What: считает регистрации сессии.
    /// - Dependencies: `registrations`.
    package func pendingCount(in sessionID: String) -> Int {
        registrations.values.filter { $0.sessionID == sessionID }.count
    }
}
