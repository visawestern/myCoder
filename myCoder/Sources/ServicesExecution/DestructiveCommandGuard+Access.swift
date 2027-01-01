import Foundation

import MyCoderCore
import MyCoderStorage
/// Команды, которые могут оборвать доступ к серверу, и опасные формы `gh`
/// (owner 2026-12-12). Локально и внутри `ssh host '…'` (ssh-команда
/// классифицируется рекурсивно) они требуют красной карточки: правки
/// sshd/ключей/sudo, файрвол, остановка ssh и сети, удаление туннелей,
/// смена пользователей, перезагрузка, изменения сети и маршрутов.
extension DestructiveCommandGuard {
    package static let accessReasonText =
        "This command can cut access to the server (SSH, keys, firewall, network, users). "
        + "Keep the current session open. Before changing access, back up affected settings and verify "
        + "that automatic rollback is scheduled on the server in 20 minutes. Cancel rollback only after "
        + "a fresh, independent connection succeeds and you have checked the intended access."
    package static let githubReasonText =
        "This GitHub command deletes, merges or changes a repository, release, secret or workflow."

    /// Пути, правка которых может оборвать доступ.
    package static let accessPathMarkers = [
        "sshd_config", "/etc/ssh/", "authorized_keys", ".ssh/", "/etc/sudoers", "/etc/passwd",
        "/etc/shadow", "/etc/group", "/etc/hosts.allow", "/etc/hosts.deny", "/etc/pam.d/",
        "/etc/network/", "/etc/netplan/", "/etc/sysconfig/network", "/etc/iptables", "/etc/nftables",
        "/etc/ufw/", "/etc/fail2ban/", "/etc/wireguard/", "/etc/resolv.conf",
    ]

    /// Службы, остановка которых может оборвать доступ.
    private static let accessServiceMarkers = [
        "ssh", "network", "firewall", "ufw", "nftables", "iptables", "wg-quick", "wireguard",
        "openvpn", "tailscale", "netplan", "fail2ban", "systemd-resolved",
    ]

    /// - Input: полная командная строка.
    /// - Output: цель перенаправления (`>`/`>>`) с путём доступа или nil.
    /// - What: `echo key >> ~/.ssh/authorized_keys` пишет в путь доступа, а
    ///   `cat /etc/ssh/sshd_config > /tmp/bak` (бэкап) — нет: смотрим только цель.
    /// - Dependencies: `accessPathMarkers`.
    package static func accessRedirectTarget(in command: String) -> String? {
        let chars = Array(command)
        var index = 0
        while index < chars.count {
            guard chars[index] == ">" else {
                index += 1
                continue
            }
            index += 1
            while index < chars.count, chars[index] == ">" || chars[index] == "|" || chars[index] == " " {
                index += 1
            }
            var target = ""
            while index < chars.count, !" \t;|&)\n".contains(chars[index]) {
                if chars[index] != "\"" && chars[index] != "'" { target.append(chars[index]) }
                index += 1
            }
            let lower = target.lowercased()
            if accessPathMarkers.contains(where: { lower.contains($0) }), !isBackupName(lower) { return target }
        }
        return nil
    }

    /// - Input: путь (lowercase). - Output: true для имени бэкапа.
    /// - What: `sshd_config.bak-2026-12-12`, `.orig`, `.backup`, `file~` —
    ///   запись бэкапа не меняет доступ. - Dependencies: нет.
    package static func isBackupName(_ path: String) -> Bool {
        [".bak", ".orig", ".backup"].contains { path.contains($0) } || path.hasSuffix("~")
    }

