import Foundation

/// mycoder-lint — Enforced Coding Standards для myCoder.
///
/// Запуск: `swift run mycoder-lint` из корня репозитория.
///   --all              отчёт по всем нарушениям, baseline игнорируется;
///   --update-baseline  зафиксировать текущее состояние (явное действие);
///   --warnings         перечислить предупреждения (мягкие пороги размера).
///   --check-try-question-diff <json>  отказ на новых строках с необъяснённым try?.
/// Выход: 0 — новых нарушений нет; 1 — есть что исправить.

/// - Input: `root` — корень репозитория.
/// - Output: отсортированные URL production Swift-исходников.
/// - What: рекурсивно берёт `myCoder/Sources/**/*.swift`; тесты проверяет
///   компилятор, линтер их не сканирует.
/// - Dependencies: FileManager.
func swiftSourceFiles(root: URL) -> [URL] {
    let sources = root.appendingPathComponent("myCoder/Sources")
    guard let enumerator = FileManager.default.enumerator(
        at: sources, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
    var files: [URL] = []
    for case let url as URL in enumerator {
        if url.pathExtension == "swift" { files.append(url) }
    }
    return files.sorted { $0.path < $1.path }
}

/// - Input: `root` — корень репозитория.
/// - Output: все нарушения всех правил.
/// - What: размер файла, контракты функций, кириллица в UI (`LintRules.isUISource`),
///   concurrency, архитектурные импорты, общие экземпляры процесса,
///   одна инструкция в строке, запрет прямого stdout, мягкие пороги размера и гигиена корня.
/// - Dependencies: `LintRules`, `swiftSourceFiles`.
func collectViolations(root: URL) -> [LintViolation] {
    var violations: [LintViolation] = []
    var singletons = 0
    for url in swiftSourceFiles(root: root) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
        let lines = text.components(separatedBy: .newlines)
        let path = LintRules.relativePath(url.path, root: root.path)
        violations += LintRules.fileLength(path: path, lines: lines)
        violations += LintRules.appStdoutCalls(path: path, source: text)
        violations += LintRules.functionContracts(path: path, lines: lines)
        violations += LintRules.uncheckedSendable(path: path, lines: lines)
        violations += LintRules.imports(path: path, lines: lines)
        violations += LintRules.processSingletons(path: path, lines: lines)
        violations += LintRules.statementsPerLine(path: path, lines: lines)
        violations += LintRules.unexplainedTryQuestion(path: path, lines: text.components(separatedBy: "\n"))
        violations += LintRules.softFileLength(path: path, lines: lines)
        violations += LintRules.functionLength(path: path, lines: lines)
        singletons += LintRules.singletonDeclarations(lines: lines).count
        if LintRules.isUISource(path) {
            violations += LintRules.uiCyrillic(path: path, lines: lines)
        }
    }
    violations += LintRules.singletonBudget(total: singletons)
    violations += LintRules.rootHygiene(root: root)
    return violations
}

let arguments = CommandLine.arguments
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let baselineURL = root.appendingPathComponent("scripts/lint-baseline.json")
if let diffOption = arguments.firstIndex(of: "--check-try-question-diff") {
    guard arguments.indices.contains(diffOption + 1) else {
        print("Missing changed-line JSON for --check-try-question-diff")
        exit(2)
    }
    do {
        let report = URL(fileURLWithPath: arguments[diffOption + 1])
        let added = try JSONDecoder().decode([String: Set<Int>].self, from: Data(contentsOf: report))
        var failures = 0
        for (path, lines) in added.sorted(by: { $0.key < $1.key }) {
            let source = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            let candidates = LintRules.unexplainedTryQuestion(
                path: path, lines: source.components(separatedBy: "\n"))
            for v in candidates where lines.contains(v.line) {
                print("\(v.path):\(v.line): \(v.rule): \(v.message)")
                failures += 1
            }
        }
        if failures != 0 { exit(1) }
        print("No new unexplained try? in changed production Swift.")
        exit(0)
    } catch {
        print("Cannot read changed source for try? lint: \(error.localizedDescription)")
        exit(2)
    }
}
let collected = collectViolations(root: root)
/// Предупреждения (книга, п. 3.5) печатаются, но не валят прогон и не идут в baseline.
let warnings = collected.filter { LintRules.warningRules.contains($0.rule) }
let violations = collected.filter { !LintRules.warningRules.contains($0.rule) }
if arguments.contains("--warnings") {
    for warning in warnings {
        print("warning: \(warning.path):\(warning.line): \(warning.rule): \(warning.message)")
    }
}
let warningSummary = LintRules.warningRules.sorted().map { rule in
    "\(rule) \(warnings.filter { $0.rule == rule }.count)"
}.joined(separator: ", ")
print("⚠️ Warnings (--warnings to list): \(warningSummary).")

if arguments.contains("--update-baseline") {
    do {
        try LintBaseline.write(violations: violations, url: baselineURL)
        print("Baseline updated: \(violations.count) known violations recorded.")
        exit(0)
    } catch {
        print("❌ Cannot write baseline: \(error.localizedDescription)")
        exit(1)
    }
}

if arguments.contains("--all") {
    for v in violations {
        print("\(v.path):\(v.line): \(v.rule): \(v.message)")
    }
    print("Total: \(violations.count) violations (baseline ignored).")
    exit(0)
}

let baseline = LintBaseline.load(url: baselineURL)
let fresh = LintBaseline.newViolations(violations, baseline: baseline)
for v in fresh {
    print("\(v.path):\(v.line): \(v.rule): \(v.message)")
}
if fresh.isEmpty {
    /* D6: the ratchet tightens itself. Fixed violations lower the baseline,
     * so they cannot quietly come back up to the old number. */
    if let lowered = LintBaseline.tightened(violations, baseline: baseline) {
        do {
            try LintBaseline.write(table: lowered, url: baselineURL)
            print("Baseline lowered to the current counts; commit scripts/lint-baseline.json.")
        } catch {
            print("❌ Cannot lower the baseline: \(error.localizedDescription)")
            exit(1)
        }
    }
    print("✅ Lint passed: 0 new violations "
        + "(\(violations.count) legacy violations baselined; rules: file size, "
        + "function contracts, localization, concurrency, architecture, process singletons, "
        + "one statement per line, app log routing, explained try?, root hygiene).")
    exit(0)
} else {
    print("\n❌ \(fresh.count) NEW coding-standard violations "
        + "(\(violations.count - fresh.count) legacy baselined).")
    print("Fix them or explicitly renegotiate the standard; "
        + "do NOT raise the baseline silently. See docs/CODING_STANDARDS.md.")
    exit(1)
}
