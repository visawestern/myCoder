import Foundation

import MyCoderCore
import MyCoderServicesLogging

/// Метка-разделитель консоли между строками прошлых запусков и текущего
/// (книга, п. 7.2).
package enum ChatConsoleMarker: Equatable {
    /// Над первой строкой, прочитанной из файла прошлых запусков.
    case previousRun
    /// Над первой строкой текущего запуска, если выше была история.
    case currentRun

    /// Текст разделителя в стиле терминала.
    package var text: String {
        switch self {
        case .previousRun: return "── " + L.t("before restart") + " ──"
        case .currentRun: return "── " + L.t("this run") + " ──"
        }
    }
}

/// Строка списка консоли: разделитель или запись лога.
package enum ChatConsoleRow: Identifiable, Equatable {
    case marker(ChatConsoleMarker)
    case line(GenerationLogEntry)

    package var id: String {
        switch self {
        case .marker(.previousRun): return "marker-previous-run"
        case .marker(.currentRun): return "marker-current-run"
        case .line(let entry): return entry.id.uuidString
        }
    }
}

/// The console view can outlive a selected chat. Its filters cannot.
package struct ChatConsoleFilters {
    private let sessionID: String
    package var query = ""
    package var kinds: Set<ChatConsoleLineKind> = []

    package init(sessionID: String) {
        self.sessionID = sessionID
    }

    /// - Input: the session whose console is being rendered or edited.
    /// - Output: a selection owned by that session.
    /// - What: resets grep and chips together before displaying another chat.
    /// - Dependencies: none.
    package func scoped(to sessionID: String) -> Self {
        self.sessionID == sessionID ? self : Self(sessionID: sessionID)
    }
}

/// Чистая логика консоли чата: чипы-фильтры по виду строки и разметка
/// истории прошлых запусков. Вынесена из вью ради тестов без UI.
package enum ChatConsoleViewLogic {

    /// Виды строк, у которых есть чип-фильтр, в порядке показа.
    package static let filterKinds: [ChatConsoleLineKind] = [.request, .reply, .tool, .warning, .error]

    /// - Input: вид строки.
    /// - Output: подпись чипа с маркером вида.
    /// - What: локализованное имя вида строки для чипа-фильтра.
    /// - Dependencies: `L`.
    package static func chipTitle(_ kind: ChatConsoleLineKind) -> String {
        switch kind {
        case .request: return "→ " + L.t("Requests")
        case .reply: return "← " + L.t("Responses")
        case .tool: return "⚙︎ " + L.t("Tools")
        case .warning: return "⚠︎ " + L.t("Warnings")
        case .error: return "✗ " + L.t("Errors")
        case .normal: return L.t("Other")
        }
    }

    /// Тон статус-строки консоли.
    package enum StatusTone: Equatable {
        case ok, waiting, idle
    }

    /// Готовая статус-строка: текст и тон.
    package struct StatusLine: Equatable {
        package let text: String
        package let tone: StatusTone

        package init(text: String, tone: StatusTone) {
            self.text = text
            self.tone = tone
        }
    }

    /// - Input: фаза своего чата и дополнительная строка диагностики.
    /// - Output: текст и тон статус-строки.
    /// - What: диагностика имеет приоритет; без неё ожидание квоты/повтора
    ///   или одобрения отличается от активного запроса и от простоя.
    /// - Dependencies: TurnPhase.label, TurnPhase.isActive.
    package static func statusLine(phase: TurnPhase?, retryStatus: String?) -> StatusLine {
        if let retryStatus, !retryStatus.isEmpty {
            return StatusLine(text: retryStatus, tone: .waiting)
        }
        let tone: StatusTone
        switch phase {
        case .retrying, .awaitingApproval: tone = .waiting
        default: tone = phase?.isActive == true ? .ok : .idle
        }
        if let label = phase?.label, !label.isEmpty {
            return StatusLine(text: label, tone: tone)
        }
        return StatusLine(text: tone == .idle ? L.t("Idle") : L.t("Running…"), tone: tone)
    }

    /// - Input: записи сессии, текст фильтра `grep>` и выбранные чипы.
    /// - Output: записи в исходном порядке.
    /// - What: без выбранных чипов — все виды; с чипами — только строки
    ///   выбранных видов (`ChatConsoleLineKind.of`); затем фильтр по тексту.
    /// - Dependencies: `ChatConsoleLineKind`, `GenerationLogLogic.filtered`.
    package static func filtered(_ entries: [GenerationLogEntry], query: String,
                                 kinds: Set<ChatConsoleLineKind>) -> [GenerationLogEntry] {
        let byKind = kinds.isEmpty ? entries : entries.filter { kinds.contains(ChatConsoleLineKind.of($0.text)) }
        return GenerationLogLogic.filtered(byKind, query: query)
    }

    /// - Input: записи в хронологическом порядке (уже отфильтрованные).
    /// - Output: строки списка с разделителями.
    /// - What: перед первой строкой прошлых запусков — «до перезапуска»,
    ///   перед первой строкой текущего запуска после истории — «этот запуск».
    /// - Dependencies: `GenerationLogEntry.fromPreviousRun`.
    package static func rows(_ entries: [GenerationLogEntry]) -> [ChatConsoleRow] {
        var rows: [ChatConsoleRow] = []
        rows.reserveCapacity(entries.count + 2)
        var previousWasHistory = false
        for (index, entry) in entries.enumerated() {
            if entry.fromPreviousRun, index == 0 {
                rows.append(.marker(.previousRun))
            } else if !entry.fromPreviousRun, previousWasHistory {
                rows.append(.marker(.currentRun))
            }
            rows.append(.line(entry))
            previousWasHistory = entry.fromPreviousRun
        }
        return rows
    }
}