    /// - Input: имя команды (lowercase) и её аргументы.
    /// - Output: `accessReasonText` или nil.
    /// - What: файрвол, сеть, службы, пользователи, туннели, питание и
    ///   записывающие команды над путями доступа. Чтение и бэкап
    ///   (`cat`, `cp sshd_config /tmp/…`, `sshd -t`) остаются обычными.
    /// - Dependencies: `firewallChanges`, `networkChanges`, `serviceStops`, `writesAccessPath`.
    package static func accessReason(name: String, args: [String]) -> String? {
        let lowered = args.map { $0.lowercased() }
        let positional = lowered.filter { !$0.hasPrefix("-") }
        let hit: Bool
        switch name {
        case "ufw", "iptables", "ip6tables", "iptables-restore", "ip6tables-restore",
             "nft", "firewall-cmd", "pfctl":
            hit = firewallChanges(name: name, args: lowered, rawArgs: args, positional: positional)
        case "ip", "ifconfig", "ifdown", "route", "nmcli", "netplan", "networksetup", "wg-quick", "tailscale":
            hit = networkChanges(name: name, args: lowered, positional: positional)
        case "systemctl", "service":
            hit = serviceStops(name: name, positional: positional)
        case "pkill", "killall":
            hit = lowered.contains { arg in
                ["ssh", "tailscale", "openvpn", "wireguard", "wg-quick"].contains { arg.contains($0) }
            }
        case "userdel", "deluser", "usermod", "passwd", "chpasswd", "gpasswd", "groupdel", "delgroup",
             "visudo", "chage", "vipw", "vigr":
            hit = !(name == "passwd" && lowered.contains("-s"))
        case "ssh":
            hit = sshOperations(args).interruptsAccess
        case "aws":
            // Правила security group: revoke/authorize/delete/modify.
            hit = lowered.contains { arg in
                arg.contains("security-group")
                    && ["revoke", "authorize", "delete", "modify"].contains { arg.hasPrefix($0) }
            }
        case "gcloud":
            hit = lowered.contains("firewall-rules")
                && positional.contains { ["create", "update", "delete"].contains($0) }
        case "reboot", "shutdown", "halt", "poweroff":
            hit = true
        case "init", "telinit":
            hit = positional.contains { ["0", "6", "1", "s"].contains($0) }
        default:
            hit = writesAccessPath(name: name, args: lowered, positional: positional)
        }
        return hit ? accessReasonText : nil
    }

    /// - Input: SSH arguments after shell tokenization.
    /// - Output: whether a tunnel can be closed, and the commands SSH will run.
    /// - What: consume separate, attached and clustered options without treating
    ///   an option value as the destination or a remote argument as a local flag.
    /// - Dependencies: OpenSSH option syntax.
    static func sshOperations(_ args: [String]) -> (interruptsAccess: Bool, commands: [String]) {
        let valueFlags = Set("BbcDEeFIiJLlmOoPpQRSWw")
        var words = args[...]
        var commands: [String] = []
        var hasDestination = false
        while let word = words.first {
            if word == "--" {
                words.removeFirst()
                if !hasDestination { _ = words.popFirst() }
                break
            }
            guard word.hasPrefix("-"), word != "-" else {
                if hasDestination { break }
                words.removeFirst()
                hasDestination = true
                continue
            }
            words.removeFirst()
            var flags = word.dropFirst()
            while let flag = flags.popFirst() {
                guard valueFlags.contains(flag) else { continue }
                let value = flags.isEmpty ? words.popFirst() ?? "" : String(flags)
                if flag == "O", ["exit", "stop", "cancel"].contains(value) { return (true, []) }
                if flag == "o" {
                    let option = value.drop(while: { $0.isWhitespace })
                    let pair = option.split(maxSplits: 1) { $0 == "=" || $0.isWhitespace }
                    if pair.count == 2, ["remotecommand", "proxycommand", "localcommand"].contains(pair[0].lowercased()) {
                        // OpenSSH accepts Key value, Key=value and Key = value.
                        var command = option.dropFirst(pair[0].count).drop(while: { $0.isWhitespace })
                        if command.first == "=" { command = command.dropFirst().drop(while: { $0.isWhitespace }) }
                        if !command.isEmpty { commands.append(String(command)) }
                    }
                }
                break
            }
        }
        if !words.isEmpty { commands.append(words.joined(separator: " ")) }
        return (false, commands)
    }

