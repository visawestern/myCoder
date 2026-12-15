import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Чистая проверка быстрого пути: несуществующий проект не имеет данных
/// в глобальной БД — размер 0 без её открытия (директива 2026-12-13:
/// namespace.txt больше нет, быстрый путь — по существованию проекта).
///читает size = 0, не открывая огромную `~/.mycoder/mycoder.db`.
@Test("projectDatabaseSize: несуществующий проект → 0 без открытия БД")
func projectSizeWithoutMarkerIsZeroFast() {
    let path = "/tmp/mycoder-no-marker-\(UUID().uuidString)"
    let start = Date()
    let size = ProjectStorageAdmin.projectDatabaseSize(projectPath: path)
    let elapsed = Date().timeIntervalSince(start)
    #expect(size == 0)
    #expect(elapsed < 1.0, "без проекта не должна открываться 1GB БД (прошло \(elapsed)s)")
}

/// Покрытие ProjectStorageAdmin: archiveAllInactive, StorageQuotaStatus,
/// quotaStatus (с пустыми/несуществующими путями).
@MainActor
@Suite("ProjectStorageAdmin — архивация и квоты")
struct ProjectStorageAdminTests {

    private func entry(
        path: String = "/p/\(UUID().uuidString)",
        name: String = "p",
        lastOpenedAt: Date = Date(),
        archivedAt: Date? = nil
    ) -> ProjectRegistryEntry {
        ProjectRegistryEntry(path: path, name: name,
                             lastOpenedAt: lastOpenedAt,
                             archivedAt: archivedAt)
    }

    // MARK: - archiveAllInactive

    @Test("archiveAllInactive: архивирует неактивные, пропускает активные/архивные")
    func archiveInactive() {
        let now = Date()
        let old = now.addingTimeInterval(-10 * 86400)
        let active = entry(lastOpenedAt: now)
        let inactive = entry(lastOpenedAt: old)
        let archived = entry(lastOpenedAt: old, archivedAt: old)
        let result = ProjectStorageAdmin.archiveAllInactive(days: 7, now: now, in: [active, inactive, archived])
        #expect(!result[0].isArchived)
        #expect(result[1].isArchived)
        #expect(result[1].archivedAt == now)
        #expect(result[2].isArchived)
        #expect(result[2].archivedAt == old, "уже архивная не меняется")
    }

    @Test("archiveAllInactive: ровно на границе не архивируется")
    func archiveBoundary() {
        let now = Date()
        let edge = entry(lastOpenedAt: now.addingTimeInterval(-7 * 86400))
        let result = ProjectStorageAdmin.archiveAllInactive(days: 7, now: now, in: [edge])
        #expect(!result[0].isArchived)
    }

    // MARK: - StorageQuotaStatus

    @Test("StorageQuotaStatus: isOverQuota/overByBytes/overPercent")
    func quotaStatusComputed() {
        let under = ProjectStorageAdmin.StorageQuotaStatus(
            totalBytes: 100, thresholdBytes: 200, archivableBytes: 10, archivedBytes: 0)
        #expect(!under.isOverQuota)
        #expect(under.overByBytes == 0)
        #expect(under.overPercent == 50)
        let over = ProjectStorageAdmin.StorageQuotaStatus(
            totalBytes: 400, thresholdBytes: 200, archivableBytes: 0, archivedBytes: 0)
        #expect(over.isOverQuota)
        #expect(over.overByBytes == 200)
        #expect(over.overPercent == 200)
        let zeroThreshold = ProjectStorageAdmin.StorageQuotaStatus(
            totalBytes: 100, thresholdBytes: 0, archivableBytes: 0, archivedBytes: 0)
        #expect(zeroThreshold.overPercent == 0)
    }

    // MARK: - quotaStatus

    @Test("quotaStatus: пустой список → нули")
    func quotaStatusEmpty() {
        let status = ProjectStorageAdmin.quotaStatus(projects: [], thresholdBytes: 1000)
        #expect(status.totalBytes == 0)
        #expect(status.archivableBytes == 0)
        #expect(status.archivedBytes == 0)
        #expect(!status.isOverQuota)
    }

    @Test("quotaStatus: несуществующие пути имеют размер 0")
    func quotaStatusNonexistentProjects() {
        // Пути не существуют → projectDatabaseSize равен 0, сумма 0.
        let status = ProjectStorageAdmin.quotaStatus(
            projects: [
                entry(path: "/tmp/nope-\(UUID().uuidString)", lastOpenedAt: Date(timeIntervalSince1970: 0)),
                entry(path: "/tmp/nope2-\(UUID().uuidString)", archivedAt: Date()),
            ],
            thresholdBytes: 10)
        #expect(status.totalBytes == 0)
        #expect(status.archivableBytes == 0)
        #expect(status.archivedBytes == 0)
    }
}
