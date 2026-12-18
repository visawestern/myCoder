import Foundation

import MyCoderCore
import MyCoderStorage
extension SpecWizardSession {
    @discardableResult
    /// - Input: id ноды и статус.
    /// - Output: true, если статус применён.
    /// - What: проверяет допустимость статуса, пишет в store и ошибку.
    /// - Dependencies: `allowedNodeStatuses`, `store`.
    package func updateNodeStatus(nodeID: String, status: String) -> Bool {
        guard Self.allowedNodeStatuses.contains(status) else {
            errorMessage = "Unknown node status \(status)"
            return false
        }
        guard let revision = latestRevision,
              nodes.contains(where: { $0.id == nodeID }) else {
            errorMessage = "Node not found in the latest revision"
            return false
        }
        if status == "running", nextRunnableNode()?.id != nodeID {
            errorMessage = "Only the next runnable task can start"
            return false
        }
        do {
            let now = Int64(Date().timeIntervalSince1970)
            guard try store.updateNodeStatus(nodeID: nodeID, status: status, updatedAt: now) else {
                errorMessage = "Node not found"
                return false
            }
            nodes = try store.nodes(revisionID: revision.id)
            appendHistory(action: "node_status_changed",
                          entityType: "node",
                          entityID: nodeID,
                          payloadJSON: "{\"status\":\"\(status)\",\"revision\":\(revision.version)}")
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// - Input: нет.
    /// - Output: следующая запускаемая нода или nil.
    /// - What: спрашивает store по последней ревизии.
    /// - Dependencies: `latestRevision`, `store`.
    package func nextRunnableNode() -> ProjectSpecNode? {
        guard let revision = latestRevision else { return nil }
        return try? store.nextRunnableNode(revisionID: revision.id)
    }

    /// - Input: id ноды.
    /// - Output: true, если ноду можно начать кодить.
    /// - What: требует pending-статус и совпадение с nextRunnableNode.
    /// - Dependencies: `latestRevision`, `nodes`, `nextRunnableNode`.
    package func canStartCoding(nodeID: String) -> Bool {
        guard latestRevision != nil,
              let node = nodes.first(where: { $0.id == nodeID }),
              node.status == "pending" else { return false }
        return nextRunnableNode()?.id == nodeID
    }

    /// - Input: id ноды.
    /// - Output: промпт для кодинга или nil.
    /// - What: находит ноду и собирает промпт; ошибка при отсутствии.
    /// - Dependencies: `nodes`, `errorMessage`, `ProjectSpecNode`.
    package func codingPrompt(for nodeID: String) -> String? {
        guard let node = nodes.first(where: { $0.id == nodeID }) else {
            errorMessage = "Node not found in the latest revision"
            return nil
        }
        return SpecNodeExecutionLogic.codingPrompt(
            node: node,
            specification: specification,
            projectPath: projectPath
        )
    }

    /// Starts the next runnable task: marks it running, links the chat session
    /// and returns the coder prompt. The caller creates and sends into the chat.
    @discardableResult
    /// - Input: `nodeID` — String, `sessionID` — String
    /// - Output: String?
    /// - What: Starts the next runnable task: marks it running, links the chat session and returns the coder prompt. The caller creates and sends into the chat.
    /// - Dependencies: `Only`
    package func startCoding(nodeID: String, sessionID: String) -> String? {
        guard let prompt = codingPrompt(for: nodeID) else { return nil }
        guard canStartCoding(nodeID: nodeID) else {
            errorMessage = "Only the next runnable task can start"
            return nil
        }
        guard updateNodeStatus(nodeID: nodeID, status: "running") else { return nil }
        guard linkSession(sessionID, toNode: nodeID, state: "active") else {
            _ = updateNodeStatus(nodeID: nodeID, status: "pending")
            return nil
        }
        appendHistory(
            action: "node_coding_started",
            entityType: "node",
            entityID: nodeID,
            payloadJSON: "{\"sessionId\":\"\(sessionID)\"}"
        )
        return prompt
    }

    /// Manual verification result. Done/skipped unlocks dependents; failed or
    /// blocked keeps them locked until the user retries.
    @discardableResult
    /// - Input: `nodeID` — String, `status` — String
    /// - Output: Bool
    /// - What: Manual verification result. Done/skipped unlocks dependents; failed or blocked keeps them locked until the user retries.
    /// - Dependencies: `Unsupported`
    package func finishNode(nodeID: String, status: String) -> Bool {
        guard ["done", "failed", "blocked", "skipped"].contains(status) else {
            errorMessage = "Unsupported completion status \(status)"
            return false
        }
        guard updateNodeStatus(nodeID: nodeID, status: status) else { return false }
        let now = Int64(Date().timeIntervalSince1970)
        for link in nodeSessions(for: nodeID) where link.state == "active" {
            _ = try? store.updateNodeSessionState(
                nodeID: nodeID,
                sessionID: link.sessionID,
                state: status,
                updatedAt: now
            )
        }
        appendHistory(
            action: "node_finished",
            entityType: "node",
            entityID: nodeID,
            payloadJSON: "{\"status\":\"\(status)\"}"
        )
        return true
    }

    @discardableResult
    /// - Input: id ноды.
    /// - Output: true, если повтор запущен.
    /// - What: разрешает retry только failed/blocked и обновляет статус.
    /// - Dependencies: `nodes`, `updateNodeStatus`.
    package func retryNode(nodeID: String) -> Bool {
        guard let node = nodes.first(where: { $0.id == nodeID }),
              ["failed", "blocked"].contains(node.status) else {
            errorMessage = "Only a failed or blocked task can be retried"
            return false
        }
        return updateNodeStatus(nodeID: nodeID, status: "pending")
    }

    @discardableResult
    /// - Input: id сессии, id ноды, состояние.
    /// - Output: true, если связь создана.
    /// - What: проверяет ревизию и ноду, создаёт связь и ошибку при промахе.
    /// - Dependencies: `latestRevision`, `nodes`, `store`.
    package func linkSession(_ sessionID: String, toNode nodeID: String, state: String = "active") -> Bool {
        guard let revision = latestRevision,
              nodes.contains(where: { $0.id == nodeID }) else {
            errorMessage = "Node not found in the latest revision"
            return false
        }
        let now = Int64(Date().timeIntervalSince1970)
        let link = ProjectSpecNodeSession(
            id: UUID().uuidString,
            projectID: projectID,
            nodeID: nodeID,
            sessionID: sessionID,
            state: state,
            createdAt: now,
            updatedAt: now
        )
        do {
            try store.linkNodeSession(link)
            appendHistory(action: "node_session_linked",
                          entityType: "node",
                          entityID: nodeID,
                          payloadJSON: "{\"sessionId\":\"\(sessionID)\",\"revision\":\(revision.version)}")
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// - Input: id ноды.
    /// - Output: связанные сессии или [].
    /// - What: читает из store с защитой от ошибки.
    /// - Dependencies: `store`.
    package func nodeSessions(for nodeID: String) -> [ProjectSpecNodeSession] {
        (try? store.nodeSessions(nodeID: nodeID)) ?? []
    }

    /// - Input: нет.
    /// - Output: ревизии проекта или [].
    /// - What: читает из store по projectID.
    /// - Dependencies: `store`, `projectID`.
    package func revisionHistory() -> [ProjectSpecRevision] {
        (try? store.revisions(projectID: projectID)) ?? []
    }
}
