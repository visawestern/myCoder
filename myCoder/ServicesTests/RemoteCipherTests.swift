import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Сжатый + AES-128-GCM запечатанный обмен: ключ сессии не попадает в envelope,
/// подмена трафика отвергается аутентичным тегом.
@Suite("RemoteCipher — compact authenticated envelope")
struct RemoteCipherTests {

    @Test("round-trip: JSON сжимается и восстанавливается побайтово")
    func roundTrip() throws {
        let key = RemoteCipher.makeSessionKey()
        #expect(key.count == 16)
        let payload = Data(#"{"app":{"language":"Russian"},"sessions":[{"id":"s1"}]}"#.utf8)
        let envelope = try RemoteCipher.seal(payload, key: key)
        #expect(envelope.hasPrefix("v1."))
        #expect(!envelope.contains("Russian"))
        #expect(try RemoteCipher.open(envelope, key: key) == payload)
    }

    @Test("compression: повторяющийся state даёт заметно меньший envelope")
    func compression() throws {
        let key = RemoteCipher.makeSessionKey()
        let repetitive = String(repeating: #"{"provider":"ollama","model":"qwen3"},"#, count: 200)
        let payload = Data(repetitive.utf8)
        let envelope = try RemoteCipher.seal(payload, key: key)
        #expect(envelope.utf8.count < payload.count / 3)
        #expect(try RemoteCipher.open(envelope, key: key) == payload)
    }

    @Test("tampering и чужой ключ отвергаются")
    func authentication() throws {
        let key = RemoteCipher.makeSessionKey()
        let envelope = try RemoteCipher.seal(Data("secret".utf8), key: key)
        var parts = envelope.split(separator: ".").map(String.init)
        parts[2] = parts[2].dropLast(4) + "AAAA"
        do {
            _ = try RemoteCipher.open(parts.joined(separator: "."), key: key)
            Issue.record("tampered envelope must be rejected")
        } catch { }
        do {
            _ = try RemoteCipher.open(envelope, key: RemoteCipher.makeSessionKey())
            Issue.record("wrong key must be rejected")
        } catch { }
        #expect(throws: RemoteCipher.CipherError.invalidKey) {
            try RemoteCipher.seal(Data("x".utf8), key: Data([1, 2, 3]))
        }
    }
}
