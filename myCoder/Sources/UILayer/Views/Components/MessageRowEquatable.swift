import Foundation
import SwiftUI

/// The callback does not itself participate in row equality, but a change of
/// its store, history bridge or session must replace a retained row's action.
package struct MessagePartsHydrationAction: Equatable {
    let store: ObjectIdentifier
    let bridge: ObjectIdentifier
    let sessionID: String
    let visitID: UUID
    let run: @MainActor (String) -> Void
    let readToolResult: @MainActor (String, ToolResultReadReceipt) -> String?

    /// - Input: two row actions.
    /// - Output: true only for the same bound targets.
    /// - What: keeps unchanged visible rows cheap without retaining an old owner on a rebind.
    /// - Dependencies: none.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.store == rhs.store && lhs.bridge == rhs.bridge && lhs.sessionID == rhs.sessionID && lhs.visitID == rhs.visitID
    }
}

extension MessageRow: Equatable {
    /// Равенство входа строки для `.equatable()`: стрим-чанк одного
    /// сообщения не перерисовывает остальные строки чата (owner report
    /// 2026-12-06), а изменившаяся строка перерисовывается только сама.
    ///
    /// - Input: `lhs`, `rhs` — строки с входами.
    /// - Output: равны ли все входы, влияющие на рендер.
    /// - What: C3 (2026-12-12): поля сравниваются напрямую, а не через
    ///   хэш-отпечаток. Хэш читал целиком текст, части, base64-картинки и
    ///   сырые ответы КАЖДОЙ видимой строки на каждом проходе `body`
    ///   (каждый чанк стрима, каждый тик скролла). Прямое `==` у строк и
    ///   массивов с общим буфером (неизменённое сообщение) — O(1).
    /// - Dependencies: `MessageRenderEquality`.
    package static func == (lhs: MessageRow, rhs: MessageRow) -> Bool {
        // Only owner-bound tool rows observe their lite result revision.
        // The message render comparator and feed/scroll identities stay unchanged.
        let leftInspectorSnapshot = lhs.partsHydration == nil ? nil : lhs.message.liteToolResultSnapshotID
        let rightInspectorSnapshot = rhs.partsHydration == nil ? nil : rhs.message.liteToolResultSnapshotID
        return lhs.message.id == rhs.message.id
            && leftInspectorSnapshot == rightInspectorSnapshot
            && lhs.theme == rhs.theme && lhs.appearance == rhs.appearance
            && lhs.projectRoot == rhs.projectRoot
            && lhs.sessionID == rhs.sessionID
            && lhs.partsHydration == rhs.partsHydration
            && lhs.pairIndex == rhs.pairIndex
            && lhs.isHighlighted == rhs.isHighlighted
            && MessageRenderEquality.sameRender(lhs.message, rhs.message)
    }
}

