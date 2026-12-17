import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("WEB-CHAT-11: web tool access gate")
struct WebToolAccessGateTests {
    @Test("ask-before-changes requires approval for file mutations, not for the checklist")
    func askBeforeChangesGatesFileMutations() {
        let mutating = [
            WebToolCall(name: "write_file", arguments: ["path": "a.txt", "content": "x"]),
            WebToolCall(name: "edit_file", arguments: ["path": "a.txt", "old": "x", "new": "y"])
        ]
        for call in mutating {
            #expect(WebToolAccessGate.permission(for: call, accessLevel: .askBeforeChanges) == .requireApproval)
        }
        // Чеклист и запуск субагента не меняют ни файлы, ни машину.
        let checklist = [
            WebToolCall(name: "todo_write", arguments: ["todos": "[]"]),
            WebToolCall(name: "task_create", arguments: ["content": "x"]),
            WebToolCall(name: "task_update", arguments: ["id": "1", "status": "completed"]),
            WebToolCall(name: "task", arguments: ["description": "x", "prompt": "y"])
        ]
        for call in checklist {
            #expect(WebToolAccessGate.permission(for: call, accessLevel: .askBeforeChanges) == .allow,
                    "\(call.name) не должен спрашивать разрешение")
        }
    }

    @Test("edit-automatically allows file mutations and read-only shell, guards mutating shell")
    func editAutomaticallyKeepsMutatingShellGuarded() {
        let write = WebToolCall(name: "write_file", arguments: ["path": "a.txt", "content": "x"])
        let readOnlyShell = WebToolCall(name: "run_command", arguments: ["command": "echo x"])
        let mutatingShell = WebToolCall(name: "run_command", arguments: ["command": "rm x.txt"])
        #expect(WebToolAccessGate.permission(for: write, accessLevel: .editAutomatically) == .allow)
        #expect(WebToolAccessGate.permission(for: readOnlyShell, accessLevel: .editAutomatically) == .allow)
        #expect(WebToolAccessGate.permission(for: mutatingShell, accessLevel: .editAutomatically) == .requireApproval)
    }

    @Test("full access allows file and shell mutations")
    func fullAccessAllowsMutations() {
        let write = WebToolCall(name: "write_file", arguments: ["path": "a.txt", "content": "x"])
        let command = WebToolCall(name: "run_command", arguments: ["command": "rm x.txt"])
        #expect(WebToolAccessGate.permission(for: write, accessLevel: .fullAccess) == .allow)
        #expect(WebToolAccessGate.permission(for: command, accessLevel: .fullAccess) == .allow)
    }

    // Инцидент 2026-11-14: `rsync --delete` удалил прод-базу, а
    // `migrate --force` создал пустую — на Full access, без вопроса.
    @Test("destructive non-git commands require approval even at full access")
    func destructiveCommandsRequireApprovalAtFullAccess() {
        let commands = [
            "rsync -a --delete api/ prod:/srv/api/",
            "php artisan migrate --force",
            "rm -rf build",
            "psql -c \"DROP DATABASE prod\"",
        ]
        for command in commands {
            let call = WebToolCall(name: "run_command", arguments: ["command": command])
            #expect(WebToolAccessGate.permission(
                for: call, accessLevel: .fullAccess, projectRoot: "/p") == .requireApproval,
                "должна требовать подтверждения: \(command)")
        }
    }

    @Test("shell git is a hard block, not an approval question")
    func shellGitIsBlocked() {
        for command in ["git push --force origin main", "git status", "git log"] {
            let call = WebToolCall(name: "run_command", arguments: ["command": command])
            if case .blocked(let reason) = WebToolAccessGate.permission(
                for: call, accessLevel: .fullAccess, projectRoot: "/p") {
                #expect(reason.contains("git_status"))
            } else {
                Issue.record("shell git must be blocked: \(command)")
            }
        }
    }

    @Test("ordinary commands stay silent at full access")
    func ordinaryCommandsStaySilentAtFullAccess() {
        for command in ["npm test", "swift build", "rm file.txt"] {
            let call = WebToolCall(name: "run_command", arguments: ["command": command])
            #expect(WebToolAccessGate.permission(
                for: call, accessLevel: .fullAccess, projectRoot: "/p") == .allow,
                "не должна спрашивать: \(command)")
        }
    }

    @Test("xargs, env and awk cannot smuggle a mutation through the read-only shortcut")
    func wrappersCannotSmuggleMutations() {
        #expect(!WebToolAccessGate.isReadOnlyCommand("xargs rm -rf"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("env rm -rf build"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("env FOO=1 rm -rf build"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("awk 'BEGIN{system(\"rm -rf /\")}'"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("echo $(rm -rf /)"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("echo `rm -rf /`"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("bash -c 'rm -rf /'"))
        #expect(WebToolAccessGate.isReadOnlyCommand("xargs grep foo"))
        #expect(WebToolAccessGate.isReadOnlyCommand("env FOO=1 ls -la"))
    }

    @Test("destructive reason is exposed for the approval card")
    func destructiveReasonIsExposed() {
        let incident = WebToolCall(
            name: "run_command",
            arguments: ["command": "rsync -a --delete api/ prod:/srv/"]
        )
        #expect(WebToolAccessGate.destructiveReason(for: incident)?.lowercased().contains("rsync") == true)
        let ordinary = WebToolCall(name: "run_command", arguments: ["command": "ls"])
        #expect(WebToolAccessGate.destructiveReason(for: ordinary) == nil)
    }

    @Test("web approval request is red and names the exact command")
    func webApprovalRequestIsRedForDestructiveCommands() {
        let call = WebToolCall(
            name: "run_command",
            arguments: ["command": "rsync -a --delete api/ prod:/srv/api/"]
        )
        let request = WebChatApprovalRequestLogic.make(
            call: call, projectRoot: "/p", accessLevel: .fullAccess)
        #expect(request.isDestructive)
        #expect(request.message.contains("DESTRUCTIVE"))
        #expect(request.message.contains("rsync -a --delete"))
    }

    @Test("ordinary web approval request keeps the generic message")
    func webApprovalRequestStaysGeneric() {
        let call = WebToolCall(name: "write_file", arguments: ["path": "a.txt", "content": "x"])
        let request = WebChatApprovalRequestLogic.make(
            call: call, projectRoot: "/p", accessLevel: .askBeforeChanges)
        #expect(!request.isDestructive)
        #expect(!request.message.contains("DESTRUCTIVE"))
    }

    // Live 2026-09-12 (last chat, session C9AB8206): the model paged a file
    // with `sed -n '115,330p' file` and was blocked into an approval dead-end.
    // Read-only sed print form must run at ANY access level.
    @Test("sed range print runs without approval, sed -i does not")
    func sedPrintReadOnlyInPlaceIsNot() {
        #expect(WebToolAccessGate.isReadOnlyCommand("sed -n '115,330p' TZ-Bezdna-v3.md"))
        #expect(WebToolAccessGate.permission(
            for: WebToolCall(name: "run_command", arguments: ["command": "sed -n '115,330p' TZ-Bezdna-v3.md"]),
            accessLevel: .askBeforeChanges) == .allow)
        #expect(!WebToolAccessGate.isReadOnlyCommand("sed -i 's/a/b/' file.txt"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("sed --in-place 's/a/b/' file.txt"))
        #expect(WebToolAccessGate.permission(
            for: WebToolCall(name: "run_command", arguments: ["command": "sed -i 's/a/b/' file.txt"]),
            accessLevel: .askBeforeChanges) == .requireApproval)
        // Mutating sed inside a chain still trips the gate.
        #expect(!WebToolAccessGate.isReadOnlyCommand("sed -n '2p' a.txt && sed -i 's/x/y/' b.txt"))
    }

    @Test("sed cluster flags, w command and awk variable redirects are not read-only (F-TRT-9)")
    func sedAwkMutationsNotReadOnly() {
        // BSD sed парсит -Ei как -E -i: кластер с i — мутация.
        #expect(!WebToolAccessGate.isReadOnlyCommand("sed -Ei.bak 's/a/b/' file.txt"))
        // Команда w пишет файл без -i.
        #expect(!WebToolAccessGate.isReadOnlyCommand("sed -n 'w out.txt' file.txt"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("sed 's/a/b/w out.txt' file.txt"))
        // awk-редирект в переменную/некавыченную цель.
        #expect(!WebToolAccessGate.isReadOnlyCommand("awk 'BEGIN{f=\"x\"; print \"a\" > f}'"))
        #expect(WebToolAccessGate.isReadOnlyCommand("awk '{print $1}' file.txt"))
        #expect(WebToolAccessGate.isReadOnlyCommand("awk '$1 > 2 {print}' file.txt"))
        #expect(WebToolAccessGate.isReadOnlyCommand("sed 's/a/b/' file.txt"))
    }

    // T12 (ревью 2026-12-13): скрипт из файла не виден гейту, поэтому
    // `sed -f` / `awk -f` не считаются чтением; `cmd | getline` — запуск команды.
    @Test("sed and awk scripts from a file are not read-only (T12)")
    func scriptFilesAreNotReadOnly() {
        #expect(!WebToolAccessGate.isReadOnlyCommand("sed -f script.sed file.txt"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("sed -nf script.sed file.txt"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("sed --file=script.sed file.txt"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("awk -f prog.awk file.txt"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("awk --file prog.awk file.txt"))
        #expect(!WebToolAccessGate.isReadOnlyCommand("awk 'BEGIN{\"date\" | getline d; print d}'"))
        #expect(WebToolAccessGate.isReadOnlyCommand("sed -n '1,5p' file.txt"))
        #expect(WebToolAccessGate.isReadOnlyCommand("awk -F, '{print $2}' file.csv"))
        #expect(WebToolAccessGate.isReadOnlyCommand("awk -F ' ' '{print $2}' file.txt"))
    }

    // Адвокат дьявола 2026-11-25: `branch`/`stash` числились read-only, поэтому
    // `git branch -D` и `git stash drop` проходили без красной карточки даже
    // при Full access — риск проверялся ПОСЛЕ read-only шортката.
    @Test("destructive git subcommands never execute through the shell")
    func destructiveGitNeverUsesReadOnlyShortcut() {
        for command in ["git branch -D old", "git stash drop", "git stash clear"] {
            #expect(!WebToolAccessGate.isReadOnlyCommand(command))
            if case .blocked(let reason) = WebToolAccessGate.permission(
                for: WebToolCall(name: "run_command", arguments: ["command": command]),
                accessLevel: .fullAccess) {
                #expect(reason.contains("git_status"))
            } else {
                Issue.record("shell git must be blocked: \(command)")
            }
        }
        // Even a plainly read-only git query must use the git_status tool.
        if case .blocked = WebToolAccessGate.permission(
            for: WebToolCall(name: "run_command", arguments: ["command": "git status"]),
            accessLevel: .askBeforeChanges) {
            // expected
        } else {
            Issue.record("git status through run_command must be blocked")
        }
    }

    // awk умеет писать в файл (`> "..."`) и запускать команды через pipe
    // (`| "..."`) — это не чтение, даже если сам awk в списке безопасных.
    @Test("awk output pipes and redirects are never read-only")
    func awkSideEffectsAreNotReadOnly() {
        let commands = [
            #"awk 'BEGIN { print "" | "rm -rf /" }'"#,
            #"awk 'BEGIN { print "x" > "prod.db" }'"#,
            #"awk 'BEGIN { system("rm -rf /") }'"#
        ]
        for command in commands {
            #expect(!WebToolAccessGate.isReadOnlyCommand(command))
            #expect(WebToolAccessGate.permission(
                for: WebToolCall(name: "run_command", arguments: ["command": command]),
                accessLevel: .fullAccess) == .requireApproval)
        }
        #expect(WebToolAccessGate.isReadOnlyCommand("awk '{ print $1 }' file.txt"))
    }
}
