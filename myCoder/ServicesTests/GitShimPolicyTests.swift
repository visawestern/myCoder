import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Owner 2026-12-12: git-правило владельца (его git-shim), защита доступа к
/// серверу и опасные формы `gh`. Разрешённые/запрещённые формы git сверены
/// с самим shim (собран и прогнан на тех же командах).
@Suite("Git shim policy, server access and gh guard")
struct GitShimPolicyTests {
    /// Формы, которые shim пропускает (аргументы git без слова `git`).
    static let allowed = [
            "status",
            "add -A",
            "commit -m 'msg'",
            "init",
            "--version",
            "-C /repo status",
            "-c user.name=x commit -m y",
            "-c color.ui=always log",
            "--git-dir=/x/.git log",
            "--git-dir /x/.git log",
            "--work-tree /w status",
            "-C/repo status",
            "--no-pager diff",
            "push",
            "push origin main",
            "push -u origin main",
            "push --tags",
            "push --set-upstream origin main",
            "fetch",
            "fetch --prune",
            "fetch --all",
            "reset --soft HEAD~1",
            "reset --soft",
            "archive HEAD -o out.zip",
            "stash list",
            "stash show -p",
            "branch",
            "branch -a",
            "branch --list",
            "branch --show-current",
            "branch -vv",
            "tag",
            "tag -l",
            "tag -v v1",
            "remote",
            "remote -v",
            "remote show origin",
            "remote get-url origin",
            "config --list",
            "config user.name",
            "config --get user.name",
            "config --global --list",
            "worktree list",
            "notes list",
            "submodule status",
            "symbolic-ref HEAD",
            "reflog",
            "log -p",
            "diff --stat",
            "rev-parse HEAD",
            "help"
    ]

    /// Формы, которые shim блокирует.
    static let forbidden = [
            // T11 (ревью 2026-12-13): ключи конфига, запускающие программы.
            "-c core.pager=evil log",
            "-c core.fsmonitor=evil status",
            "-c core.sshCommand=evil fetch",
            "-c alias.st=!evil st",
            "-c diff.x.textconv=evil diff",
            "--config-env=core.pager=EVIL log",
            "--exec-path=/tmp/evil status",
            "--foo status",
            "-x status",
            "push --force",
            "push -f origin main",
            "push --force-with-lease",
            "push origin +main",
            "push origin :main",
            "push --delete origin feature",
            "push --mirror",
            "push --prune",
            "fetch origin :refs/heads/x",
            "fetch -u origin main",
            "fetch --upload-pack=x",
            "reset --hard",
            "reset HEAD~1",
            "reset --mixed",
            "reset --soft HEAD~1 file.txt",
            "reset --soft -p",
            "reset --soft -- file",
            "archive --remote=x HEAD",
            "archive --exec=x HEAD",
            "checkout main",
            "switch main",
            "restore .",
            "clean -n",
            "clean -fd",
            "merge feature",
            "rebase main",
            "pull",
            "pull --ff-only",
            "cherry-pick abc",
            "revert abc",
            "gc",
            "stash",
            "stash push -m wip",
            "stash drop",
            "stash pop",
            "branch -d feature",
            "branch -D feature",
            "branch feature",
            "branch -u origin/main",
            "tag v1",
            "tag -a v1 -m x",
            "tag -d v1",
            "remote add x url",
            "remote remove origin",
            "config user.name x",
            "config --unset user.name",
            "config -e",
            "worktree add ../x",
            "notes add -m x",
            "submodule update",
            "symbolic-ref HEAD refs/heads/x",
            "symbolic-ref -d HEAD",
            "reflog expire --expire=now --all",
            "reflog delete HEAD@{1}",
            "log --output=x",
            "diff --ext-diff",
            "show --textconv HEAD",
            "grep --open-files-in-pager=vim foo",
            "filter-branch",
            "gc --prune=now"
    ]