    /// - Input: команда файрвола, аргументы (lowercase и как есть). - Output: true для изменения.
    /// - What: только просмотр (`ufw status`, `iptables -L/-S`, `nft list`) обычный.
    /// - Dependencies: нет.
    private static func firewallChanges(name: String, args: [String], rawArgs: [String],
                                        positional: [String]) -> Bool {
        switch name {
        case "ufw":
            return !["status", "show", "app", "version"].contains(positional.first ?? "status")
        case "iptables", "ip6tables":
            // Регистр важен (-S — список правил, -s — адрес), поэтому смотрим rawArgs.
            let changes: Set<Character> = ["A", "I", "D", "R", "F", "X", "P", "N", "Z", "E"]
            let longChanges = ["--append", "--insert", "--delete", "--replace", "--flush", "--delete-chain",
                               "--policy", "--new-chain", "--zero", "--rename-chain"]
            let changing = rawArgs.contains { arg in
                longChanges.contains { arg.hasPrefix($0) }
                    || (arg.hasPrefix("-") && !arg.hasPrefix("--") && arg.dropFirst().contains { changes.contains($0) })
            }
            let listing = rawArgs.contains { arg in
                arg == "--list" || arg == "--list-rules"
                    || (arg.hasPrefix("-") && !arg.hasPrefix("--") && (arg.contains("L") || arg.contains("S")))
            }
            return changing || !listing
        case "nft":
            return !["list", "--version", "-v"].contains(positional.first ?? args.first ?? "")
        case "firewall-cmd":
            return !args.allSatisfy { $0.hasPrefix("--list") || $0.hasPrefix("--get") || $0.hasPrefix("--query")
                || $0 == "--state" || $0.hasPrefix("--zone") }
        case "pfctl":
            var flags = args[...]
            while let flag = flags.popFirst() {
                if flag == "-v" { continue }
                guard flag.hasPrefix("-s") else { return true }
                if flag == "-s" {
                    guard let selector = flags.popFirst(), !selector.hasPrefix("-") else { return true }
                }
            }
            return false
        default:
            return true
        }
    }

    /// - Input: сетевая команда и аргументы. - Output: true для изменения.
    /// - What: `ip addr show`, `ip route`, `nmcli dev status` — просмотр.
    /// - Dependencies: нет.
    private static func networkChanges(name: String, args: [String], positional: [String]) -> Bool {
        let changeVerbs: Set<String> = ["add", "del", "delete", "flush", "replace", "change", "set",
                                        "down", "up", "modify", "disconnect", "off", "reload", "apply",
                                        "logout", "remove"]
        switch name {
        case "ifdown":
            return true
        case "ifconfig":
            return positional.count > 1 || args.contains("down")
        case "networksetup":
            return args.contains { $0.hasPrefix("-set") || $0.hasPrefix("-remove") || $0.hasPrefix("-delete") }
        case "netplan":
            return ["apply", "try", "set"].contains(positional.first ?? "")
        default:
            return positional.contains { changeVerbs.contains($0) }
        }
    }

    /// - Input: systemctl/service и позиционные аргументы. - Output: true для остановки доступа.
    /// - What: stop/restart/disable/mask/kill служб ssh/сети/файрвола; isolate,
    ///   reboot, poweroff, rescue, emergency.
    /// - Dependencies: `accessServiceMarkers`.
    private static func serviceStops(name: String, positional: [String]) -> Bool {
        let power: Set<String> = ["reboot", "poweroff", "halt", "kexec", "isolate", "rescue", "emergency", "default"]
        let stops: Set<String> = ["stop", "restart", "disable", "mask", "kill", "try-restart",
                                  "reload-or-restart", "force-reload"]
        if name == "systemctl" {
            guard let verb = positional.first else { return false }
            if power.contains(verb) { return true }
            guard stops.contains(verb) else { return false }
            return positional.dropFirst().contains { unit in accessServiceMarkers.contains { unit.contains($0) } }
        }
        // service <unit> <verb>
        guard positional.count >= 2 else { return false }
        let unit = positional[0]
        return stops.contains(positional[1]) && accessServiceMarkers.contains { unit.contains($0) }
    }

