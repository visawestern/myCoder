import Foundation
import Testing
import MyCoderTestSupport

/// Книга улучшений, п. 6.6: тесты API и удалённого доступа не делят порты
/// между процессами параллельного прогона. Серверы в тестах слушают порт 0,
/// клиент берёт порт, который ОС выдала слушателю. Фиксированный номер —
/// единственное оговорённое исключение: тест занятого порта, где номер
/// выдала ОС сокету-блокировщику.
///
/// Охрана читает исходники всех тестовых целей (включая ручные) и общих
/// помощников и ловит три вида нарушений:
/// - старт REST- или удалённого сервера не на `port: 0` (в том числе без
///   порта — это штатный фиксированный порт приложения);
/// - числовой литерал порта в клиентских вызовах и BSD-сокетах;
/// - штатные порты приложения числом, а не именованной константой.
/// Конфигурационные тесты (порт как данные провайдера) сокетов не открывают
/// и сюда не входят.
@Suite("Порты в тестах только от ОС (книга, п. 6.6)")
struct TestPortLiteralGuardTests {

    /// Каталоги тестовых целей и общих помощников.
    static let testDirectories = [
        "myCoder/Tests", "myCoder/CoreTests", "myCoder/ServicesTests",
        "myCoder/StorageTests", "myCoder/LintTests", "myCoder/ManualTests",
        "myCoder/ServicesExecutionTests", "myCoder/ServicesLoggingTests",
        "myCoder/TestSupport",
    ]

    /// Метка оговорённого исключения; ставится в комментарии над стартом.
    static let exceptionMarker = "Исключение п. 6.6"

    /// Сколько строк над нарушением ищется метка исключения.
    static let exceptionWindow = 16

    /// Закрытый список исключений: файл → число стартов на ненулевом порту.
    static let allowedExceptions: [String: Int] = [
        "myCoder/Tests/RemoteHardeningTests.swift": 2
    ]

    /// Найденное нарушение.
    struct Violation: Equatable, CustomStringConvertible {
        enum Rule: String { case serverPort, clientLiteralPort, productionPort }
        let line: Int
        let rule: Rule
        var description: String { "строка \(line): \(rule.rawValue)" }
    }

