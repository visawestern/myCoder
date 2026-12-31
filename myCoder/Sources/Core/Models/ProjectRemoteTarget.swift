import Foundation

/// Inert, byte-exact description of a project-registered remote target.
/// No networking, credential lookup, filesystem resolution or grant creation.
package struct ProjectRemoteTarget: Equatable, Sendable {
    package struct Project: Equatable, Sendable {
        package let stableID: Data
        package let registeredRoot: Data

        package init?(stableID: String, registeredRoot: String) {
            guard RemoteTargetShape.validIdentity(stableID),
                  RemoteTargetShape.validRoot(registeredRoot) else { return nil }
            self.stableID = Data(stableID.utf8)
            self.registeredRoot = Data(registeredRoot.utf8)
        }
    }

    /// Host spelling is exact, not a match against an SSH config alias.
    /// Only explicit ASCII DNS names, canonical IPv4 and bare lower-case IPv6
    /// spellings are accepted. No lookup or address resolution happens here.
    package struct Endpoint: Equatable, Sendable {
        package let host: String
        package let login: String
        package let port: UInt16

        package init?(host: String, login: String, port: Int) {
            guard RemoteTargetShape.validHost(host), RemoteTargetShape.validLogin(login),
                  (1...65_535).contains(port) else { return nil }
            self.host = host
            self.login = login
            self.port = UInt16(port)
        }
    }

    package let id: UUID
    package let revision: UInt64
    package let project: Project
    package let endpoint: Endpoint
    package let remoteRoot: Data
    /// SHA-256 of the public host key blob, NOT a credential.
    package let hostKeySHA256: Data

    package init?(id: UUID, revision: UInt64, project: Project, endpoint: Endpoint,
                  remoteRoot: String, hostKeySHA256: Data) {
        guard revision > 0, RemoteTargetShape.validRoot(remoteRoot),
              hostKeySHA256.count == 32 else { return nil }
        self.id = id
        self.revision = revision
        self.project = project
        self.endpoint = endpoint
        self.remoteRoot = Data(remoteRoot.utf8)
        self.hostKeySHA256 = hostKeySHA256
    }
}

/// Conservative lexical shape checks; these are not proof of local or remote
/// physical path containment, name resolution, or peer identity.
enum RemoteTargetShape {
    /// - Input: exact persisted opaque identifier.
    /// - Output: whether bounded nonempty UTF-8 is structurally valid.
    /// - What: reject control characters without trimming or canonicalizing.
    /// - Dependencies: Foundation CharacterSet.
    static func validIdentity(_ string: String) -> Bool {
        (1...1_024).contains(string.utf8.count)
            && !string.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    /// - Input: an already selected exact absolute project root.
    /// - Output: whether its lexical form is bounded and non-ambiguous.
    /// - What: reject root, empty, control, dot and parent components; no path lookup.
    /// - Dependencies: exact UTF-8 and component splitting.
    static func validRoot(_ string: String) -> Bool {
        guard (2...4_096).contains(string.utf8.count), string.utf8.first == 47,
              !string.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        let components = string.utf8.dropFirst().split(separator: 47, omittingEmptySubsequences: false)
        return components.allSatisfy {
            !$0.isEmpty && !$0.elementsEqual([46]) && !$0.elementsEqual([46, 46])
        }
    }

    /// - Input: the explicitly selected login name.
    /// - Output: whether it is a conservative ASCII account spelling.
    /// - What: reject option/path/control/user-at-host syntax, not resolve user accounts.
    /// - Dependencies: bounded ASCII bytes.
    static func validLogin(_ string: String) -> Bool {
        let bytes = string.utf8
        return (1...128).contains(bytes.count)
            && bytes.first.map { isLetter($0) || $0 == 95 || isDigit($0) } == true
            && bytes.allSatisfy { isLetter($0) || isDigit($0) || [45, 46, 95].contains($0) }
    }

    /// - Input: explicit host spelling (not a URI or login@host).
    /// - Output: true only for a bounded DNS name or supported raw IP spelling.
    /// - What: never canonicalize aliases or parse transport options; no DNS calls.
    /// - Dependencies: ASCII DNS label, IPv4 and IPv6 lexical validation.
    static func validHost(_ host: String) -> Bool {
        let bytes = host.utf8
        guard (1...253).contains(bytes.count), bytes.allSatisfy({ $0 < 128 }) else { return false }
        if host.contains(":") { return validIPv6(host) }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        if labels.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy(isDigit) }) {
            return labels.count == 4 && labels.allSatisfy { label in
                guard (1...3).contains(label.utf8.count), let number = UInt8(String(label)) else { return false }
                return String(number).utf8.elementsEqual(label.utf8)
            }
        }
        // A short name or wholly numeric final label can invoke search-domain
        // or numeric-address interpretation. Require an explicit DNS name instead.
        guard labels.count >= 2, let last = labels.last,
              last.utf8.first.map(isLowercaseLetter) == true else { return false }
        return labels.allSatisfy { label in
            let value = label.utf8
            return (1...63).contains(value.count) && value.first != 45 && value.last != 45
                && value.allSatisfy { isLowercaseLetter($0) || isDigit($0) || $0 == 45 }
        }
    }

    /// - Input: raw, bare IPv6 text, without a zone identifier or IPv4 tail.
    /// - Output: whether it represents eight hexadecimal groups with optional compression.
    /// - What: accept explicit unambiguous lower-case groups, retain spelling byte-for-byte.
    /// - Dependencies: exact textual splitting and ASCII hexadecimal digits.
    private static func validIPv6(_ host: String) -> Bool {
        let halves = host.components(separatedBy: "::")
        if halves.count == 1 {
            let groups = host.split(separator: ":", omittingEmptySubsequences: false)
            return groups.count == 8 && groups.allSatisfy(validIPv6Group)
        }
        guard halves.count == 2 else { return false }
        let groups = halves.flatMap { half in
            half.isEmpty ? [] : half.split(separator: ":", omittingEmptySubsequences: false)
        }
        return groups.count < 8 && groups.allSatisfy(validIPv6Group)
    }

    /// - Input: one IPv6 hexadecimal component.
    /// - Output: lower-case, non-padded group validity.
    /// - What: do not accept an alias spelling by changing the component.
    /// - Dependencies: ASCII hexadecimal bytes.
    private static func validIPv6Group(_ group: Substring) -> Bool {
        (1...4).contains(group.utf8.count) && (group.utf8.count == 1 || group.utf8.first != 48)
            && group.utf8.allSatisfy { isDigit($0) || (97...102).contains($0) }
    }

    /// - Input: one ASCII byte.
    /// - Output: membership in a lower-case letter range.
    /// - What: explicitly exclude Unicode lookalikes and upper-case aliases.
    /// - Dependencies: ASCII range.
    private static func isLowercaseLetter(_ byte: UInt8) -> Bool {
        (97...122).contains(byte)
    }

    /// - Input: one ASCII byte.
    /// - Output: membership in either letter range.
    /// - What: account spelling can be case-sensitive.
    /// - Dependencies: ASCII ranges.
    private static func isLetter(_ byte: UInt8) -> Bool {
        isLowercaseLetter(byte) || (65...90).contains(byte)
    }

    /// - Input: one ASCII byte.
    /// - Output: decimal digit membership.
    /// - What: exclude non-ASCII digit lookalikes.
    /// - Dependencies: ASCII range.
    private static func isDigit(_ byte: UInt8) -> Bool {
        (48...57).contains(byte)
    }
}
