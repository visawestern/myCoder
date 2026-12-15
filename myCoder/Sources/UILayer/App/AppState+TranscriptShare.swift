import Foundation
import AppKit

/// «Поделиться стенограммой» из меню строки чата в сайдбаре.
///
/// Открытие чата за ~20 с (owner 2026-12-13): меню строки строило
/// `ShareLink(item: sessionTranscriptMarkdown(...))`. SwiftUI собирает
/// содержимое `Menu` вместе с телом строки, поэтому на КАЖДОЕ наведение и
/// перерисовку строки (выбор, бейджи, загрузка) вся история чата со всеми
/// результатами инструментов читалась из базы и склеивалась в Markdown на
/// главном потоке. Теперь стенограмма строится только по нажатию пункта.
extension AppState {
    /// - Input: id чата и, при наличии, вью-якорь для окна выбора.
    /// - Output: нет; показывает системное окно «Поделиться».
    /// - What: строит стенограмму по требованию и открывает
    ///   `NSSharingServicePicker` у курсора в ключевом окне.
    /// - Dependencies: `sessionTranscriptMarkdown`, AppKit.
    @MainActor
    package func shareSessionTranscript(sessionId: String) {
        guard let markdown = sessionTranscriptMarkdown(sessionId: sessionId),
              let window = NSApp.keyWindow ?? NSApp.mainWindow,
              let view = window.contentView else { return }
        let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let picker = NSSharingServicePicker(items: [markdown])
        picker.show(relativeTo: NSRect(origin: point, size: NSSize(width: 1, height: 1)),
                    of: view,
                    preferredEdge: .minY)
    }
}
