import Foundation
import CryptoKit
import MyCoderCore

/// Манифест снапшота: откуда архив, под какой лицензией и с какой
/// контрольной суммой. Его пишет `scripts/build-prompt-archive.py`.
package struct PromptArchiveManifest: Codable, Equatable, Sendable {
    package let source: String
    package let commit: String
    package let license: String
    package let licenseNotice: String
    package let fetchedAt: String
    package let fragmentCount: Int
    package let jsonlSHA256: String
    package let jsonlBytes: Int
    package let categories: [String: Int]

    package init(source: String, commit: String, license: String, licenseNotice: String, fetchedAt: String, fragmentCount: Int, jsonlSHA256: String, jsonlBytes: Int, categories: [String: Int]) {
        self.source = source
        self.commit = commit
        self.license = license
        self.licenseNotice = licenseNotice
        self.fetchedAt = fetchedAt
        self.fragmentCount = fragmentCount
        self.jsonlSHA256 = jsonlSHA256
        self.jsonlBytes = jsonlBytes
        self.categories = categories
    }

    package enum CodingKeys: String, CodingKey {
        case source, commit, license
        case licenseNotice = "license_notice"
        case fetchedAt = "fetched_at"
        case fragmentCount = "fragment_count"
        case jsonlSHA256 = "jsonl_sha256"
        case jsonlBytes = "jsonl_bytes"
        case categories
    }
}

/// Снапшот, прочитанный из бандла приложения.
package struct PromptArchiveSnapshot: Sendable, Equatable {
    package let manifest: PromptArchiveManifest
    /// Байты JSONL: по их контрольной сумме база узнаёт, что снапшот сменился.
    package let data: Data
    package let fragments: [PromptFragment]

    package init(manifest: PromptArchiveManifest, data: Data, fragments: [PromptFragment]) {
        self.manifest = manifest
        self.data = data
        self.fragments = fragments
    }
}

package enum PromptArchiveBundleError: Error, Equatable, LocalizedError {
    case resourceMissing(String)
    case manifestUnreadable(String)
    case corruptLine(Int)
    case emptyIdentifier(Int)
    case duplicateId(String)
    case snapshotMismatch(expected: String, found: String)
    case countMismatch(expected: Int, found: Int)

    package var errorDescription: String? {
        switch self {
        case .resourceMissing(let name):
            return "в бандле приложения нет ресурса архива промптов: \(name)"
        case .manifestUnreadable(let reason):
            return "манифест архива промптов не читается: \(reason)"
        case .corruptLine(let number):
            return "строка \(number) снапшота архива промптов — не JSON-запись"
        case .emptyIdentifier(let number):
            return "у фрагмента в строке \(number) снапшота архива промптов пустой идентификатор"
        case .duplicateId(let id):
            return "идентификатор фрагмента повторяется в снапшоте: \(id)"
        case .snapshotMismatch(let expected, let found):
            return "контрольная сумма снапшота не совпадает с манифестом (ожидалась \(expected.prefix(12))…, получена \(found.prefix(12))…)"
        case .countMismatch(let expected, let found):
            return "в манифесте \(expected) фрагментов, в снапшоте \(found)"
        }
    }
}