/// Сравнение сообщений по полям, влияющим на рендер строки (C3).
package enum MessageRenderEquality {
    /// - Input: два сообщения.
    /// - Output: true, если строка чата для них рисуется одинаково.
    /// - What: те же поля, что входили в прежний отпечаток; дешёвые
    ///   сравнения идут первыми, текст и части — последними.
    /// - Dependencies: `sameParts`, `sameImages`, `sameApprovals`.
    package static func sameRender(_ lhs: Message, _ rhs: Message) -> Bool {
        guard lhs.isStreaming == rhs.isStreaming,
              lhs.toolProgress.cards == rhs.toolProgress.cards,
              lhs.isFinished == rhs.isFinished,
              lhs.tokensAdded == rhs.tokensAdded,
              lhs.tokensRemoved == rhs.tokensRemoved,
              lhs.pendingApprovalIsDestructive == rhs.pendingApprovalIsDestructive,
              lhs.serverID == rhs.serverID,
              lhs.agentName == rhs.agentName,
              lhs.pendingApprovalID == rhs.pendingApprovalID,
              lhs.pendingApprovalTool == rhs.pendingApprovalTool,
              lhs.pendingApprovalMessage == rhs.pendingApprovalMessage,
              lhs.contextSummary == rhs.contextSummary,
              lhs.sendInfo == rhs.sendInfo,
              lhs.recordedLocalPreparationAttempts == rhs.recordedLocalPreparationAttempts,
              lhs.toolResultMeta == rhs.toolResultMeta,
              lhs.litePartRecordIDs == rhs.litePartRecordIDs else { return false }
        guard sameFilePaths(lhs.files, rhs.files),
              sameApprovals(lhs.pendingApprovals, rhs.pendingApprovals),
              sameImages(lhs.attachedImages, rhs.attachedImages),
              lhs.rawResponses == rhs.rawResponses,
              lhs.reasoningSegments == rhs.reasoningSegments,
              lhs.reasoning == rhs.reasoning,
              lhs.content == rhs.content else { return false }
        return sameParts(lhs.parts, rhs.parts)
    }

    /// - Input: прикреплённые файлы двух сообщений.
    /// - Output: true, если пути совпадают по порядку.
    /// - What: строка показывает файлы по пути; `nil` и пусто равны.
    /// - Dependencies: нет.
    package static func sameFilePaths(_ lhs: [FileInfo]?, _ rhs: [FileInfo]?) -> Bool {
        let left = lhs ?? []
        let right = rhs ?? []
        guard left.count == right.count else { return false }
        for (a, b) in zip(left, right) where a.path != b.path {
            return false
        }
        return true
    }

    /// - Input: части двух сообщений.
    /// - Output: true, если части совпадают по содержимому.
    /// - What: поэлементное сравнение без хэширования текста и картинок.
    /// - Dependencies: `samePart`.
    package static func sameParts(_ lhs: [MessagePartContent], _ rhs: [MessagePartContent]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for index in lhs.indices where !samePart(lhs[index], rhs[index]) {
            return false
        }
        return true
    }

    /// - Input: две части.
    /// - Output: true, если вид и содержимое совпадают.
    /// - What: сравнение по случаям `MessagePartContent`.
    /// - Dependencies: нет.
    package static func samePart(_ lhs: MessagePartContent, _ rhs: MessagePartContent) -> Bool {
        switch (lhs, rhs) {
        case let (.text(a), .text(b)),
             let (.reasoning(a), .reasoning(b)),
             let (.orchestratorNote(a), .orchestratorNote(b)),
             let (.compiledContext(a), .compiledContext(b)):
            return a == b
        case let (.toolCall(name1, args1, result1, call1), .toolCall(name2, args2, result2, call2)):
            return name1 == name2 && args1 == args2 && result1 == result2 && call1 == call2
        case (.stepStart, .stepStart), (.stepFinish, .stepFinish):
            return true
        case let (.image(data1, mime1), .image(data2, mime2)):
            return mime1 == mime2 && data1 == data2
        case let (.routeInfo(chips1), .routeInfo(chips2)):
            return chips1 == chips2
        case let (.contextAssembly(a), .contextAssembly(b)):
            return a == b
        default:
            return false
        }
    }

    /// - Input: вложенные картинки двух сообщений.
    /// - Output: true, если id, тип и данные совпадают.
    /// - What: замена картинки тем же количеством тоже заметна.
    /// - Dependencies: нет.
    package static func sameImages(_ lhs: [ClipboardImage]?, _ rhs: [ClipboardImage]?) -> Bool {
        let left = lhs ?? []
        let right = rhs ?? []
        guard left.count == right.count else { return false }
        for (a, b) in zip(left, right) {
            guard a.id == b.id, a.mimeType == b.mimeType, a.base64 == b.base64 else { return false }
        }
        return true
    }

    /// - Input: ожидающие одобрения двух сообщений.
    /// - Output: true, если карточки одобрения рисуются одинаково.
    /// - What: id, вызов, инструмент, текст, доступ, разрушительность.
    /// - Dependencies: нет.
    package static func sameApprovals(_ lhs: [PendingToolApproval], _ rhs: [PendingToolApproval]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (a, b) in zip(lhs, rhs) {
            guard a.id == b.id, a.callID == b.callID, a.tool == b.tool,
                  a.message == b.message, a.accessGrant == b.accessGrant,
                  a.isDestructive == b.isDestructive else { return false }
        }
        return true
    }
}
