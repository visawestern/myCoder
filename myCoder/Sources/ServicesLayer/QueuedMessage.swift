import Foundation
import Combine

import MyCoderCore
import MyCoderStorage
package struct QueuedMessage: Identifiable {
    package let id = UUID()
    package let text: String
    package let files: [FileInfo]
    package let images: [ClipboardImage]
    package let type: MessageType
    /// Chat the message was queued in. A queued send must land in that chat
    /// even if the user opened another one before it started.
    package let sessionID: String?
    /// Saved-chat admission never guesses a current selection for an unsaved item.
    package var savedChatID: String? {
        guard let sessionID, !sessionID.isEmpty, !sessionID.utf8.contains(0) else { return nil }
        return sessionID
    }
    /// При переносе того же сообщения в очередь отметка не сбрасывается.
    package let queuedSince: TurnTimeline.QueueStart
    /// Ожидаемая задача, породившая эту отправку (inline-директива
    /// оркестратора, F-ET-5): по ней queuedInline переводится в done при
    /// фактической обработке, а после рестарта переоценивается в очередь.
    package let expectedTaskID: UUID?

    package init(text: String, files: [FileInfo], images: [ClipboardImage], type: MessageType,
         sessionID: String?, expectedTaskID: UUID? = nil,
         queuedSince: TurnTimeline.QueueStart = .init()) {
        self.text = text
        self.files = files
        self.images = images
        self.type = type
        self.sessionID = sessionID
        self.expectedTaskID = expectedTaskID
        self.queuedSince = queuedSince
    }
}
