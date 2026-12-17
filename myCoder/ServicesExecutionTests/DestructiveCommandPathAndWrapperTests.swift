import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServicesExecution

/// Аудит 2026-12-11, F04: классификаторы разрушительных команд смотрели
/// только на голое имя (`rm`), поэтому `/bin/rm -rf …`, `command rm …` и
/// команды с табами проходили без красной карточки и без жёсткой блокировки.
@MainActor
@Suite("Destructive guard — пути к исполняемым файлам и обёртки")
struct DestructiveCommandPathAndWrapperTests {

    @Test("Полный путь к rm/rsync распознаётся как разрушительный")
    func absoluteExecutablePath() {
        #expect(DestructiveCommandGuard.risk(for: "/bin/rm -rf ~/proj").isDestructive)
        #expect(DestructiveCommandGuard.risk(for: "/usr/bin/rsync -a --delete a/ b/").isDestructive)
        #expect(DestructiveCommandGuard.risk(for: "find . -name '*.log' -exec /bin/rm {} +").isDestructive)
    }

    @Test("Обёртки command/exec/nohup не прячут команду")
    func shellWrappers() {
        #expect(DestructiveCommandGuard.risk(for: "command rm -rf build").isDestructive)
        #expect(DestructiveCommandGuard.risk(for: "exec rm -rf build").isDestructive)
        #expect(DestructiveCommandGuard.risk(for: "nohup rm -rf build").isDestructive)
    }

    @Test("Жёсткая блокировка видит /bin/rm и табы")
    func hardBlock() {
        #expect(DestructiveCommandGuard.blockReason(for: "/bin/rm -rf /") != nil)
        #expect(DestructiveCommandGuard.blockReason(for: "rm\t-rf\t/") != nil)
        #expect(DestructiveCommandGuard.blockReason(for: "command rm -rf /") != nil)
        #expect(DestructiveCommandGuard.blockReason(for: "/bin/rm -rf /bin") != nil)
        #expect(DestructiveCommandGuard.blockReason(for: "/sbin/shutdown -h now") != nil)
    }

    @Test("Имя исполняемого файла без каталога")
    func baseName() {
        #expect(DestructiveCommandGuard.commandBaseName("/bin/rm") == "rm")
        #expect(DestructiveCommandGuard.commandBaseName("rm") == "rm")
        #expect(DestructiveCommandGuard.commandBaseName("/") == "/")
        #expect(DestructiveCommandGuard.commandBaseName("build/") == "build/")
    }

    @Test("Безопасные команды остаются безопасными")
    func safeCommandsStaySafe() {
        #expect(!DestructiveCommandGuard.risk(for: "/bin/ls -la").isDestructive)
        #expect(DestructiveCommandGuard.blockReason(for: "/bin/rm -rf ./build") == nil)
        #expect(DestructiveCommandGuard.blockReason(for: "/usr/bin/sudo /bin/rm -rf ./build") == nil)
        #expect(DestructiveCommandGuard.blockReason(for: "bash -c '/bin/rm -rf ./build'") == nil)
    }
}