    /// - Input: строка аргументов. - Output: аргументы как у shell.
    /// - What: разбивка по пробелам с одинарными кавычками.
    /// - Dependencies: нет.
    private func split(_ line: String) -> [String] {
        var words: [String] = []
        var current = ""
        var quoted = false
        for char in line {
            if char == "'" { quoted.toggle(); continue }
            if char == " " && !quoted {
                if !current.isEmpty { words.append(current); current = "" }
                continue
            }
            current.append(char)
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    /// - Input: формы из shim. - Output: проверки.
    /// - What: политика совпадает с shim владельца. - Dependencies: `GitShimPolicy`.
    @Test("Same verdicts as the owner's git shim")
    func matchesShim() {
        for line in Self.allowed {
            #expect(GitShimPolicy.forbiddenReason(split(line)) == nil, "должно быть разрешено: git \(line)")
        }
        for line in Self.forbidden {
            #expect(GitShimPolicy.forbiddenReason(split(line)) != nil, "должно быть запрещено: git \(line)")
        }
    }

    /// - Input: команды git целиком, локально и через ssh. - Output: проверки.
    /// - What: запрещённое shim — красная карточка, разрешённое — обычная команда.
    /// - Dependencies: `DestructiveCommandGuard.risk`.
    @Test("Forbidden git forms need the red card, also over ssh")
    func gitThroughRisk() {
        for command in ["git pull", "git checkout main", "git rebase main", "git stash pop",
                        "git -C /srv/app merge feature", "ssh prod 'cd /srv/app && git pull'",
                        "ssh -p 2222 prod 'git reset --hard origin/main'", "git push origin +main"] {
            #expect(DestructiveCommandGuard.risk(for: command).isDestructive, "\(command)")
        }
        for command in ["git status", "git push origin main", "git fetch --prune", "git reset --soft HEAD~1",
                        "ssh prod 'cd /srv/app && git status'", "git -C /repo log --oneline"] {
            #expect(!DestructiveCommandGuard.risk(for: command).isDestructive, "\(command)")
        }
    }

    /// - Input: команды, способные оборвать доступ. - Output: проверки.
    /// - What: локально и через ssh — красная карточка; чтение и бэкап — нет.
    /// - Dependencies: `DestructiveCommandGuard.risk`.
    @Test("Commands that can cut server access need the red card")
    func serverAccess() {
        let dangerous = [
            "ssh prod 'sudo systemctl restart sshd'", "systemctl stop ssh", "service ssh restart",
            "ufw enable", "sudo ufw allow 2222/tcp", "iptables -F", "iptables -A INPUT -p tcp --dport 22 -j DROP",
            "nft flush ruleset", "ip link set eth0 down", "ip route del default", "pkill -f 'ssh -N -L 5432:db:5432'",
            "killall autossh", "usermod -L deploy", "userdel deploy", "visudo",
            "sed -i 's/^PermitRootLogin.*/PermitRootLogin no/' /etc/ssh/sshd_config",
            "echo 'ssh-ed25519 AAAA key' >> ~/.ssh/authorized_keys", "ssh prod 'echo x > /etc/ssh/sshd_config'",
            "cp sshd_config.new /etc/ssh/sshd_config", "chmod 600 ~/.ssh/authorized_keys", "nano /etc/ssh/sshd_config",
            "ssh -O exit prod", "netplan apply", "nmcli con down eth0", "tailscale down", "systemctl isolate rescue.target",
            "aws ec2 revoke-security-group-ingress --group-id sg-1 --port 22", "ssh prod 'sudo reboot'",
        ]
        for command in dangerous {
            #expect(DestructiveCommandGuard.risk(for: command).isDestructive, "\(command)")
        }
        let ordinary = [
            "systemctl restart nginx", "systemctl status sshd", "ufw status verbose", "iptables -L -n",
            "iptables -nvL", "iptables -S", "nft list ruleset", "ip addr show", "ip route", "pkill node",
            "cat /etc/ssh/sshd_config", "sshd -t", "cat /etc/ssh/sshd_config > /tmp/sshd_config.bak",
            "cp /etc/ssh/sshd_config /etc/ssh/sshd_config.bak-2026-12-12", "ssh -o StrictHostKeyChecking=no prod ls",
            "tailscale status", "passwd -S root", "ssh prod 'sshd -t && cat ~/.ssh/authorized_keys'",
        ]
        for command in ordinary {
            #expect(!DestructiveCommandGuard.risk(for: command).isDestructive, "\(command)")
        }
    }

    /// - Input: команды gh. - Output: проверки.
    /// - What: удаление, слияние, смена видимости, секреты, API-записи — красная карточка.
    /// - Dependencies: `DestructiveCommandGuard.risk`.
    @Test("Destructive gh forms need the red card")
    func github() {
        let dangerous = [
            "gh repo delete owner/app --yes", "gh repo archive owner/app", "gh repo rename app2",
            "gh repo edit --visibility public", "gh release delete v1.0", "gh pr merge 12 --squash",
            "gh -R owner/app pr merge 12", "gh api -X DELETE repos/owner/app", "gh api --method=PATCH repos/owner/app",
            "gh api -XPUT repos/owner/app/topics", "gh secret set TOKEN", "gh variable delete X",
            "gh workflow disable ci.yml", "gh issue delete 5", "ssh ci 'gh repo delete owner/app --yes'",
        ]
        for command in dangerous {
            #expect(DestructiveCommandGuard.risk(for: command).isDestructive, "\(command)")
        }
        for command in ["gh pr view 12", "gh pr create --fill", "gh api repos/owner/app", "gh secret list",
                        "gh repo view", "gh run list", "gh -R owner/app pr list"] {
            #expect(!DestructiveCommandGuard.risk(for: command).isDestructive, "\(command)")
        }
    }

    /// - Input: системный промпт. - Output: проверки.
    /// - What: правило про SSH есть в полном и коротком блоке безопасности.
    /// - Dependencies: `HarnessPromptQuality`.
    @Test("System prompt carries the SSH rule")
    func promptRule() {
        let full = HarnessPromptQuality.safetyGuardrail
        #expect(full.contains("# Remote servers (SSH)"))
        #expect(full.contains("sshd -t"))
        #expect(full.contains("20 minutes"))
        for prompt in [full, HarnessPromptQuality.compactSafetyGuardrail] {
            #expect(prompt.contains("MYCODER_SSH_ROLLBACK_HELPER"))
            #expect(prompt.contains("confirm ID --verified"))
            #expect(prompt.contains("independent"))
        }
        #expect(full.contains("reset --soft"))
        #expect(HarnessPromptQuality.compactSafetyGuardrail.contains("never cut your own connection"))
    }
}
