import Foundation
import Testing
import MyCoderCore

@Suite("Passive remote server metadata input and interface languages")
struct ProjectRemoteTargetEditorInputTests {
    @Test("Only canonical unpadded OpenSSH SHA256 fingerprint text round-trips exact digest")
    func fingerprint() throws {
        let digest = Data((0..<32).map { UInt8($0) })
        let text = try #require(ProjectRemoteTargetFingerprint.render(digest))
        #expect(text.hasPrefix("SHA256:") && text.utf8.count == 50)
        #expect(ProjectRemoteTargetFingerprint.parse(text) == digest)
        #expect(ProjectRemoteTargetFingerprint.render(Data(repeating: 0, count: 31)) == nil)
        for invalid in ["", " " + text, text + " ", text + "=", text.lowercased(),
                        "SHA256:" + String(repeating: "?", count: 43), "SHA256:" + digest.base64EncodedString(),
                        "SHA256:" + String(repeating: "A", count: 42) + "B", "MD5:00:00"] {
            #expect(ProjectRemoteTargetFingerprint.parse(invalid) == nil)
        }
    }

    @Test("Editor rejects malformed endpoint, nondecimal port, nonabsolute root and wrong pin without rewriting")
    func typedDraft() throws {
        let digest = Data(repeating: 13, count: 32)
        let fingerprint = try #require(ProjectRemoteTargetFingerprint.render(digest))
        let raw = ProjectRemoteTargetEditorDraft(host: "server.example", login: "Release", port: "2222",
            remoteRoot: "/srv/cafe\u{301}", fingerprint: fingerprint)
        let input = try #require(raw.validated())
        #expect(input.endpoint.host == "server.example" && input.endpoint.port == 2222)
        #expect(input.endpoint.login == "Release")
        #expect(Data(input.remoteRoot.utf8) == Data(raw.remoteRoot.utf8))
        #expect(input.hostKeySHA256 == digest)
        for bad in ["", "0", "-1", "+22", "022", "65536", "２２", "22 ", "999999"] {
            var changed = raw
            changed.port = bad
            #expect(changed.validated() == nil)
        }
        for bad in ["ssh://server.example", "user@server.example", "Server.example", "short"] {
            var changed = raw
            changed.host = bad
            #expect(changed.validated() == nil)
        }
        var broken = raw
        broken.login = "user@host"
        #expect(broken.validated() == nil)
        broken = raw
        broken.remoteRoot = "/srv/../other"
        #expect(broken.validated() == nil)
        broken = raw
        broken.fingerprint = "SHA256:broken"
        #expect(broken.validated() == nil)
        var equivalent = raw
        equivalent.remoteRoot = "/srv/café"
        let equivalentInput = try #require(equivalent.validated())
        #expect(equivalentInput != input)
        let project = try #require(ProjectRemoteTarget.Project(stableID: "id", registeredRoot: "/synthetic/p"))
        let target = try #require(ProjectRemoteTarget(id: UUID(), revision: 1, project: project, endpoint: input.endpoint,
            remoteRoot: input.remoteRoot, hostKeySHA256: digest))
        #expect(ProjectRemoteTargetEditorDraft(target: target).validated() == input)
    }

    @Test("All ten supported locales explicitly distinguish saved-but-unverified metadata from SSH permission")
    func localeCoverage() {
        for language in AppLanguage.allCases {
            let labels = ProjectRemoteTargetEditorLabels.localized(language)
            #expect(labels.all().count == 23)
            #expect(labels.all().allSatisfy { !$0.isEmpty })
            #expect(labels.notice.contains("SSH") && labels.fingerprintHelp.contains("SHA256:"))
            #expect(labels.recorded != labels.title)
        }
        let english = ProjectRemoteTargetEditorLabels.localized(.english)
        #expect(english.notice.contains("unverified") && english.notice.contains("no server is contacted"))
        #expect(english.notice.contains("no SSH permission"))
        #expect(english.all().allSatisfy { !$0.unicodeScalars.contains { (0x0400...0x052F).contains($0.value) } })
        let russian = ProjectRemoteTargetEditorLabels.localized(.russian)
        #expect(russian.notice.contains("не проверены") && russian.notice.contains("не выдаётся"))
        #expect(russian.title != english.title)
    }
}
