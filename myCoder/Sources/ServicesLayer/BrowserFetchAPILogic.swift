import Foundation
import CoreFoundation

import MyCoderCore
import MyCoderStorage
/// Validation/result formatting for the internal API. Validation completes
/// before the caller is allowed to acquire a bridge or start the engine.
package enum BrowserFetchAPILogic {
    /// - Input: `params` — аргументы вызова.
    /// - Output: скалярные строковые аргументы.
    /// - What: приводит String/NSNumber к строкам, остальное отбрасывает.
    /// - Dependencies: Foundation.
    package static func arguments(from params: [String: Any]) throws -> [String: String] {
        var scalars: [String: String] = [:]
        for (key, value) in params {
            if let text = value as? String {
                scalars[key] = text
            } else if let number = value as? NSNumber {
                if CFGetTypeID(number) == CFBooleanGetTypeID() {
                    scalars[key] = number.boolValue ? "true" : "false"
                } else if let integer = Int(number.stringValue) {
                    scalars[key] = String(integer)
                } else {
                    throw AppActionError.invalidParameter(key, "Expected a string, boolean or integer")
                }
            } else {
                throw AppActionError.invalidParameter(key, "Expected a string, boolean or integer")
            }
        }
        let normalized = WebToolProtocolEmulator.normalizedArguments(for: .browserFetch, from: scalars)
        guard let url = normalized["url"], !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AppActionError.missingParameter("url")
        }
        switch BrowserFetchPlanner.parse(normalized) {
        case .success:
            return normalized
        case .failure(let error):
            throw AppActionError.invalidParameter("browser_fetch", error.message)
        }
    }

    @MainActor
    /// - Input: `params`; `execute` — исполнитель нормализованных аргументов.
    /// - Output: словарь-результат с полями ответа.
    /// - What: нормализует аргументы, зовёт исполнителя и упаковывает вывод.
    /// - Dependencies: `arguments`, `result`.
    package static func perform(params: [String: Any],
                        execute: ([String: String]) async -> String) async throws -> [String: Any] {
        let normalized = try arguments(from: params)
        let output = await execute(normalized)
        return result(output: output)
    }

    /// Вкладка внутреннего API для browser_fetch.
    package static let tabKey = "internal-api|global|browser-fetch"

    @MainActor
    /// - Input: `params`, рабочая папка, уровень доступа и сервисы
    ///   инструментов приложения.
    /// - Output: словарь-результат с полями ответа.
    /// - What: исполняет browser_fetch исполнителем проекта во вкладке
    ///   внутреннего API (книга, п. 3.1: исполнение инструментов не в UI).
    ///   Мост берётся только после успешной проверки аргументов, поэтому
    ///   обычный жизненный цикл браузера сохраняется.
    /// - Dependencies: `perform`, `AntiBrowserTabManager`, `ProjectWebToolExecutor`.
    package static func performInApp(params: [String: Any], projectRoot: String,
                                      accessLevel: AccessLevel,
                                      services: ToolRuntimeServices) async throws -> [String: Any] {
        try await perform(params: params) { arguments in
            var executor = ProjectWebToolExecutor(projectRoot: projectRoot, accessLevel: accessLevel,
                                                  services: services)
            executor.bridge = AntiBrowserTabManager.shared.bridge(tabKey: tabKey)
            return await executor.execute(WebToolCall(name: WebEmulatedTool.browserFetch.rawValue,
                                                      arguments: arguments))
        }
    }

    /// - Input: `output` — текстовый вывод инструмента.
    /// - Output: словарь с текстом, флагом ошибки и вложенным изображением.
    /// - What: распознаёт `error:` и `ATTACHED_IMAGE:image/png:` в конце вывода.
    /// - Dependencies: `Data`, base64.
    package static func result(output: String) -> [String: Any] {
        let failed = output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("error:")
        let marker = "ATTACHED_IMAGE:image/png:"
        var image: Data?
        if let range = output.range(of: marker, options: .backwards) {
            let encoded = String(output[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let data = Data(base64Encoded: encoded), data.count > 8,
               Array(data.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10] {
                image = data
            }
        }
        var result: [String: Any] = ["ok": !failed, "output": output, "screenshot": image != nil]
        if let image { result["screenshotBytes"] = image.count }
        return result
    }
}