/// Читает снапшот архива из ресурсов приложения и проверяет его целостность.
///
/// Ресурсы каталога `Resources` SwiftPM раскладывает в корень ресурсного
/// бандла, поэтому имена файлов уникальны (`claude_code_prompt_archive*`).
package enum PromptArchiveBundle {

    /// Бандл модуля Storage с ресурсами (доступен тестам и app-коду
    /// вместо прежнего `Bundle.module` app-таргета).
    package static var moduleBundle: Bundle { .module }

    package static let resourceStem = "claude_code_prompt_archive"
    /// Подкаталог ресурса в дереве исходников.
    package static let subdirectory = "PromptArchive"
    /// Коммит архива, с которым собрано приложение (для подписи в промпте).
    package static let commitPrefixLength = 12

    /// Надёжный поиск: главный бандл, загруженные бандлы и вложенные `.bundle`.
    ///
    /// - Input: нет.
    /// - Output: проверенный снапшот.
    /// - What: тот же обход, что у каталога навыков — работает и в `.app`
    ///   (ресурс лежит во вложенном бандле), и под `swift test` (тесты
    ///   задают `AgentResourceCatalog.catalogBundle = Bundle.module`).
    /// - Dependencies: `AgentResourceCatalog.locateResource`, `load(bundle:)`.
    package static func load() throws -> PromptArchiveSnapshot {
        do {
            return try load(preferred: AgentResourceCatalog.catalogBundle)
        } catch PromptArchiveBundleError.resourceMissing {
            // Под `swift test` главный бандл — это xctest, а ресурс лежит
            // в бандле модуля Storage (`Bundle.module`): он теперь там же,
            // где код (ресурсы таргета Storage, раунд 2).
            return try load(preferred: .module)
        }
    }

    /// Надёжный поиск от указанного бандла: он сам, главный бандл, загруженные
    /// бандлы и вложенные `.bundle`.
    ///
    /// - Input: бандл, с которого начинается поиск.
    /// - Output: проверенный снапшот.
    /// - Dependencies: `AgentResourceCatalog.locateResource`,
    ///   `load(manifestURL:archiveURL:)`.
    /// - Input: `bundle` — Bundle
    /// - Output: PromptArchiveSnapshot
    /// - What: Надёжный поиск от указанного бандла: он сам, главный бандл, загруженные бандлы и вложенные `.bundle`.
    /// - Dependencies: `Bundle`, `PromptArchiveSnapshot`, `AgentResourceCatalog.locateResource`, `PromptArchiveBundleError.resourceMissing`
    package static func load(preferred bundle: Bundle) throws -> PromptArchiveSnapshot {
        let manifestName = "\(resourceStem)_manifest"
        guard let manifestURL = AgentResourceCatalog.locateResource(
            named: manifestName, ext: "json", preferred: bundle, subdirectory: subdirectory),
            let archiveURL = AgentResourceCatalog.locateResource(
                named: resourceStem, ext: "jsonl", preferred: bundle, subdirectory: subdirectory) else {
            throw PromptArchiveBundleError.resourceMissing("\(manifestName).json")
        }
        return try load(manifestURL: manifestURL, archiveURL: archiveURL)
    }

    /// Строгий поиск в одном бандле: корень и подкаталог ресурса.
    ///
    /// - Input: бандл, в котором искать.
    /// - Output: проверенный снапшот.
    /// - What: не подхватывает ресурс из чужого бандла — так тест доказывает,
    ///   что отсутствие ресурса не остаётся незамеченным.
    /// - Dependencies: `load(manifestURL:archiveURL:)`.
    package static func load(bundle: Bundle) throws -> PromptArchiveSnapshot {
        let manifestName = "\(resourceStem)_manifest"
        guard let manifestURL = resource(manifestName, ext: "json", in: bundle) else {
            throw PromptArchiveBundleError.resourceMissing("\(manifestName).json")
        }
        guard let archiveURL = resource(resourceStem, ext: "jsonl", in: bundle) else {
            throw PromptArchiveBundleError.resourceMissing("\(resourceStem).jsonl")
        }
        return try load(manifestURL: manifestURL, archiveURL: archiveURL)
    }

    /// - Input: адреса манифеста и архива.
    /// - Output: снапшот после разбора и проверки целостности.
    /// - What: битый манифест, повреждённая строка, повтор идентификатора,
    ///   расхождение суммы или счётчика — ошибка целиком; частично доверенный
    ///   снапшот в промпт не попадает.
    /// - Dependencies: `parse(jsonl:)`, `validate(manifest:data:fragments:)`.
    package static func load(manifestURL: URL, archiveURL: URL) throws -> PromptArchiveSnapshot {
        let data = try Data(contentsOf: archiveURL)
        let manifest: PromptArchiveManifest
        do {
            manifest = try JSONDecoder().decode(
                PromptArchiveManifest.self, from: Data(contentsOf: manifestURL))
        } catch {
            throw PromptArchiveBundleError.manifestUnreadable(error.localizedDescription)
        }
        let fragments = try parse(jsonl: data)
        try validate(manifest: manifest, data: data, fragments: fragments)
        return PromptArchiveSnapshot(manifest: manifest, data: data, fragments: fragments)
    }

    /// Разбирает JSONL: одна JSON-запись на строку.
    ///
    /// - Input: байты снапшота.
    /// - Output: фрагменты в порядке файла.
    /// - What: пустые строки пропускаются, номера строк — физические. Любая
    ///   битая строка останавливает разбор с номером строки.
    /// - Dependencies: `JSONDecoder`.
    package static func parse(jsonl data: Data) throws -> [PromptFragment] {
        guard let text = String(data: data, encoding: .utf8) else {
            throw PromptArchiveBundleError.corruptLine(1)
        }
        let decoder = JSONDecoder()
        var fragments: [PromptFragment] = []
        var seen = Set<String>()
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            guard !line.isEmpty else { continue }
            let number = index + 1
            let fragment: PromptFragment
            do {
                fragment = try decoder.decode(PromptFragment.self, from: Data(line.utf8))
            } catch {
                // Номер строки уходит вызывающему, исходная причина — в лог.
                AppLog.reportFailure("Decode prompt archive line \(number)", error: error)
                throw PromptArchiveBundleError.corruptLine(number)
            }
            guard !fragment.id.isEmpty else {
                throw PromptArchiveBundleError.emptyIdentifier(number)
            }
            guard seen.insert(fragment.id).inserted else {
                throw PromptArchiveBundleError.duplicateId(fragment.id)
            }
            fragments.append(fragment)
        }
        return fragments
    }

    /// - Input: манифест, исходные байты и разобранные фрагменты.
    /// - Output: бросает ошибку при расхождении; иначе ничего.
    /// - What: контрольная сумма связывает манифест с файлом (снапшот не
    ///   подменён и не смешан с другим), счётчик — с результатом разбора.
    /// - Dependencies: `sha256Hex`.
    package static func validate(manifest: PromptArchiveManifest, data: Data,
                         fragments: [PromptFragment]) throws {
        let sha = sha256Hex(data)
        guard sha == manifest.jsonlSHA256 else {
            throw PromptArchiveBundleError.snapshotMismatch(expected: manifest.jsonlSHA256, found: sha)
        }
        guard fragments.count == manifest.fragmentCount else {
            throw PromptArchiveBundleError.countMismatch(expected: manifest.fragmentCount, found: fragments.count)
        }
    }

    /// - Input: данные.
    /// - Output: SHA-256 в нижнем регистре, 64 шестнадцатеричные цифры.
    /// - Dependencies: `CryptoKit.SHA256`.
    /// - What: считает SHA-256 данных и печатает его lowercase hex.
    package static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// - Input: имя, расширение, bundle.
    /// - Output: URL ресурса или nil.
    /// - What: ищет в корне bundle, затем в `subdirectory`.
    /// - Dependencies: `Bundle`, `subdirectory`.
    private static func resource(_ name: String, ext: String, in bundle: Bundle) -> URL? {
        bundle.url(forResource: name, withExtension: ext)
            ?? bundle.url(forResource: name, withExtension: ext, subdirectory: subdirectory)
    }
}
