import Foundation

import MyCoderCore
import MyCoderStorage
/// JSON-представление вложений черновика чата (migration v8, колонка
/// `draft_attachments`).
///
/// Текст черновика хранится отдельной колонкой `draft_text` и пишется на
/// каждое нажатие; вложения (картинка — base64, файл — имя/тип/путь) идут
/// этим блобом и переписываются только когда изменились. Декод толерантен:
/// мусор, чужая версия и битые записи превращаются в пустой набор, а не в
/// ошибку запуска.
package enum ChatDraftPayload {

    private struct StoredImage: Codable {
        package let base64: String
        package let mimeType: String
    }

    private struct StoredFile: Codable {
        package let name: String
        package let type: String
        package let path: String?
    }

    private struct StoredDraft: Codable {
        package let v: Int
        package let images: [StoredImage]
        package let files: [StoredFile]
    }

    /// - Input: текущие картинки и файлы композера.
    /// - Output: JSON-строка для `draft_attachments`; nil, если вложений нет
    ///   (пустые base64 считаются отсутствующими).
    /// - What: кодирует версию формата, картинки как есть (base64 уже в
    ///   `ClipboardImage`), файлы — имя, rawValue типа и путь.
    /// - Dependencies: `ClipboardImage`, `FileInfo`, `JSONEncoder`.
    package static func encode(images: [ClipboardImage], files: [FileInfo]) -> String? {
        let storedImages = images
            .filter { !$0.base64.isEmpty }
            .map { StoredImage(base64: $0.base64, mimeType: $0.mimeType) }
        guard !storedImages.isEmpty || !files.isEmpty else { return nil }
        let draft = StoredDraft(
            v: 1,
            images: storedImages,
            files: files.map { StoredFile(name: $0.name, type: $0.type.rawValue, path: $0.path) }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(draft) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// - Input: `json` — значение колонки `draft_attachments` (может быть nil).
    /// - Output: восстановленные картинки и файлы; пустой набор при мусоре.
    /// - What: отбрасывает записи с невалидным base64; неизвестный тип файла
    ///   становится `.unknown`; версия формата не 1 — пустой набор.
    /// - Dependencies: `ClipboardImage`, `FileInfo`, `JSONDecoder`.
    package static func decode(_ json: String?) -> (images: [ClipboardImage], files: [FileInfo]) {
        guard let json, let data = json.data(using: .utf8),
              let draft = try? JSONDecoder().decode(StoredDraft.self, from: data),
              draft.v == 1 else { return ([], []) }
        let images = draft.images.compactMap { stored -> ClipboardImage? in
            guard !stored.base64.isEmpty,
                  Data(base64Encoded: stored.base64) != nil else { return nil }
            return ClipboardImage(base64: stored.base64, mimeType: stored.mimeType)
        }
        let files = draft.files.map { stored in
            FileInfo(name: stored.name,
                     type: FileType(rawValue: stored.type) ?? .unknown,
                     path: stored.path)
        }
        return (images, files)
    }
}
