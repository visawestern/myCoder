import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
/// Немедленная персистентность черновика композера (директива владельца
/// 2026-12-05: каждое нажатие — сразу в БД чата).
///
/// Прежний путь писал только текст и с дебаунсом 0.5 c — авария в этом окне
/// теряла последние символы, а вложения не сохранялись вовсе. Теперь вызов
/// `save` на каждое изменение ставит запись в последовательную очередь:
/// никаких дебаунсов и отменённых тасков, каждая версия пишется целиком.
/// Одинаковые подряд снапшоты (восстановление, повторные onChange) очередь
/// не плодят — дедуп по последнему сохранённому значению на сессию.
package final class ChatDraftWriter: Sendable {

    package static let shared = ChatDraftWriter()

    /// Снапшот одной сессии: нормализованный текст + JSON вложений.
    package struct Snapshot: Equatable, Sendable {
        package let text: String?
        package let attachmentsJSON: String?

        package init(text: String? = nil, attachmentsJSON: String? = nil) {
            self.text = text
            self.attachmentsJSON = attachmentsJSON
        }
    }

    private let queue = DispatchQueue(label: "com.mycoder.chat-draft-writer", qos: .utility)
    /// Последний записанный снапшот по сессиям; под `Mutex` (книга, п. 4.2).
    private let lastSaved = Mutex<[String: Snapshot]>([:])

    private init() {}

    /// - Input: `sessionID`, сырой текст композера, текущие картинки и файлы.
    /// - Output: нет — при изменившемся снапшоте запись уходит в очередь.
    /// - What: пустой текст нормализуется в nil; вложения кодируются
    ///   `ChatDraftPayload` (пустой набор — nil). Повтор того же снапшота
    ///   пропускается, поэтому восстановление черновика не переписывает БД.
    /// - Dependencies: `ChatDraftPayload.encode`, `DatabaseManager.setSessionDraft`.
    package func save(sessionID: String, text: String, images: [ClipboardImage], files: [FileInfo]) {
        let snapshot = Self.makeSnapshot(text: text, images: images, files: files)
        enqueueIfChanged(sessionID: sessionID, snapshot: snapshot)
    }

    /// - Input: `sessionID` — сессия, чей черновик очищается.
    /// - Output: нет — в очередь уходит очистка обеих колонок.
    /// - What: кэш сбрасывается синхронно, чтобы следующее изменение текста
    ///   в этой сессии снова записалось, а не съелось дедупом.
    /// - Dependencies: `DatabaseManager.setSessionDraft`.
    package func clear(sessionID: String) {
        lastSaved.withLock { $0[sessionID] = Snapshot(text: nil, attachmentsJSON: nil) }
        queue.async {
            try? DatabaseManager.shared.setSessionDraft(
                sessionId: sessionID, text: nil, attachmentsJSON: nil)
        }
    }

    /// - Input: `sessionID` — сессия для чтения.
    /// - Output: сохранённые `(text, attachmentsJSON)`; оба nil при отсутствии.
    /// - What: синхронное чтение из БД (вызывается из фонового Task загрузки
    ///   сессии, не с главного потока рендера).
    /// - Dependencies: `DatabaseManager.getSessionDraft`.
    package func load(sessionID: String) -> (text: String?, attachmentsJSON: String?) {
        (try? DatabaseManager.shared.getSessionDraft(sessionId: sessionID)) ?? (nil, nil)
    }

    /// - Input: `sessionID` и снапшот, только что восстановленный из БД.
    /// - Output: нет — запоминает снапшот как уже сохранённый.
    /// - What: предотвращает лишнюю перезапись при onChange, который прилетает
    ///   сразу после восстановления текста в композере.
    /// - Dependencies: нет (только кэш).
    package func prime(sessionID: String, snapshot: Snapshot) {
        lastSaved.withLock { $0[sessionID] = snapshot }
    }

    /// - Input: `text` — сырой текст; `images`/`files` — текущие вложения.
    /// - Output: нормализованный `Snapshot` (пустой текст → nil).
    /// - What: единственное место нормализации, общее для save и prime.
    /// - Dependencies: `ChatDraftPayload.encode`.
    package static func makeSnapshot(text: String, images: [ClipboardImage], files: [FileInfo]) -> Snapshot {
        Snapshot(text: text.isEmpty ? nil : text,
                 attachmentsJSON: ChatDraftPayload.encode(images: images, files: files))
    }

    /// - Input: `sessionID` и новый снапшот.
    /// - Output: нет — ставит запись в очередь, только если снапшот изменился.
    /// - What: сверка с кэшем и запись в него — одна секция `Mutex`; сама запись — на последовательной
    ///   очереди, поэтому порядок версий одной сессии сохраняется.
    /// - Dependencies: `DatabaseManager.setSessionDraft`.
    private func enqueueIfChanged(sessionID: String, snapshot: Snapshot) {
        let changed = lastSaved.withLock { saved -> Bool in
            guard saved[sessionID] != snapshot else { return false }
            saved[sessionID] = snapshot
            return true
        }
        guard changed else { return }
        queue.async {
            try? DatabaseManager.shared.setSessionDraft(
                sessionId: sessionID,
                text: snapshot.text,
                attachmentsJSON: snapshot.attachmentsJSON)
        }
    }
}
