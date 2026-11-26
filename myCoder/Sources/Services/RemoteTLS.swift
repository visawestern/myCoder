import Foundation
import Network
import Security
import CryptoKit

enum RemoteTLSError: LocalizedError {
    case identityNotFound
    case identityInvalid
    case pinningUnavailable

    var errorDescription: String? {
        switch self {
        case .identityNotFound: return "Remote HTTPS identity resource is missing"
        case .identityInvalid: return "Remote HTTPS identity could not be imported"
        case .pinningUnavailable: return "Server certificate chain is unavailable"
        }
    }
}

/// Локальный HTTPS-сертификат и его pinning на клиенте.
///
/// Сертификат самоподписанный и живёт только для соединения myCoder↔myCoder;
/// клиент принимает его только при совпадении SHA-256 отпечатка. Токен и
/// сессионный ключ поэтому передаются по шифрованному TLS-каналу, а не в
/// открытом HTTP.
enum RemoteTLS {
    static let identityResource = "RemoteLocalIdentity"
    static let identityPassword = "mycoder-remote-local"
    static let pinnedCertificateSHA256 =
        "ceb8d55b6519e85c0904faa629c44f8dc38e7da53045c01d8253ef6a8e8241ae"

    /// Загружает PKCS#12 identity из resource bundle приложения.
    ///
    /// - Input: bundle с ресурсами таргета `myCoder`.
    /// - Output: `SecIdentity` для TLS-листнера.
    /// - What: импортирует заранее созданный локальный сертификат.
    /// - Dependencies: Security framework, SPM resource bundle.
    static func loadIdentity(from bundle: Bundle = MiMoLogoLoader.resourceBundle) throws -> SecIdentity {
        guard let url = bundle.url(forResource: identityResource, withExtension: "p12")
                ?? Bundle.main.url(forResource: identityResource, withExtension: "p12") else {
            throw RemoteTLSError.identityNotFound
        }
        return try loadIdentity(at: url)
    }

    /// Импортирует identity по прямому URL (используется тестами).
    static func loadIdentity(at url: URL) throws -> SecIdentity {
        let data = try Data(contentsOf: url)
        var imported: CFArray?
        let options: [CFString: Any] = [kSecImportExportPassphrase: identityPassword]
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &imported)
        guard status == errSecSuccess,
              let items = imported as? [[String: Any]],
              let rawIdentity = items.first?[kSecImportItemIdentity as String] else {
            throw RemoteTLSError.identityInvalid
        }
        return rawIdentity as! SecIdentity
    }

    /// Настраивает TLS ≥1.2 с локальным identity.
    ///
    /// - Input: identity сервера.
    /// - Output: options для `NWParameters(tls:tcp:)`.
    /// - What: задаёт минимальную версию TLS и сертификат сервера.
    /// - Dependencies: Network.framework, Security framework.
    static func options(identity: SecIdentity) throws -> NWProtocolTLS.Options {
        let options = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(
            options.securityProtocolOptions, .TLSv12)
        guard let secIdentity = sec_identity_create(identity) else {
            throw RemoteTLSError.identityInvalid
        }
        sec_protocol_options_set_local_identity(options.securityProtocolOptions, secIdentity)
        return options
    }

    /// Проверяет, что сервер предъявил именно наш локальный сертификат.
    ///
    /// - Input: `SecTrust` из URLAuthenticationChallenge.
    /// - Output: true только при совпадении отпечатка SHA-256.
    /// - What: сравнивает DER-байты листового сертификата с закреплённым hash.
    /// - Dependencies: Security, CryptoKit.
    static func isPinned(_ trust: SecTrust) -> Bool {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else { return false }
        let der = SecCertificateCopyData(leaf) as Data
        let digest = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
        return digest == pinnedCertificateSHA256
    }
}