    @Test("В тестах нет фиксированных портов, кроме оговорённого теста занятости")
    func noFixedPortsOutsideException() throws {
        let ownName = URL(fileURLWithPath: #filePath).lastPathComponent
        var found: [String] = []
        var exceptionUse: [String: Int] = [:]
        for directory in Self.testDirectories {
            let root = RepoRoot.url.appendingPathComponent(directory)
            guard let enumerator = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in enumerator
            where file.pathExtension == "swift" && file.lastPathComponent != ownName {
                let text = try String(contentsOf: file, encoding: .utf8)
                // Путь от корня репозитория: по имени каталога цели, а не по
                // длине префикса — перечислитель может вернуть путь через симлинк.
                guard let start = file.path.range(of: "/" + directory + "/") else { continue }
                let relative = String(file.path[start.lowerBound...].dropFirst())
                let lines = text.components(separatedBy: "\n")
                for violation in Self.violations(in: text) {
                    if violation.rule == .serverPort, Self.allowedExceptions[relative] != nil,
                       Self.isMarkedException(line: violation.line, lines: lines) {
                        exceptionUse[relative, default: 0] += 1
                    } else {
                        found.append("\(relative) \(violation)")
                    }
                }
            }
        }
        #expect(found.isEmpty,
                "фиксированный порт в тестах — слушай порт 0 и бери выданный ОС: \(found)")
        for (file, allowed) in Self.allowedExceptions {
            #expect(exceptionUse[file, default: 0] == allowed,
                    "\(file): исключений \(exceptionUse[file, default: 0]) вместо \(allowed) — обнови закрытый список")
        }
    }

    // MARK: - Правила проверены с двух сторон

    @Test("Ловит старт сервера на фиксированном или штатном порту")
    func catchesFixedServerStart() {
        let code = """
        let server = MyCoderAPIServer()
        server.start(port: 18766)
        server.start()
        try server.startRemote(port: 9891, sessionKey: key)
        try server.startRemote(sessionKey: key)
        _ = try router.startRemoteServer(server: server,
                                         port: 9878, tokenStore: store)
        MyCoderAPIServer.shared.start()
        """
        let found = Self.violations(in: code).filter { $0.rule == .serverPort }.map(\.line).sorted()
        #expect(found == [2, 3, 4, 5, 6, 8])
    }

    @Test("Ловит литерал порта у клиента и сокетов")
    func catchesLiteralClientPort() {
        let code = """
        _ = try await client.connect(host: "127.0.0.1", port: 9877, token: "t", sessionKey: k)
        let connection = NWConnection(host: "127.0.0.1", port: 9, using: .tcp)
        let endpoint = NWEndpoint.Port(rawValue: 28766)
        let blocker = try occupyPort(9900)
        address.sin_port = UInt16(9901).bigEndian
        """
        let found = Self.violations(in: code).filter { $0.rule == .clientLiteralPort }.map(\.line).sorted()
        #expect(found == [1, 2, 3, 4, 5])
    }

    @Test("Ловит штатный порт числом, но не в комментарии")
    func catchesProductionPortOutsideComments() {
        let code = """
        // Реальное приложение слушает 8766.
        let base = "http://127.0.0.1:8766" // штатный 8766
        let remote = 8767
        let other = 18766
        """
        let found = Self.violations(in: code).filter { $0.rule == .productionPort }.map(\.line).sorted()
        #expect(found == [2, 3])
    }

    @Test("Принимает порт 0, порт от ОС и именованные константы")
    func acceptsOSAssignedPorts() {
        let code = """
        let server = MyCoderAPIServer()
        server.start(port: 0)
        try server.startRemote(port: 0, sessionKey: key)
        _ = try router.startRemoteServer(server: server, port: 0,
                                         tokenStore: store)
        let bound = try await waitBound { server.boundPort() }
        _ = try await client.connect(host: "127.0.0.1", port: bound, token: "t", sessionKey: k)
        let connection = NWConnection(host: "127.0.0.1", port: .any, using: .tcp)
        let blocker = try occupyPort(0)
        let header = "Host: 127.0.0.1:\\(MyCoderAPIServer.fixedPort)"
        let listener = try NWListener(using: .tcp)
        let provider = LocalProviderConfig(kind: .ollama, host: "127.0.0.1", port: 11434)
        """
        #expect(Self.violations(in: code).isEmpty)
    }

    @Test("Исключение засчитывается только с меткой рядом со стартом")
    func exceptionNeedsNearbyMarker() {
        let marked = ["// \(Self.exceptionMarker): тест занятости", "let port = try localPort(of: fd)",
                      "try server.startRemote(port: port, sessionKey: key)"]
        #expect(Self.isMarkedException(line: 3, lines: marked))
        let far = ["// \(Self.exceptionMarker)"] + Array(repeating: "", count: Self.exceptionWindow + 1)
            + ["try server.startRemote(port: port, sessionKey: key)"]
        #expect(!Self.isMarkedException(line: far.count, lines: far))
    }

    // MARK: - Сканер

    /// Нарушения правил портов в тексте одного тестового файла.
    ///
    /// - Input: исходный текст Swift.
    /// - Output: нарушения с номерами строк (с 1), сгруппированные по правилам.
    /// - What: убирает комментарии, затем ищет: старты REST/удалённого сервера без `port: 0` (и действие `remote.server.start`, которое поднимает штатный порт); числовой порт в клиентских вызовах, `NWEndpoint.Port`, `occupyPort`/`loopback`, `sin_port`; штатные 8766/8767 числом.
    /// - Dependencies: `NSRegularExpression`, `codeWithoutComments`, `callArguments`, `lineNumber`.
    static func violations(in text: String) -> [Violation] {
        let code = codeWithoutComments(text)
        let units = Array(code.utf16)
        var result: [Violation] = []
        for offset in matches(#"(?<![0-9])876[67](?![0-9])"#, in: code) {
            result.append(Violation(line: lineNumber(of: offset, in: units), rule: .productionPort))
        }
        let serverNames = captures(
            #"\b(?:let|var)\s+(\w+)\s*(?::\s*MyCoderAPIServer\b|=\s*MyCoderAPIServer\s*(?:\(\s*\)|\.shared))"#,
            in: code)
        var serverCalls = [#"(?<![\w])startRemote\("#, #"(?<![\w])startRemoteServer\("#,
                           #"MyCoderAPIServer\.shared\.start\("#]
        serverCalls += Set(serverNames).sorted().map { #"\b"# + NSRegularExpression.escapedPattern(for: $0) + #"\.start\("# }
        for pattern in serverCalls {
            for offset in matches(pattern, in: code) {
                let arguments = callArguments(in: units, from: offset)
                if matches(#"\bport:\s*0\b(?![.\w])"#, in: arguments).isEmpty {
                    result.append(Violation(line: lineNumber(of: offset, in: units), rule: .serverPort))
                }
            }
        }
        for offset in matches(#""remote\.server\.start""#, in: code) {
            result.append(Violation(line: lineNumber(of: offset, in: units), rule: .serverPort))
        }
        let clientCalls = ["NWConnection", "connect", "makeRequest", "rawExchange",
                           "waitUntilListening", "waitUntilRefused", "status", "roundTrip", "waitUntilReady"]
        var clientOffsets: [Int] = []
        for name in clientCalls {
            for offset in matches(#"(?<![\w])"# + name + #"\("#, in: code)
            where !matches(#"\bport:\s*[1-9][0-9_]*\b"#, in: callArguments(in: units, from: offset)).isEmpty {
                clientOffsets.append(offset)
            }
        }
        for pattern in [#"(?<![\w])(?:occupyPort|loopback)\(\s*[1-9]"#,
                        #"NWEndpoint\.Port\(\s*(?:rawValue|integerLiteral):\s*[1-9]"#,
                        #"sin_port\s*=\s*(?:UInt16\(\s*)?[1-9]"#] {
            clientOffsets += matches(pattern, in: code)
        }
        for offset in clientOffsets.sorted() {
            result.append(Violation(line: lineNumber(of: offset, in: units), rule: .clientLiteralPort))
        }
        return result
    }

    /// Стоит ли метка исключения в окне над строкой нарушения.
    ///
    /// - Input: номер строки нарушения (с 1) и строки файла.
    /// - Output: true — метка найдена не выше `exceptionWindow` строк.
    /// - What: окно ограничено, чтобы одна метка не покрывала весь файл.
    /// - Dependencies: `exceptionMarker`, `exceptionWindow`.
    static func isMarkedException(line: Int, lines: [String]) -> Bool {
        let upper = min(line, lines.count)
        let lower = max(0, upper - exceptionWindow)
        guard lower < upper else { return false }
        return lines[lower..<upper].contains { $0.contains(exceptionMarker) }
    }

    /// Текст без комментариев, с прежней нумерацией строк.
    ///
    /// - Input: исходный текст.
    /// - Output: текст, где строки-комментарии пусты, а хвост ` // …` отрезан.
    /// - What: `//` внутри адреса (`http://`) не трогается — перед ним нет пробела.
    /// - Dependencies: нет.
    static func codeWithoutComments(_ text: String) -> String {
        text.components(separatedBy: "\n").map { line -> String in
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { return "" }
            guard let range = line.range(of: #"(^|\s)//.*$"#, options: .regularExpression) else { return line }
            return String(line[..<range.lowerBound])
        }.joined(separator: "\n")
    }

    /// Аргументы вызова, открытого скобкой в конце совпадения.
    ///
    /// - Input: код в UTF-16 и смещение начала совпадения `имя(`.
    /// - Output: текст между парными скобками (не длиннее 600 единиц).
    /// - What: считает вложенность скобок, поэтому вызов на нескольких строках читается целиком.
    /// - Dependencies: нет.
    static func callArguments(in units: [UInt16], from offset: Int) -> String {
        guard offset < units.count, let open = units[offset...].firstIndex(of: UInt16(UInt8(ascii: "("))) else { return "" }
        var depth = 0
        var index = open
        while index < units.count, index < open + 600 {
            if units[index] == UInt16(UInt8(ascii: "(")) { depth += 1 }
            if units[index] == UInt16(UInt8(ascii: ")")) {
                depth -= 1
                if depth == 0 { break }
            }
            index += 1
        }
        return String(decoding: units[(open + 1)..<min(index, units.count)], as: UTF16.self)
    }

    /// Смещения (UTF-16) всех совпадений шаблона.
    ///
    /// - Input: регулярное выражение и текст.
    /// - Output: начала совпадений по порядку.
    /// - What: неверный шаблон — ошибка теста, а не пустой результат.
    /// - Dependencies: `NSRegularExpression`.
    static func matches(_ pattern: String, in text: String) -> [Int] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            Issue.record("неверный шаблон \(pattern)")
            return []
        }
        return regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
            .map(\.range.location)
    }

    /// Первые группы всех совпадений шаблона.
    ///
    /// - Input: регулярное выражение с одной группой и текст.
    /// - Output: значения группы по порядку.
    /// - What: неверный шаблон — ошибка теста.
    /// - Dependencies: `NSRegularExpression`.
    static func captures(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            Issue.record("неверный шаблон \(pattern)")
            return []
        }
        let source = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: source.length))
            .map { source.substring(with: $0.range(at: 1)) }
    }

    /// Номер строки (с 1) для смещения UTF-16.
    ///
    /// - Input: смещение и код в UTF-16.
    /// - Output: номер строки.
    /// - What: считает переводы строк до смещения.
    /// - Dependencies: нет.
    static func lineNumber(of offset: Int, in units: [UInt16]) -> Int {
        let newline = UInt16(UInt8(ascii: "\n"))
        return units[..<min(offset, units.count)].reduce(1) { $1 == newline ? $0 + 1 : $0 }
    }
}
