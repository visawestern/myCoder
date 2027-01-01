import Foundation

package final class FileOpenTarget: NSObject {
    package let fileURL: URL
    package let applicationURL: URL?
    /// Путь от корня проекта для «Копировать относительный путь».
    package let relativePath: String?
    let browserAction: BrowserFileMenuAction?

    package init(fileURL: URL, applicationURL: URL?, relativePath: String? = nil,
                 browserAction: BrowserFileMenuAction? = nil) {
        self.fileURL = fileURL
        self.applicationURL = applicationURL
        self.relativePath = relativePath
        self.browserAction = browserAction
    }
}