    /// - Input: команда и аргументы. - Output: true, если команда пишет в путь доступа.
    /// - What: редакторы, mv/rm/chmod/tee и т. п. по любому аргументу;
    ///   cp/rsync/install/ln — только по месту назначения (бэкап ОТТУДА обычный);
    ///   sed/perl — только с `-i`.
    /// - Dependencies: `accessPathMarkers`.
    private static func writesAccessPath(name: String, args: [String], positional: [String]) -> Bool {
        let anyArgWriters: Set<String> = ["vi", "vim", "nvim", "nano", "emacs", "ed", "tee", "truncate", "mv",
                                          "rm", "chmod", "chown", "chattr", "shred", "unlink", "dd"]
        let destinationWriters: Set<String> = ["cp", "rsync", "install", "ln", "scp"]
        let isAccess: (String) -> Bool = { token in accessPathMarkers.contains { token.contains($0) } }
        if anyArgWriters.contains(name) {
            return args.contains(where: isAccess)
        }
        if destinationWriters.contains(name) {
            // `cp sshd_config sshd_config.bak-2026-12-12` — это бэкап, он обычный.
            let destination = positional.last ?? ""
            return positional.count >= 2 && isAccess(destination) && !isBackupName(destination)
        }
        if name == "sed" || name == "perl" {
            let inPlace = args.contains { $0.hasPrefix("-i") || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("i")) }
            return inPlace && args.contains(where: isAccess)
        }
        return false
    }

    /// - Input: аргументы `gh`. - Output: `githubReasonText` или nil.
    /// - What: repo delete/archive/rename/edit --visibility/sync --force,
    ///   любой `… delete`, pr merge, api -X DELETE/PATCH/PUT,
    ///   secret/variable set/delete, workflow disable, auth logout.
    /// - Dependencies: нет.
    package static func ghReason(_ args: [String]) -> String? {
        let lowered = args.map { $0.lowercased() }
        // Глобальные флаги со значением (`gh -R owner/repo pr merge 1`).
        var positional: [String] = []
        var skipNext = false
        for arg in lowered {
            if skipNext {
                skipNext = false
                continue
            }
            if ["-r", "--repo", "--hostname"].contains(arg) {
                skipNext = true
                continue
            }
            if !arg.hasPrefix("-") { positional.append(arg) }
        }
        guard let group = positional.first else { return nil }
        let verb = positional.count > 1 ? positional[1] : ""
        if ["delete", "delete-asset", "remove"].contains(verb) { return githubReasonText }
        switch group {
        case "repo":
            if ["archive", "rename", "unarchive"].contains(verb) { return githubReasonText }
            if verb == "edit", lowered.contains(where: { $0.hasPrefix("--visibility") || $0.hasPrefix("--default-branch") }) {
                return githubReasonText
            }
            if verb == "sync", lowered.contains("--force") { return githubReasonText }
        case "pr":
            if verb == "merge" { return githubReasonText }
        case "api":
            if apiMethodWrites(lowered) { return githubReasonText }
        case "secret", "variable":
            if verb == "set" { return githubReasonText }
        case "workflow":
            if verb == "disable" { return githubReasonText }
        case "auth":
            if verb == "logout" { return githubReasonText }
        default:
            break
        }
        return nil
    }

    /// - Input: аргументы `gh api` (lowercase). - Output: true для DELETE/PATCH/PUT.
    /// - What: формы `-X DELETE`, `-XDELETE`, `--method DELETE`, `--method=DELETE`.
    /// - Dependencies: нет.
    private static func apiMethodWrites(_ args: [String]) -> Bool {
        let writes: Set<String> = ["delete", "patch", "put"]
        for (index, arg) in args.enumerated() {
            if arg == "-x" || arg == "--method", index + 1 < args.count, writes.contains(args[index + 1]) {
                return true
            }
            if arg.hasPrefix("--method="), writes.contains(String(arg.dropFirst("--method=".count))) { return true }
            if arg.hasPrefix("-x"), arg.count > 2, writes.contains(String(arg.dropFirst(2))) { return true }
        }
        return false
    }
}
