import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Аудит 2026-12-11, F16: запись в защищённый путь через `>>`, второй
/// редирект или `tee` должна отправлять команду на смысловую проверку.
@Suite("F16: защищённые цели записи")
struct ProtectedRedirectTargetTests {

    @Test("`>>`, второй `>` и `tee` в системный путь требуют проверки")
    func protectedWritesNeedReview() {
        #expect(DangerousCommandAnalyzer.shouldReview("echo x >> /etc/hosts"))
        #expect(DangerousCommandAnalyzer.shouldReview("echo x > out.txt 2> /etc/hosts"))
        #expect(DangerousCommandAnalyzer.shouldReview("echo x | tee -a /etc/hosts"))
        #expect(DangerousCommandAnalyzer.shouldReview("echo x | /usr/bin/tee ~/.zshrc"))
        #expect(DangerousCommandAnalyzer.shouldReview("echo x > \"/usr/local/bin/x\""))
    }

    @Test("Запись в файлы проекта и в /dev/null проверки не требует")
    func ordinaryWritesPass() {
        #expect(!DangerousCommandAnalyzer.shouldReview("echo x >> notes.txt"))
        #expect(!DangerousCommandAnalyzer.shouldReview("make 2>&1 | tee build.log"))
        #expect(!DangerousCommandAnalyzer.shouldReview("ls > /dev/null 2>&1"))
    }
}
