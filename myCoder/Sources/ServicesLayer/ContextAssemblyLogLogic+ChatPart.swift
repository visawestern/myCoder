import Foundation

import MyCoderCore
import MyCoderStorage
/// Часть сообщения со спойлером сборки контекста: журнал ↔ Core-отчёт.
extension ContextAssemblyLogLogic {

    /// Снимок журнала для хранения в сообщении (часть `.contextAssembly`).
    ///
    /// - Input: `log` — финализированный журнал сборки.
    /// - Output: Core-структура `ContextAssemblyReport` с теми же записями.
    /// - What: переносит реальные поля журнала в Codable-структуру Core,
    ///   чтобы ServicesLayer не протекал в Core и сообщение переживало
    ///   сохранение/загрузку.
    /// - Dependencies: `ContextAssemblyLogLogic`, `ContextAssemblyReport`.
    package static func report(from log: Log) -> ContextAssemblyReport {
        let duration: Int?
        if let startedAt = log.startedAt, let finishedAt = log.finishedAt {
            duration = max(0, Int((finishedAt.timeIntervalSince(startedAt) * 1000).rounded()))
        } else {
            duration = nil
        }
        return ContextAssemblyReport(
            entries: log.entries.map { entry in
                ContextAssemblyReport.Entry(
                    id: entry.id.uuidString,
                    key: entry.key,
                    title: entry.title,
                    request: entry.request,
                    processing: entry.processing,
                    result: entry.result,
                    status: reportStatus(entry.status),
                    durationMilliseconds: entry.durationMilliseconds
                )
            },
            summary: log.summary,
            durationMilliseconds: duration
        )
    }

    /// Записи журнала для переиспользования `ContextAssemblyEntryRow` в
    /// спойлере чата.
    ///
    /// - Input: `report` — сохранённый отчёт части сообщения.
    /// - Output: `[Entry]` с теми же id, статусами и длительностями.
    /// - What: восстанавливает модель UI-строки из Core-структуры; длительность
    ///   выражена через пару startedAt/finishedAt, которую считает `Entry`.
    /// - Dependencies: `ContextAssemblyReport`.
    package static func displayEntries(from report: ContextAssemblyReport) -> [Entry] {
        let epoch = Date(timeIntervalSince1970: 0)
        return report.entries.map { entry in
            let id = UUID(uuidString: entry.id) ?? UUID()
            return Entry(
                id: id,
                key: entry.key,
                title: entry.title,
                request: entry.request,
                processing: entry.processing,
                result: entry.result,
                status: logStatus(entry.status),
                startedAt: epoch,
                finishedAt: entry.durationMilliseconds.map {
                    epoch.addingTimeInterval(Double($0) / 1000)
                }
            )
        }
    }

    /// - Input: `reportStatus` — статус записи журнала.
    /// - Output: статус Core-отчёта.
    /// - What: прямое соответствие статусов один к одному.
    /// - Dependencies: нет.
    private static func reportStatus(_ status: Status) -> ContextAssemblyReport.Status {
        switch status {
        case .running: return .running
        case .done: return .done
        case .warning: return .warning
        case .failed: return .failed
        case .skipped: return .skipped
        }
    }

    /// - Input: `logStatus` — статус Core-отчёта.
    /// - Output: статус записи журнала.
    /// - What: прямое соответствие статусов один к одному.
    /// - Dependencies: нет.
    private static func logStatus(_ status: ContextAssemblyReport.Status) -> Status {
        switch status {
        case .running: return .running
        case .done: return .done
        case .warning: return .warning
        case .failed: return .failed
        case .skipped: return .skipped
        }
    }
}
