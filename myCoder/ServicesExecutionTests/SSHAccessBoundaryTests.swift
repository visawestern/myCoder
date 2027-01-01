import Testing
@testable import MyCoderServicesExecution

/// Parser-only checks. Never launch a shell or contact a server.
@Suite("SSH destinations, option boundaries and remote access")
struct SSHAccessBoundaryTests {
    @Test func optionTerminatorPreservesRemoteArguments() {
        for words in [["--", "stage"], ["stage", "--"], ["-p", "2222", "--", "stage"]] {
            let parsed = DestructiveCommandGuard.sshOperations(words + ["sha256sum", "dist/index.html"])
            #expect(!parsed.interruptsAccess)
            #expect(parsed.commands == ["sha256sum dist/index.html"])
        }
        #expect(DestructiveCommandGuard.sshOperations(["--"]).commands.isEmpty)
        #expect(DestructiveCommandGuard.risk(for: "ssh -- stage 'sudo systemctl stop sshd'").isDestructive)
        #expect(!DestructiveCommandGuard.risk(for: "ssh stage -- 'systemctl status sshd'").isDestructive)
    }

    @Test func accessOptionsRespectOpenSSHWhitespace() {
        for key in ["RemoteCommand", "LocalCommand", "ProxyCommand"] {
            for separator in ["=", " ", " = ", "  ", "= "] {
                let command = "ssh -o '\(key)\(separator)sudo systemctl stop sshd' stage"
                #expect(DestructiveCommandGuard.risk(for: command).isDestructive, "\(command)")
                #expect(!DestructiveCommandGuard.risk(for: "ssh -o '\(key)\(separator)uname -a' stage").isDestructive)
            }
        }
    }

    @Test func accessAndServiceHealthAreDifferent() {
        for remote in ["ifdown eth0", "netplan apply", "networksetup -setmanual en0",
                       "ip link set eth0 down", "iptables -F", "nft flush ruleset", "ufw enable",
                       "service ssh restart", "systemctl restart sshd", "pkill autossh", "userdel deploy",
                       "echo x > /etc/ssh/sshd_config", "chmod 600 ~/.ssh/authorized_keys",
                       "cp new /etc/ssh/sshd_config", "sed -i s/a/b/ /etc/ssh/sshd_config",
                       "firewall-cmd --reload", "pfctl -d", "pfctl -s info -d", "pfctl -s -d", "init 6", "reboot"] {
            #expect(DestructiveCommandGuard.risk(for: "ssh -- app '\(remote)'").isDestructive, "\(remote)")
        }
        for remote in ["ifconfig eth0", "iptables -S", "nft list ruleset", "ufw status",
                       "service ssh status", "firewall-cmd --state", "pfctl -s info",
                       "cp /etc/ssh/sshd_config /etc/ssh/sshd_config.bak", "sshd -t", "systemctl restart app"] {
            #expect(!DestructiveCommandGuard.risk(for: "ssh -- app '\(remote)'").isDestructive, "\(remote)")
        }
    }
}
