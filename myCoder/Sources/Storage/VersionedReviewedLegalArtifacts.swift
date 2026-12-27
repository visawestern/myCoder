import Foundation

/// Fixed, separately bundled complete upstream legal texts. The approved
/// resource identity is not a license opinion, guide approval, or executable
/// source. No arbitrary path, URL, discovery, or network read is accepted.
package enum VersionedReviewedLegalArtifacts {
    package enum Kind: String, Codable, Sendable { case license, notice }

    package struct Descriptor: Equatable, Sendable {
        package let id: String
        package let kind: Kind
        let resourceName: String
        package let licenseID: String
        package let sourceRepo: String
        package let sourceCommit: String
        package let sourcePath: String
        package let sourceBlob: String
        package let sha256: String
        package let byteCount: Int
    }

    package struct Reference: Codable, Equatable, Sendable {
        package let id: String
        package let sha256: String

        /// - Input: exact artifact ID and recorded expected SHA-256.
        /// - Output: inert symbolic reference, not a file path or authority.
        /// - What: validation is separate against the fixed compiled list.
        /// - Dependencies: no IO.
        package init(id: String, sha256: String) {
            self.id = id
            self.sha256 = sha256
        }
    }

    /// A complete verified byte snapshot. An explicit reader can display
    /// literal text or export these exact bytes without reinterpretation.
    package struct Receipt: Equatable, Sendable, Identifiable {
        package let descriptor: Descriptor
        package let utf8: Data
        package let text: String
        package var id: String { descriptor.id }
    }

    package enum ArtifactError: Error, Equatable {
        case unapprovedIdentity
        case missingResource
        case invalidResource
        case mismatchedEdition
    }

    package static let maximumBytes = 262_144
    package static let approvedDescriptors: [Descriptor] = [
        Descriptor(id: "kotlin-website-apache-2-0", kind: .license,
                   resourceName: "reviewed_legal_kotlin_website_apache_2_0",
                   licenseID: "Apache-2.0", sourceRepo: "JetBrains/kotlin-web-site",
                   sourceCommit: "1c0bacf795bdbe9f3f652bb071b6d2e36355c2ea", sourcePath: "LICENSE",
                   sourceBlob: "8dada3edaf50dbc082c9a125058f25def75e625a",
                   sha256: "b40930bbcf80744c86c46a12bc9da056641d722716c378f5659b9e555ef833e1",
                   byteCount: 11357),
        Descriptor(id: "kotlinx-coroutines-apache-2-0", kind: .license,
                   resourceName: "reviewed_legal_kotlinx_coroutines_apache_2_0",
                   licenseID: "Apache-2.0", sourceRepo: "Kotlin/kotlinx.coroutines",
                   sourceCommit: "c4b492a719ab8e944c183cb7f00d8ba494fc2715", sourcePath: "LICENSE.txt",
                   sourceBlob: "9c308d958bf91eafe83f66106ca692ff414a4965",
                   sha256: "b1febe6399dffb10d19d35e7663ab16300c93cb0476a94115df1cc0097a8ffd8",
                   byteCount: 11398),
        Descriptor(id: "now-in-android-apache-2-0", kind: .license,
                   resourceName: "reviewed_legal_now_in_android_apache_2_0",
                   licenseID: "Apache-2.0", sourceRepo: "android/nowinandroid",
                   sourceCommit: "2982e63cb691ad49cd009aab43dc206fee6699c2", sourcePath: "LICENSE",
                   sourceBlob: "d645695673349e3947e8e5ae42332d0ac3164cd7",
                   sha256: "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30",
                   byteCount: 11358),
        Descriptor(id: "androidx-apache-2-0", kind: .license,
                   resourceName: "reviewed_legal_androidx_apache_2_0",
                   licenseID: "Apache-2.0", sourceRepo: "androidx/androidx",
                   sourceCommit: "81a15b38f0c76e5c8f3c242ba72e4bcda1daaa32", sourcePath: "LICENSE.txt",
                   sourceBlob: "e454a52586f29b8ce8a6799163eac1f875e9ac01",
                   sha256: "809fa1ed21450f59827d1e9aec720bbc4b687434fa22283c6cb5dd82a47ab9c0",
                   byteCount: 10175),
        Descriptor(id: "kotlinx-coroutines-apache-notice", kind: .notice,
                   resourceName: "reviewed_legal_kotlinx_coroutines_apache_notice",
                   licenseID: "Apache-2.0", sourceRepo: "Kotlin/kotlinx.coroutines",
                   sourceCommit: "c4b492a719ab8e944c183cb7f00d8ba494fc2715", sourcePath: "license/NOTICE.txt",
                   sourceBlob: "fbb2395ad6cc826c73525a1284e26cb40852269f",
                   sha256: "1ab6de67ef738bffae63f9aa6a8798a35e87341c83ea28d09c8dc8ca6993232a",
                   byteCount: 452)
    ]

    /// - Input: a recorded symbolic artifact ID and digest.
    /// - Output: one exact fixed descriptor, or refusal.
    /// - What: never resolves caller-supplied paths, URL selectors or filenames.
    /// - Dependencies: fixed compiled receipt list and exact UTF-8 identity.
    package static func descriptor(for reference: Reference) throws -> Descriptor {
        guard let item = approvedDescriptors.first(where: {
            $0.id.utf8.elementsEqual(reference.id.utf8)
        }), item.sha256.utf8.elementsEqual(reference.sha256.utf8) else {
            throw ArtifactError.unapprovedIdentity
        }
        return item
    }

    /// - Input: candidate bytes for a recorded fixed legal artifact.
    /// - Output: the complete exact legal text and its original bytes.
    /// - What: verify byte count, bounded strict UTF-8 and pinned SHA-256;
    ///   partial, swapped, inserted and altered bytes are refused.
    /// - Dependencies: fixed descriptor and shared digest/UTF-8 validation.
    package static func validate(_ bytes: Data, for reference: Reference) throws -> Receipt {
        let item = try descriptor(for: reference)
        guard (1...maximumBytes).contains(item.byteCount), bytes.count == item.byteCount,
              VersionedSkillCatalogIdentity.digest(bytes).utf8.elementsEqual(item.sha256.utf8),
              let text = String(data: bytes, encoding: .utf8), Data(text.utf8) == bytes,
              VersionedSkillCatalogIdentity.validText(text, maxBytes: maximumBytes) else {
            throw ArtifactError.invalidResource
        }
        return Receipt(descriptor: item, utf8: bytes, text: text)
    }

    /// - Input: fixed legal reference and the application's resource bundle.
    /// - Output: complete verified bytes; missing and altered files fail closed.
    /// - What: one bounded local read from the compiled resource name only.
    /// - Dependencies: Foundation Bundle/FileHandle and exact validation.
    package static func read(_ reference: Reference, bundle: Bundle = AgentResourceCatalog.catalogBundle) throws -> Receipt {
        let item = try descriptor(for: reference)
        guard let url = bundle.url(forResource: item.resourceName, withExtension: "txt")
                ?? bundle.url(forResource: item.resourceName, withExtension: "txt", subdirectory: "Catalog") else {
            throw ArtifactError.missingResource
        }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size == item.byteCount, (1...maximumBytes).contains(size) else {
            throw ArtifactError.invalidResource
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() } // best-effort: closing read-only handle cannot change approved bytes
        guard let bytes = try handle.read(upToCount: item.byteCount + 1) else {
            throw ArtifactError.invalidResource
        }
        return try validate(bytes, for: reference)
    }

    /// Exact identity of the legal declaration attached to a future reviewed
    /// pack row, supplied from fixed manifest bytes only.
    package struct EditionRights: Sendable {
        package let licenseID: String
        package let sourceRepo: String
        package let sourceCommit: String
        package let licensePath: String
        package let licenseBlob: String
        package let licenseSHA256: String
        package let storedNotice: String

        /// - Input: exact row rights declaration and bounded stored attribution.
        /// - Output: a value for fixed-reference validation.
        /// - What: does not perform or certify legal review.
        /// - Dependencies: no IO.
        package init(licenseID: String, sourceRepo: String, sourceCommit: String, licensePath: String,
                     licenseBlob: String, licenseSHA256: String, storedNotice: String) {
            self.licenseID = licenseID
            self.sourceRepo = sourceRepo
            self.sourceCommit = sourceCommit
            self.licensePath = licensePath
            self.licenseBlob = licenseBlob
            self.licenseSHA256 = licenseSHA256
            self.storedNotice = storedNotice
        }
    }

    /// - Input: fixed pack-authorized IDs, exact row rights and declared references.
    /// - Output: the complete expected references in descriptor order, or refusal.
    /// - What: a bundled Apache-2.0 row requires its exact license and all
    ///   explicitly applicable NOTICE artifacts; missing/swap/foreign references
    ///   fail closed. Compact attribution must explicitly name each ID and digest.
    /// - Dependencies: fixed legal descriptors and byte-exact source identity.
    package static func references(for rights: EditionRights, declared: [Reference],
                                   allowedArtifactIDs: Set<String>) throws -> [Reference] {
        guard allowedArtifactIDs.isSubset(of: Set(approvedDescriptors.map(\.id))) else {
            throw ArtifactError.unapprovedIdentity
        }
        let applicable = approvedDescriptors.filter {
            $0.sourceRepo.utf8.elementsEqual(rights.sourceRepo.utf8)
                && $0.sourceCommit.utf8.elementsEqual(rights.sourceCommit.utf8)
        }
        if applicable.isEmpty {
            guard declared.isEmpty, rights.licenseID != "Apache-2.0" else {
                throw ArtifactError.mismatchedEdition
            }
            return []
        }
        guard Set(applicable.map(\.id)).isSubset(of: allowedArtifactIDs) else {
            throw ArtifactError.mismatchedEdition
        }
        let expected = applicable
        let licenses = expected.filter { $0.kind == .license }
        guard licenses.count == 1, let license = licenses.first,
              license.licenseID.utf8.elementsEqual(rights.licenseID.utf8),
              license.sourcePath.utf8.elementsEqual(rights.licensePath.utf8),
              license.sourceBlob.utf8.elementsEqual(rights.licenseBlob.utf8),
              license.sha256.utf8.elementsEqual(rights.licenseSHA256.utf8),
              declared.count == expected.count,
              Set(declared.map(\.id)).count == declared.count,
              expected.allSatisfy({ item in
                  declared.contains(where: { ref in
                      ref.id.utf8.elementsEqual(item.id.utf8)
                          && ref.sha256.utf8.elementsEqual(item.sha256.utf8)
                  }) && rights.storedNotice.contains(item.id)
                      && rights.storedNotice.contains(item.sha256)
              }) else {
            throw ArtifactError.mismatchedEdition
        }
        return expected.map { Reference(id: $0.id, sha256: $0.sha256) }
    }

    /// - Input: the compiled pack's complete set of required legal IDs.
    /// - Output: all verified resources before any edition import may begin.
    /// - What: rejects unknown/missing/altered resources up front; an applicable
    ///   notice may be reused by multiple editions but loaded only once here.
    /// - Dependencies: fixed descriptors and bounded verified resource reads.
    package static func preflight(_ allowedArtifactIDs: Set<String>,
                                  bundle: Bundle = AgentResourceCatalog.catalogBundle) throws {
        guard allowedArtifactIDs.isSubset(of: Set(approvedDescriptors.map(\.id))) else {
            throw ArtifactError.unapprovedIdentity
        }
        for item in approvedDescriptors where allowedArtifactIDs.contains(item.id) {
            let cohort = approvedDescriptors.filter {
                $0.sourceRepo.utf8.elementsEqual(item.sourceRepo.utf8)
                    && $0.sourceCommit.utf8.elementsEqual(item.sourceCommit.utf8)
            }
            guard Set(cohort.map(\.id)).isSubset(of: allowedArtifactIDs) else {
                throw ArtifactError.mismatchedEdition
            }
            _ = try read(Reference(id: item.id, sha256: item.sha256), bundle: bundle)
        }
    }
}
