import Foundation
import MyCoderCore
import MyCoderStorage

/// Диагностика потока (метаданные SSE, обновления, итерации агента).
/// Файловые записи Direct о запросах и строках потока не содержат адресов,
/// заголовков или тел; просмотр сырого ответа в интерфейсе не меняется.
/// Включается в настройках (General) или переменной окружения
/// `MYCODER_LOG_SSE=1` для отладки без UI; пишет в
/// `~/.mycoder/logs/diagnostics/` через общий `LogFile` с ротацией и
/// маскированием секретов (книга, п. 5.3).
package enum StreamDiagnostics {
    /// One per-stream sink; constructing the live default does not read settings.
    package struct Sink: Sendable {
        package let isEnabled: @Sendable () -> Bool
        package let log: @Sendable (String) -> Void
        package let logAgent: @Sendable (String) -> Void

        /// - Input: diagnostic enable and write functions, with an optional distinct agent channel.
        /// - Output: a sink used only to report stream diagnostics.
        /// - What: keeps the same live diagnostic path or an isolated test recorder.
        /// - Dependencies: none.
        package init(isEnabled: @escaping @Sendable () -> Bool,
                     log: @escaping @Sendable (String) -> Void,
                     logAgent: (@Sendable (String) -> Void)? = nil) {
            self.isEnabled = isEnabled
            self.log = log
            self.logAgent = logAgent ?? log
        }

        package static let live = Sink(isEnabled: { StreamDiagnostics.isEnabled },
                                       log: { StreamDiagnostics.log($0) },
                                       logAgent: { StreamDiagnostics.log($0, channel: .agent) })

        package static let disabled = Sink(isEnabled: { false }, log: { _ in })

        /// - Input: already formatted diagnostic metadata and its destination channel.
        /// - Output: no record when the captured owner disables diagnostics.
        /// - What: selects the owner's writer without accessing any other sink or preferences.
        /// - Dependencies: isEnabled, log, logAgent.
        package func record(_ line: String, channel: Channel = .sse) {
            guard isEnabled() else { return }
            switch channel {
            case .sse: log(line)
            case .agent: logAgent(line)
            }
        }
    }
    /// Канал диагностики: отдельные файлы для стрима и агентского цикла.
    package enum Channel: String {
        case sse
        case agent

        package var fileName: String { "\(rawValue).log" }
    }

    /// - Input: дом настроек и окружение процесса (в тестах подменяется).
    /// - Output: true, если диагностика включена.
    /// - What: env-переменная главнее; иначе — настройка приложения.
    /// - Dependencies: `AppSettings.load(from:)`.
    package static func diagnosticsEnabled(
        defaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if environment["MYCODER_LOG_SSE"] == "1" {
            return true
        }
        return AppSettings.load(from: defaults).diagnosticsEnabled
    }

    /// Совместимость с прежними call-site: включена ли диагностика сейчас.
    package static var isEnabled: Bool { diagnosticsEnabled() }

    /// - Input: byte count of the encoded request body.
    /// - Output: POST method and count, with no URL, headers or body text.
    /// - What: builds the metadata-only Direct request file trace.
    /// - Dependencies: none.
    package static func directRequestMetadata(bodyBytes: Int) -> String {
        "[REQ] POST bodyBytes=\(bodyBytes)"
    }

    /// - Input: UTF-8 byte count of one received stream line.
    /// - Output: SSE line count without response content.
    /// - What: builds the file trace without changing the line passed to the decoder.
    /// - Dependencies: none.
    package static func directStreamLineMetadata(bytes: Int) -> String {
        "[SSE] lineBytes=\(bytes)"
    }

    /// - Input: строка, канал, домашняя папка и дом настроек (для тестов).
    /// - Output: нет.
    /// - What: дописывает строку через `LogFile`, только когда диагностика
    ///   включена; ротация и маскирование секретов достаются от `LogFile`.
    /// - Dependencies: `diagnosticsEnabled`, `diagnosticURL`, `LogFile`.
    package static func log(_ line: String,
                            channel: Channel = .sse,
                            homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                            defaults: UserDefaults = .standard,
                            environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard diagnosticsEnabled(defaults: defaults, environment: environment) else { return }
        LogFile.append(line + "\n", to: diagnosticURL(channel: channel, homeDirectory: homeDirectory))
    }

    /// - Input: канал и домашняя папка.
    /// - Output: URL файла диагностики.
    /// - What: `~/.mycoder/logs/diagnostics/<канал>.log`.
    /// - Dependencies: `MyCoderPaths.appDir`.
    package static func diagnosticURL(channel: Channel,
                                      homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        MyCoderPaths.appDir(homeDirectory: homeDirectory)
            .appendingPathComponent("logs/diagnostics", isDirectory: true)
            .appendingPathComponent(channel.fileName)
    }
}

