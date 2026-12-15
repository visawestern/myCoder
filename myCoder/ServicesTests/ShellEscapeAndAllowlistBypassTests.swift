import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Аудит 2026-12-11, F02 и F03: обходы белого списка read-only команд.
/// F02 — сканер не понимал `\`, `$'…'` и подстановки процессов, поэтому
/// цепочка команд выглядела одной безобидной `echo`.
/// F03 — `rg --pre`, `sort -o`, `uniq in out` запускают программы или пишут
/// файлы, но считались read-only.
@MainActor
@Suite("Shell — экранирование и обходы read-only allowlist")
struct ShellEscapeAndAllowlistBypassTests {

    @Test("Экранированная кавычка не открывает строку")
    func escapedQuoteDoesNotOpenString() {
        let scan = ShellCommandScanner.scan(#"echo \"; python3 -c 'x'; echo \""#)
        #expect(scan.subcommands == [["echo", "\""], ["python3", "-c", "x"], ["echo", "\""]])
        #expect(!WebToolAccessGate.isReadOnlyCommand(#"echo \"; python3 -c 'x'; echo \""#))
        #expect(!WebToolAccessGate.isReadOnlyCommand(#"echo \"; git push --force; \""#))
    }

    @Test("Экранирование внутри двойных кавычек")
    func escapesInsideDoubleQuotes() {
        #expect(ShellCommandScanner.scan(#"echo "a \" b""#).subcommands == [["echo", "a \" b"]])
        #expect(ShellCommandScanner.scan(#"grep "a\|b" f"#).subcommands == [["grep", #"a\|b"#, "f"]])
        #expect(ShellCommandScanner.scan(#"grep a\|b f"#).subcommands == [["grep", "a|b", "f"]])
    }

    @Test("ANSI-C строка $'…' — одно слово")
    func ansiCStringIsOneWord() {
        let scan = ShellCommandScanner.scan(#"echo $'a\'; rm -rf x'"#)
        #expect(scan.subcommands.count == 1)
        #expect(!scan.hasUnterminatedQuote)
    }

    @Test("Подстановка процесса — отдельная команда")
    func processSubstitutionIsCollected() {
        #expect(ShellCommandScanner.scan("cat <(touch x)").substitutions == ["touch x"])
        #expect(ShellCommandScanner.scan("tee >(rm y)").hasOutputRedirection)
        #expect(!WebToolAccessGate.isReadOnlyCommand("cat <(touch x)"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("diff =(touch x) a"))
    }

    @Test("Незакрытая кавычка — не read-only")
    func unterminatedQuoteFailsClosed() {
        #expect(ShellCommandScanner.scan("echo 'abc").hasUnterminatedQuote)
        #expect(!WebToolAccessGate.isReadOnlyCommand("echo 'abc"))
        #expect(!ShellCommandScanner.scan("echo 'abc'").hasUnterminatedQuote)
    }

    @Test("rg --pre, sort -o, uniq in out — не read-only")
    func mutatingFormsOfListedTools() {
        #expect(!WebToolAccessGate.isReadOnlyCommand("rg --pre rm x ."))
        #expect(!WebToolAccessGate.isReadOnlyCommand("rg --pre=./evil.sh x"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("rg --pre-glob '*.md' --pre cat x"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("sort -o out.txt in.txt"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("sort -uo out.txt in.txt"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("sort --output=out.txt in.txt"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("sort --compress-program=sh in.txt"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("uniq in.txt out.txt"))
    }

    @Test("Обычные формы rg, sort, uniq остаются read-only")
    func plainFormsStayReadOnly() {
        #expect(WebToolAccessGate.isReadOnlyCommand("rg -n TODO src"))
        #expect(WebToolAccessGate.isReadOnlyCommand("sort -n data.txt"))
        #expect(WebToolAccessGate.isReadOnlyCommand("sort -u -k 2 data.txt"))
        #expect(WebToolAccessGate.isReadOnlyCommand("uniq -c data.txt"))
        #expect(WebToolAccessGate.isReadOnlyCommand("cat a.txt | sort | uniq -c"))
    }
}
