import Foundation
import Observation
import MyCoderCore
import MyCoderServices

/// Reconstructible display rows belonging to one mounted workspace scene.
/// The chat panel's prewarm and paging writers and the displayed MessageRow
/// reader use this same store. It is not active chat, tool, or model state.
@MainActor
@Observable
package final class WorkspaceRenderedRowsPresentation {
    /// The same immutable identity as the scene's native text-pool lease.
    /// A direct mount without a pool has its own ID but no return authority.
    package let ownerID: UUID
    package let store = RenderedMessageStore()
    // Standalone passive mounts have no AppEnvironment. Ordinary workspace
    // rows keep the existing image-path cache and its independent policy.
    @ObservationIgnored private lazy var standaloneImagePaths = ChatImagePathExtractionCache()

    package init(ownerID: UUID) {
        self.ownerID = ownerID
    }

    /// - Input: mounted chat's message store and its passive scene cache, or the existing direct-mount fallback.
    /// - Output: the prewarm/paging destination is set to the same store used by scene rows.
    /// - What: active messages and shared AppEnvironment are not changed.
    /// - Dependencies: MessageStore, RenderedMessageStore.
    package static func bindPrewarm(_ messageStore: MessageStore, scene: WorkspaceRenderedRowsPresentation?,
                                   fallback: @autoclosure () -> RenderedMessageStore) {
        messageStore.renderedRows = scene?.store ?? fallback()
    }

    /// - Input: one displayed message, its pair key, project root and optional existing image-path cache.
    /// - Output: cached derived row, or freshly built data on a miss.
    /// - What: uses only this mounted scene's rendered pair store.
    /// - Dependencies: RenderedMessageStore, ChatImagePathExtractionCache.
    package func row(for message: Message, at key: RenderedMessageKey, projectRoot: String,
                     imagePaths: ChatImagePathExtractionCache?) -> RenderedRowData {
        store.row(for: message, at: key, projectRoot: projectRoot,
                  imagePaths: imagePaths ?? standaloneImagePaths)
    }
}
