import Foundation
import AppKit

import MyCoderCore
import MyCoderStorage
/// Чистая логика кликабельных путей в тексте ответа.
///
/// Проблема, которую закрывает этот модуль: путь подчёркивался фиолетовым,
/// но клик «ничего не делал», а курсор не менялся на палец. Причины:
/// 1) у пути не было атрибута `.link`, поэтому `NSTextView` не считал его
///    ссылкой (нет курсора-пальца и нет кликабельной зоны);
/// 2) меню открывалось в координатах окна, а `NSMenu.popUp` при `in: nil`
///    ждёт координаты экрана — меню уезжало за пределы видимой области;
/// 3) попадание в границу слова возвращало соседний символ, а не путь.
///
/// Здесь только чистые функции: построение ссылки своей схемы, разбор
/// ссылки обратно в путь, поиск кликабельных диапазонов и пересчёт
/// координат. Никакого UI и сети, поэтому модуль переносим и тестируем.
///
/// Входы: абсолютный путь / attributed-строка / точка в окне.
/// Выходы: ссылка `mycoder-file://…`, диапазоны, экранные координаты.
/// Зависимости: `Foundation`, `AppKit` (только `NSPoint`).
package enum ChatFileLinkLogic {

    /// Схема ссылок на файлы чата. Отличается от `https://` и `file://`,
    /// чтобы клик по пути не открывал файл стандартным поведением AppKit,
    /// а показывал наше меню «Открыть с помощью / Показать в Finder».
    package static let scheme = "mycoder-file"

    /// Превратить абсолютный путь в ссылку `mycoder-file`.
    ///
    /// Относительные и пустые пути не принимаются: в текст ответа попадают
    /// только разрешённые (`ChatFileOpenLogic.resolveFilePath`) абсолютные
    /// пути, поэтому безопасно требовать их и здесь.
    ///
    /// - Parameter path: абсолютный путь файла или папки.
    /// - Returns: `URL` со схемой `mycoder-file` или `nil`.
    /// - Input: `path` — String
    /// - Output: URL?
    /// - What: Превратить абсолютный путь в ссылку `mycoder-file`.
    /// - Dependencies: `URLComponents`
    package static func url(forPath path: String) -> URL? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.hasPrefix("/") else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.path = trimmed
        return components.url
    }

    /// Достать путь из ссылки `mycoder-file`.
    ///
    /// Делегаты AppKit отдают ссылку и как `URL`, и как `String`, поэтому
    /// функция принимает `Any?`. Чужие схемы (`https://`, `file://`, числа,
    /// строки-мусор) отвергаются — ни один не выдаётся за файл чата.
    /// Ссылки вида `mycoder-file://host/path` (непустой host) тоже
    /// отвергаются: путь чата всегда бесхозный (`mycoder-file:/path`).
    ///
    /// - Parameter link: значение атрибута `.link` (URL или String).
    /// - Returns: абсолютный путь или `nil`.
    /// - Input: `link` — Any?
    /// - Output: String?
    /// - What: Достать путь из ссылки `mycoder-file`.
    /// - Dependencies: `URLComponents`
    package static func path(fromLink link: Any?) -> String? {
        if let url = link as? URL {
            guard url.scheme?.lowercased() == scheme,
                  url.host == nil || (url.host ?? "").isEmpty else { return nil }
            let path = url.path
            return path.isEmpty ? nil : path
        }
        if let string = link as? String,
           let url = URLComponents(string: string),
           url.scheme?.lowercased() == scheme,
           url.host == nil || (url.host ?? "").isEmpty,
           !url.path.isEmpty {
            return url.path
        }
        return nil
    }

    /// Обычный путь файловой системы из того, что пришло в меню файла.
    ///
    /// - Input: путь, ссылка своей схемы (`mycoder-file:/путь`) или
    ///   `file://`-адрес.
    /// - Output: абсолютный путь без схемы и процентного кодирования.
    /// - What: S11 (owner 2026-12-12) — Quick Look и пункты меню получали
    ///   `mycoder-file:/…` как путь и ничего не открывали. Любая схема
    ///   снимается до обычного пути; обычный путь возвращается как есть.
    /// - Dependencies: `path(fromSchemePrefixedToken:)`.
    package static func plainFilePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let path = path(fromSchemePrefixedToken: trimmed) {
            return path.removingPercentEncoding ?? path
        }
        if trimmed.lowercased().hasPrefix("file://"), let url = URL(string: trimmed), url.isFileURL {
            return url.path
        }
        return trimmed
    }

    /// Диапазоны кликабельных путей в attributed-строке.
    ///
    /// Ищет атрибут `.chatFilePath` (абсолютный путь) и возвращает его
    /// диапазоны. Пустой результат — путей в тексте нет.
    ///
    /// - Parameter attributed: attributed-строка сообщения.
    /// - Returns: массив `NSRange` в порядке следования.
    /// - Input: `attributed` — NSAttributedString
    /// - Output: [NSRange]
    /// - What: Диапазоны кликабельных путей в attributed-строке.
    /// - Dependencies: `NSAttributedString`
    package static func clickableRanges(in attributed: NSAttributedString) -> [NSRange] {
        var ranges: [NSRange] = []
        attributed.enumerateAttribute(.chatFilePath, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
            if let path = value as? String, !path.isEmpty {
                ranges.append(range)
            }
        }
        return ranges
    }

    /// Путь под индексом символа, или `nil`.
    ///
    /// Индекс за пределами строки или отрицательный не считается попаданием.
    /// Возвращает путь строго для индекса ВНУТРИ диапазона: индекс на
    /// границе (сразу после пути) — это уже пробел/следующий символ.
    ///
    /// - Parameters:
    ///   - attributed: attributed-строка сообщения.
    ///   - index: индекс символа в строке.
    /// - Returns: абсолютный путь или `nil`.
    /// - Input: `attributed` — NSAttributedString, `index` — Int
    /// - Output: String?
    /// - What: Путь под индексом символа, или `nil`.
    /// - Dependencies: `NSAttributedString`
    package static func absolutePath(in attributed: NSAttributedString, at index: Int) -> String? {
        guard index >= 0, index < attributed.length else { return nil }
        return attributed.attribute(.chatFilePath, at: index, effectiveRange: nil) as? String
    }

    /// Перевести точку из координат окна в координаты экрана.
    ///
    /// `NSMenu.popUp(positioning:at:in:nil)` ждёт координаты ЭКРАНА. На
    /// macOS и окно, и экран считают Y снизу вверх, поэтому достаточно
    /// сложить точку окна с его началом координат на экране.
    ///
    /// - Parameters:
    ///   - windowOrigin: `window.frame.origin` (нижний левый угол окна).
    ///   - inWindow: точка в координатах окна (`convert(_, from: nil)`).
    /// - Returns: точка в глобальных координатах экрана.
    /// - Input: `windowOrigin` — NSPoint, `inWindow` — NSPoint
    /// - Output: NSPoint
    /// - What: Перевести точку из координат окна в координаты экрана.
    /// - Dependencies: `NSPoint`
    package static func screenPoint(windowOrigin: NSPoint, inWindow: NSPoint) -> NSPoint {
        NSPoint(x: windowOrigin.x + inWindow.x,
                y: windowOrigin.y + inWindow.y)
    }

    /// Распознать токен вида `mycoder-file:/абс/путь` (бесхозный, без host).
    /// Модель иногда возвращает файл как сырую ссылку своей схемы, например
    /// `mycoder-file:/Users/apple/aquarium_3d.html` (в т.ч. в кавычках).
    /// Такие токены должны показываться как обычный путь и быть кликабельными.
    ///
    /// Обрамляющие кавычки/скобки («», «"», «'», «(»…) допускаются и
    /// отрезаются: их отделяет `schemeTokenPartition`.
    ///
    /// - Parameter token: нетокен текста (непустая строка без пробелов).
    /// - Returns: абсолютный путь или `nil`.
    /// - Input: `token` — String
    /// - Output: String?
    /// - What: Распознать токен вида `mycoder-file:/абс/путь` (бесхозный, без host). Модель иногда возвращает файл как сырую ссылку своей схемы, например `mycoder-file:/Users/apple/aquarium_3d.html` (в т.ч. в кавычках). Такие токены должны показываться как обычный путь и быть кликабельными.
    /// - Dependencies: нет
    package static func path(fromSchemePrefixedToken token: String) -> String? {
        var candidate = token.trimmingCharacters(in: .whitespacesAndNewlines)
        // Срезаем одну обрамляющую пару (кавычки/скобки) до проверки схемы.
        let wrappers: Set<Character> = ["«", "»", "\"", "'", "(", ")", "[", "]"]
        // Не меньше двух символов: одиночная кавычка/скобка — это first и
        // last одновременно, и второе удаление падало на пустой строке
        // (краш 2026-11-30, SIGILL в removeLast).
        if candidate.count >= 2,
           let first = candidate.first, let last = candidate.last,
           wrappers.contains(first), wrappers.contains(last) {
            candidate.removeFirst()
            candidate.removeLast()
        }
        let lowered = candidate.lowercased()
        guard lowered.hasPrefix(scheme + ":") else { return nil }
        let path = String(candidate.dropFirst(scheme.count + 1))
        // Путь чата всегда бесхозный и с одиночным слэшем: `//host/…`
        // (синтаксис с host) и голый `mycoder-file:/` не принимаются.
        guard path.hasPrefix("/"), !path.hasPrefix("//"), path.count > 1 else { return nil }
        guard !path.lowercased().hasPrefix(scheme + ":") else { return nil }
        return path
    }

    /// Разделить токен `mycoder-file:/путь` на префикс (обёртки: кавычки/
    /// скобки до схемы) и суффикс (после пути), чтобы билдер отрисовал
    /// только путь кликабельным, а обёртки остались обычным текстом, и
    /// метка схемы не показывалась. Если метки схемы в токене нет, префикс
    /// — пустая строка.
    ///
    /// - Parameters:
    ///   - token: исходный токен.
    ///   - path: путь, распознанный `path(fromSchemePrefixedToken:)`.
    /// - Returns: пара (prefix, suffix) или `nil`, если путь в токене не
    ///   найден.
    /// - Input: `token` — String, `path` — String
    /// - Output: (prefix: String, suffix: String)?
    /// - What: Разделить токен `mycoder-file:/путь` на префикс (обёртки: кавычки/ скобки до схемы) и суффикс (после пути), чтобы билдер отрисовал только путь кликабельным, а обёртки остались обычным текстом, и метка схемы не показывалась. Если метки схемы в токене нет, префикс — пустая строка.
    /// - Dependencies: нет
    package static func schemeTokenPartition(_ token: String, path: String) -> (prefix: String, suffix: String)? {
        guard let pathRange = token.range(of: path) else { return nil }
        let prefix: String
        if let schemeRange = token.range(of: scheme + ":", options: .caseInsensitive) {
            prefix = String(token[..<schemeRange.lowerBound])
        } else {
            prefix = String(token[..<pathRange.lowerBound])
        }
        let suffix = String(token[pathRange.upperBound...])
        return (prefix, suffix)
    }
}
