import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServicesExecution

/// Дополнительные ветки классификации риска shell-команд (крайние случаи),
/// которых нет в основном DestructiveCommandRiskTests.
@MainActor
@Suite("Destructive command risk — крайние случаи")
struct DestructiveCommandRiskEdgeTests {

    private func expectDestructive(_ command: String, reasonContains: String? = nil) {
        let risk = DestructiveCommandGuard.risk(for: command)
        #expect(risk.isDestructive, "должна быть деструктивной: \(command)")
        if let reasonContains {
            #expect(risk.reason?.lowercased().contains(reasonContains.lowercased()) == true,
                    "причина должна упоминать \(reasonContains): \(risk.reason ?? "nil")")
        }
    }

    private func expectSafe(_ command: String) {
        #expect(!DestructiveCommandGuard.risk(for: command).isDestructive,
                "не должна считаться деструктивной: \(command)")
    }

    // MARK: - rm: длинные флаги

    @Test("rm: длинные флаги рекурсии")
    func rmLongFlags() {
        expectDestructive("rm --recursive --force build", reasonContains: "delet")
        expectDestructive("rm -R tmp", reasonContains: "delet")
        expectDestructive("rm -rfI log", reasonContains: "delet")
        expectSafe("rm --force file.txt")
    }

    // MARK: - find: -execdir / -ok

    @Test("find: -execdir и -ok с rm классифицируются")
    func findExecdirOk() {
        expectDestructive("find . -execdir rm {} \\;", reasonContains: "delet")
        expectDestructive("find . -ok shred {} \\;", reasonContains: "delet")
        expectSafe("find . -name '*.log' -exec ls {} \\;")
    }

    // MARK: - Клиенты БД

    @Test("sqlite3/mariadb: дроп/транката; mongo/mongosh не распознаются")
    func otherDBClients() {
        expectDestructive("sqlite3 prod.db \"DROP TABLE users\"", reasonContains: "database")
        expectDestructive("sqlite3 prod.db \"DELETE FROM users\"", reasonContains: "database")
        expectDestructive("mariadb -e \"TRUNCATE TABLE orders\"", reasonContains: "database")
        expectSafe("sqlite3 prod.db 'SELECT * FROM users'")
        // mongo/mongosh-синтаксис (db.dropDatabase()/db.orders.drop()) не
        // содержит распознаваемых маркеров — остаётся safe.
        expectSafe("mongo --eval \"db.dropDatabase()\"")
        expectSafe("mongosh prod \"db.orders.drop()\"")
        expectSafe("mongo --eval \"db.users.find()\"")
    }

    @Test("delete без WHERE и update без WHERE в клиентах БД")
    func sqlDeleteWithoutWhere() {
        expectDestructive("sqlite3 db \"DELETE FROM sessions\"", reasonContains: "database")
        expectSafe("sqlite3 db \"DELETE FROM sessions WHERE id=1\"")
    }

    // MARK: - Git: редкие деструктивные подкоманды

    @Test("git: reflog/gc/branch --force/checkout --")
    func gitRareDestructive() {
        expectDestructive("git reflog expire --expire=now --all", reasonContains: "git")
        expectDestructive("git gc --prune=now", reasonContains: "git")
        expectDestructive("git branch --delete --force old", reasonContains: "git")
        expectDestructive("git checkout -- src/file.swift", reasonContains: "git")
        expectDestructive("git push --mirror origin", reasonContains: "git")
        expectSafe("git reflog")
        // Owner 2026-12-12 (git-shim): gc нет в списке разрешённых.
        expectDestructive("git gc --prune=1.week.ago", reasonContains: "git")
    }

    @Test("git: глобальные флаги со значениями пропускаются")
    func gitGlobalFlagsSkipped() {
        expectDestructive("git -C /repo reset --hard", reasonContains: "git")
        expectDestructive("git --git-dir=/x/.git reset --hard", reasonContains: "git")
        expectSafe("git -C /repo status")
    }

    // MARK: - Инфраструктура: редкие команды

    @Test("docker: volume prune")
    func dockerVolumePrune() {
        expectDestructive("docker volume prune -f", reasonContains: "docker")
    }

    @Test("aws: delete-db-instance / delete-table")
    func awsRareDeletes() {
        expectDestructive("aws rds delete-db-instance --db-instance-identifier prod", reasonContains: "aws")
        expectDestructive("aws dynamodb delete-table --table-name users", reasonContains: "aws")
    }

    @Test("gcloud delete")
    func gcloudDelete() {
        expectDestructive("gcloud compute instances delete prod", reasonContains: "kubernetes")
        expectSafe("gcloud compute instances list")
    }

    @Test("heroku apps:destroy")
    func herokuAppsDestroy() {
        expectDestructive("heroku apps:destroy --app myapp", reasonContains: "heroku")
    }

    @Test("firebase database:remove")
    func firebaseDatabaseRemove() {
        expectDestructive("firebase database:remove /users", reasonContains: "firebase")
    }

    // MARK: - Вложенные обёртки

    @Test("ssh: с флагами со значениями")
    func sshWithValueFlags() {
        expectDestructive("ssh -p 2222 prod 'rm -rf /srv/app'", reasonContains: "delet")
        expectDestructive("ssh -i ~/.ssh/key -o StrictHostKeyChecking=no prod 'git reset --hard'", reasonContains: "git")
        expectSafe("ssh -p 2222 prod 'git status'")
    }

    @Test("bundle exec rails db:drop")
    func bundleExecRails() {
        expectDestructive("bundle exec rails db:drop", reasonContains: "database")
        expectSafe("bundle exec rails db:migrate")
    }

    // MARK: - Перезапись файлов БД через редирект

    @Test("редирект на файл БД → деструктивно")
    func outputRedirectionToDatabaseFile() {
        expectDestructive("cat dump.sql > prod.db", reasonContains: "overwrites database")
        expectDestructive("mysqldump db > backup.sql", reasonContains: "overwrites database")
        expectDestructive("python migrate.py > data.sqlite3", reasonContains: "overwrites database")
        // Редирект на не-БД файл — не деструктивно по этому правилу.
        expectSafe("echo hi > README.md")
    }

    // MARK: - Безопасные крайности

    @Test("truncate -s и dd of= считаются перезаписью файла")
    func truncateDdDestructiveForms() {
        expectDestructive("truncate -s 100 file.txt", reasonContains: "overwrit")
        expectDestructive("dd if=/dev/zero of=file.bin bs=1m count=10", reasonContains: "overwrit")
        expectSafe("truncate file.txt")
        expectSafe("dd if=/dev/zero bs=1m count=10")
    }

    @Test("awk: pipe/redirect в программе запускает команду или пишет файл")
    func awkPipeIsDestructive() {
        expectDestructive(#"awk 'BEGIN { print "" | "rm -rf /" }'"#, reasonContains: "command")
        expectDestructive(#"awk 'BEGIN { print "x" > "prod.db" }'"#, reasonContains: "overwrit")
        expectSafe("awk '{ print $1 }' file.txt")
    }

    @Test("migrate без --force безопасен")
    func migrateWithoutForceSafe() {
        expectSafe("migrate")
        expectSafe("migrate up")
    }
}
