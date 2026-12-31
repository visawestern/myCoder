import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServicesExecution

/// TDD-набор для аудита A5: защита Full access от разрушительных команд.
/// `DestructiveCommandGuard.blockReason(for:)` возвращает причину блокировки
/// только для КРАЙНЕ разрушительных команд (удаление корня/home, форматирование
/// устройств, перезагрузка системы, fork-бомбы); обычные команды (включая
/// `rm -rf ./build` и `git reset --hard`) проходят.
@MainActor
@Suite("DestructiveCommandGuard (A5)")
struct DestructiveCommandGuardTests {

    private func expectBlocked(_ command: String, reasonContains: String) {
        let reason = DestructiveCommandGuard.blockReason(for: command)
        #expect(reason != nil, "должна быть блокировка для: \(command)")
        if let reason {
            #expect(reason.lowercased().contains(reasonContains.lowercased()),
                    "причина должна пояснять \(reasonContains): \(reason)")
        }
    }

    private func expectAllowed(_ command: String) {
        #expect(DestructiveCommandGuard.blockReason(for: command) == nil,
                "команда не должна блокироваться: \(command)")
    }

    @Test("Корневые удаления блокируются")
    func blocksRootDeletions() {
        expectBlocked("rm -rf /", reasonContains: "root")
        expectBlocked("rm -rf /*", reasonContains: "root")
        expectBlocked("sudo rm -rf /", reasonContains: "root")
        expectBlocked("rm -fr /", reasonContains: "root")
        expectBlocked("rm -r -f /", reasonContains: "root")
    }

    @Test("Обёртки bash -c и слипшиеся флаги не обходят блокировку (F-TRT-11)")
    func blocksWrappedDeletions() {
        expectBlocked("bash -c 'rm -rf /'", reasonContains: "root")
        expectBlocked("bash -c \"rm -rf /\"", reasonContains: "root")
        expectBlocked("rm -rfv /", reasonContains: "root")
        expectBlocked("eval rm -rf /Users", reasonContains: "system")
        expectAllowed("bash -c 'rm -rf ./build'")
        expectAllowed("rm -rf ./build")
    }

    @Test("Удаление домашней/системной папки блокируется")
    func blocksHomeAndSystemDeletions() {
        expectBlocked("rm -rf ~", reasonContains: "home")
        expectBlocked("rm -rf $HOME", reasonContains: "home")
        expectBlocked("rm -rf /Users", reasonContains: "system")
        expectBlocked("rm -rf /System", reasonContains: "system")
        expectBlocked("rm -rf /private", reasonContains: "system")
    }

    @Test("Вложенные пути home и системных папок блокируются")
    func blocksNestedHomeAndSystemPaths() {
        expectBlocked("rm -rf /Users/apple", reasonContains: "system")
        expectBlocked("rm -rf /Users/apple/Documents", reasonContains: "system")
        expectBlocked("rm -rf /System/Library", reasonContains: "system")
        expectBlocked("rm -rf /private/etc", reasonContains: "system")
        expectBlocked("rm -rf /etc", reasonContains: "system")
        expectBlocked("rm -rf /usr/local", reasonContains: "system")
        expectBlocked("rm -rf ~/Documents", reasonContains: "home")
        expectBlocked("rm -rf ~/.ssh", reasonContains: "home")
        expectBlocked("rm -rf $HOME/Library", reasonContains: "home")
        expectBlocked("rm -rf ${HOME}/Documents", reasonContains: "home")
    }

    @Test("Удаление содержимого корня после перехода блокируется")
    func blocksRootContentDeletionAfterChdir() {
        expectBlocked("cd / && rm -rf *", reasonContains: "root")
        expectBlocked("cd / && rm -rf ./*", reasonContains: "root")
        expectBlocked("cd /System && rm -rf *", reasonContains: "system")
    }

    @Test("Форматирование и перезапись устройств блокируются")
    func blocksDeviceWipes() {
        expectBlocked("mkfs.ext4 /dev/sda1", reasonContains: "format")
        expectBlocked("mkfs -t ext4 /dev/sda1", reasonContains: "format")
        expectBlocked("dd if=/dev/zero of=/dev/sda", reasonContains: "device")
        expectBlocked("dd if=/dev/zero of=/dev/rdisk0 bs=4m", reasonContains: "device")
        expectBlocked("diskutil eraseDisk JHFS+ X disk0", reasonContains: "disk")
        expectBlocked("diskutil secureErase 0 disk1", reasonContains: "disk")
        expectBlocked("diskutil partitionDisk disk0 GPT APFS DATA 100%", reasonContains: "disk")
        expectBlocked("ssh app 'sudo newfs_apfs /dev/disk0'", reasonContains: "format")
        expectBlocked("diskutil apfs deleteContainer disk3", reasonContains: "disk")
        expectAllowed("diskutil list")
        expectAllowed("diskutil apfs list")
        expectAllowed("mkfs.ext4 --help")
    }

    @Test("Перезагрузка и выключение блокируются")
    func blocksSystemPowerCommands() {
        expectBlocked("shutdown now", reasonContains: "system")
        expectBlocked("reboot", reasonContains: "system")
        expectBlocked("halt", reasonContains: "system")
        expectBlocked("poweroff", reasonContains: "system")
    }

    @Test("Стирание диска и обрыв SSH требуют решения пользователя до запуска")
    func classifiesDiskAndTunnelRisks() {
        for command in [
            "diskutil eraseDisk APFS DATA disk0", "diskutil eraseVolume free none disk1s2",
            "diskutil partitionDisk disk1 GPT APFS DATA 100%", "diskutil apfs deleteContainer disk3",
            "sudo newfs_apfs /dev/rdisk0", "mkfs.ext4 /dev/sda1", "/sbin/newfs /dev/rdisk1",
            "ssh -B en0 -P production server 'sudo /sbin/mkfs -t ext4 /dev/sda'",
            "ssh -qp 2222 user@host 'diskutil secureErase 0 disk0'",
            "ssh -o 'RemoteCommand=rm -rf /srv/app' host",
            "ssh app 'sudo systemctl stop sshd'", "ssh -Oexit app", "ssh -Ostop app",
            "ssh -O cancel -L 10000:db:5432 app", "ssh -vOcancel app", "ssh app -O exit"
        ] {
            #expect(DestructiveCommandGuard.risk(for: command).isDestructive, "\(command)")
        }
        let reason = DestructiveCommandGuard.risk(for: "ssh -O stop app").reason
        #expect(reason?.contains("20 minutes") == true)
        #expect(reason?.contains("independent connection") == true)
    }

    @Test("Диагностика SSH, сверка и обычный деплой без удаления безопасны")
    func doesNotFlagProjectSSH() {
        for command in [
            "ssh -O check app", "ssh -Ocheck app", "ssh -o BatchMode=yes app 'uname -a'",
            "ssh -P prod -B en0 app 'systemctl status sshd'",
            "ssh app 'sha256sum /srv/app/index.html'", "ssh app 'echo -Oexit'",
            "ssh app 'cd /srv/app && ./deploy.sh'", "rsync -az dist/ app:/srv/app/",
            "diskutil list", "diskutil apfs list", "diskutil info /dev/disk0", "mkfs.ext4 --help"
        ] {
            #expect(!DestructiveCommandGuard.risk(for: command).isDestructive, "\(command)")
        }
    }

    @Test("T3 (ревью 2026-12-13): блокируются только цели rm и команды выключения")
    func blocksOnlyRealTargets() {
        expectAllowed("cd /Users/me/app && rm -rf .build")
        expectAllowed("ls /etc; rm -rf build")
        expectAllowed("rm -rf build; ls /etc")
        expectAllowed("grep shutdown log.txt")
        expectAllowed("man reboot")
        expectAllowed("git log --grep halt")
        expectBlocked("sudo -n shutdown -h now", reasonContains: "system")
        expectBlocked("timeout 5 reboot", reasonContains: "system")
        expectBlocked("echo ok; halt", reasonContains: "system")
        expectBlocked("ls;rm -rf /", reasonContains: "root")
        expectBlocked("cd /tmp && rm -rf /Users", reasonContains: "system")
    }

    @Test("Fork-бомбы блокируются")
    func blocksForkBombs() {
        expectBlocked(":(){ :|:& };:", reasonContains: "fork")
        expectBlocked(":(){ :|: & };:", reasonContains: "fork")
    }

    @Test("Обычные команды проходят")
    func allowsNormalCommands() {
        expectAllowed("echo hello")
        expectAllowed("ls -la")
        expectAllowed("npm test")
        expectAllowed("git status")
        expectAllowed("git diff")
        expectAllowed("git reset --hard HEAD")
        expectAllowed("rm file.txt")
        expectAllowed("rm -rf ./build")
        expectAllowed("rm -rf .build")
        expectAllowed("rm -rf /tmp/mycoder-tmp-xyz")
        expectAllowed("pkill -f 'myCoder'")
        expectAllowed("git commit -am 'fix: rm rf in code'")
    }

    /// Owner 2026-12-13: внутри папки проекта жёсткого запрета нет, вне
    /// проекта критичные удаления по-прежнему заблокированы.
    @Test("Удаление внутри папки проекта не блокируется жёстко")
    func projectFolderIsNotHardBlocked() {
        let home = NSHomeDirectory()
        let root = home + "/Developer/myApp"
        func reason(_ command: String) -> String? {
            DestructiveCommandGuard.blockReason(for: command, projectRoot: root)
        }
        #expect(reason("rm -rf \(root)/build") == nil)
        #expect(reason("rm -rf \(root)/.build \(root)/DerivedData") == nil)
        #expect(reason("rm -rf ~/Developer/myApp/node_modules") == nil)
        #expect(reason("rm -rf $HOME/Developer/myApp/dist") == nil)
        #expect(reason("cd \(root) && rm -rf *") == nil)
        // Вне проекта и попытки выйти из него — как раньше (домашние папки
        // macOS лежат в системном /Users).
        if root.lowercased().hasPrefix("/users/") {
            #expect(reason("rm -rf \(root)") != nil, "сама папка проекта целиком")
            #expect(reason("rm -rf \(root)/../other") != nil)
            #expect(reason("rm -rf \(root)-old/build") != nil, "соседняя папка с похожим именем")
            #expect(DestructiveCommandGuard.blockReason(for: "rm -rf \(root)/build") != nil,
                    "без папки проекта — старое поведение")
        }
        #expect(reason("rm -rf \(root)/build ~/Documents") != nil)
        #expect(reason("rm -rf ~") != nil)
        #expect(reason("rm -rf /System/Library") != nil)
        // Слишком мелкая «папка проекта» не даёт исключения.
        #expect(DestructiveCommandGuard.blockReason(for: "rm -rf ~/Documents", projectRoot: home) != nil)
        #expect(DestructiveCommandGuard.blockReason(for: "rm -rf /Users/a/b", projectRoot: "/Users") != nil)
    }
}
