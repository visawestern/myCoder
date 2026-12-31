import Foundation

/// Public OpenSSH fingerprint text only. Parsing or rendering this expected
/// digest is not verification of a host or permission to use it.
package enum ProjectRemoteTargetFingerprint {
    /// - Input: exact canonical OpenSSH SHA-256 fingerprint text.
    /// - Output: 32 public digest bytes, or nil for noncanonical/malformed input.
    /// - What: reject alternative encodings, padding and silent whitespace changes.
    /// - Dependencies: Foundation Base64 and exact byte roundtrip.
    package static func parse(_ text: String) -> Data? {
        guard text.utf8.count == 50, text.hasPrefix("SHA256:") else { return nil }
        let payload = String(text.dropFirst(7))
        guard payload.utf8.allSatisfy({ byte in
            (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 43 || byte == 47
        }), let digest = Data(base64Encoded: payload + "="), digest.count == 32,
              render(digest)?.utf8.elementsEqual(text.utf8) == true else { return nil }
        return digest
    }

    /// - Input: exactly 32 public digest bytes.
    /// - Output: canonical unpadded OpenSSH SHA-256 text, or nil.
    /// - What: display the literal stored value, never infer a verified fingerprint.
    /// - Dependencies: Foundation Base64.
    package static func render(_ digest: Data) -> String? {
        guard digest.count == 32 else { return nil }
        return "SHA256:" + String(digest.base64EncodedString().dropLast())
    }
}

/// Validated passive editor fields. This is metadata only, never a grant.
package struct ProjectRemoteTargetEditorInput: Equatable, Sendable {
    package let endpoint: ProjectRemoteTarget.Endpoint
    package let remoteRoot: String
    package let hostKeySHA256: Data

    fileprivate init(endpoint: ProjectRemoteTarget.Endpoint, remoteRoot: String, hostKeySHA256: Data) {
        self.endpoint = endpoint
        self.remoteRoot = remoteRoot
        self.hostKeySHA256 = hostKeySHA256
    }

    /// - Input: two validated metadata values.
    /// - Output: exact equality, preserving POSIX path UTF-8 identity.
    /// - What: do not collapse canonically equivalent but distinct path spellings.
    /// - Dependencies: byte equality and typed endpoint.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.endpoint == rhs.endpoint && lhs.remoteRoot.utf8.elementsEqual(rhs.remoteRoot.utf8)
            && lhs.hostKeySHA256 == rhs.hostKeySHA256
    }
}

package struct ProjectRemoteTargetEditorDraft: Equatable, Sendable {
    package var host: String
    package var login: String
    package var port: String
    package var remoteRoot: String
    package var fingerprint: String

    package init(host: String = "", login: String = "", port: String = "22", remoteRoot: String = "",
                 fingerprint: String = "") {
        self.host = host
        self.login = login
        self.port = port
        self.remoteRoot = remoteRoot
        self.fingerprint = fingerprint
    }

    package init(target: ProjectRemoteTarget) {
        host = target.endpoint.host
        login = target.endpoint.login
        port = String(target.endpoint.port)
        remoteRoot = String(decoding: target.remoteRoot, as: UTF8.self)
        fingerprint = ProjectRemoteTargetFingerprint.render(target.hostKeySHA256) ?? ""
    }

    /// - Input: this literal passive metadata draft.
    /// - Output: exact typed fields or nil, without silently rewriting host, account, root or digest.
    /// - What: constrain the decimal port and canonical fingerprint, reuse the Core destination shape.
    /// - Dependencies: ProjectRemoteTarget.Endpoint, path validation and public fingerprint parser.
    package func validated() -> ProjectRemoteTargetEditorInput? {
        guard (1...5).contains(port.utf8.count), port.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = Int(port), String(number).utf8.elementsEqual(port.utf8),
              let endpoint = ProjectRemoteTarget.Endpoint(host: host, login: login, port: number),
              RemoteTargetShape.validRoot(remoteRoot),
              let digest = ProjectRemoteTargetFingerprint.parse(fingerprint) else { return nil }
        return .init(endpoint: endpoint, remoteRoot: remoteRoot, hostKeySHA256: digest)
    }
}
