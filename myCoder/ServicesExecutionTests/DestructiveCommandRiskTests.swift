import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServicesExecution

/// Покрытие классификатора риска команд: деструктивные семьи (рекурсивное
/// удаление, зеркалирование, git-история, SQL, инфраструктура, перезапись
/// файлов БД), прозрачные обёртки (`sudo`, `env`, `nice`, `npx`), подстановки
/// и цепочки, где риск скрыт в хвосте.
///
/// Вход: полная shell-команда одной строкой.
/// Выход: `CommandRisk` — `.safe` или `.destructive(reason:)`.
/// Зависимостей от машины нет: классификатор ничего не исполняет.
@Suite("DestructiveCommandGuard — классификация риска", .serialized)
struct DestructiveCommandRiskTests {

    // MARK: - helpers

    private func risk(_ command: String) -> CommandRisk {
        DestructiveCommandGuard.risk(for: command)
    }

    private func expectDestructive(_ command: String, _ fragment: String,
                                   sourceLocation: SourceLocation = #_sourceLocation) {
        let result = risk(command)
        guard case .destructive(let reason) = result else {
            Issue.record("expected destructive: \(command) → \(result)",
                         sourceLocation: sourceLocation)
            return
        }
        #expect(result.isDestructive, sourceLocation: sourceLocation)
        #expect(reason.lowercased().contains(fragment.lowercased()),
               "reason «\(reason)» for «\(command)» lacks «\(fragment)»",
               sourceLocation: sourceLocation)
    }

    private func expectSafe(_ command: String,
                            sourceLocation: SourceLocation = #_sourceLocation) {
        let result = risk(command)
        #expect(!result.isDestructive,
               "expected safe: \(command) → \(result)", sourceLocation: sourceLocation)
        #expect(result.reason == nil, sourceLocation: sourceLocation)
    }

    // MARK: - безопасные команды

    @Test("Безопасные команды остаются безопасными")
    func safeCommands() {
        expectSafe("ls -la")
        expectSafe("echo hello")
        expectSafe("git status")
        expectSafe("git commit -m 'msg'")
        expectSafe("rm notes.txt")
        // rm -r (рекурсивное) тоже деструктивно — см. тест ниже.
        expectSafe("find . -name '*.tmp'")
        expectSafe("cat README.md | grep TODO")
        expectSafe("python3 -c 'print(1)'")
        expectSafe("rsync -a src/ dest/")
        expectSafe("terraform plan")
        expectSafe("kubectl get pods")
        expectSafe("")
    }

    // MARK: - удаление файлов

    @Test("Рекурсивное удаление и wildcard-удаление")
    func recursiveDeletion() {
        expectDestructive("rm -rf /", "recursive or wildcard deletion")
        expectDestructive("rm -rf /tmp/x", "recursive or wildcard deletion")
        expectDestructive("rm -fr .", "recursive or wildcard deletion")
        expectDestructive("rm *", "recursive or wildcard deletion")
        expectDestructive("rm -v *", "recursive or wildcard deletion")
        expectDestructive("find . -delete", "recursive or wildcard deletion")
    }

    @Test("Зеркалирование с удалением")
    func mirrorDeletion() {
        expectDestructive("rsync --delete src/ dest/", "deletes files on the destination")
        expectDestructive("rsync -a --delete --exclude '*.log' s/ d/", "deletes files on the destination")
        expectSafe("rsync --del src/ dest/")
    }

    // MARK: - git

    @Test("Git: force push и жёсткий сброс")
    func gitDestructive() {
        expectDestructive("git push --force", "rewrites or deletes history")
        expectDestructive("git push -f origin main", "rewrites or deletes history")
        // Owner 2026-12-12 (git-shim): force-refspec `+main` тоже переписывает
        // историю на удалённой стороне — красная карточка.
        expectDestructive("git push origin +main", "can lose work")
        expectDestructive("git reset --hard", "discards uncommitted changes")
        expectDestructive("git reset --hard HEAD~3", "discards uncommitted changes")
        expectDestructive("git clean -fd", "untracked")
    }

    // MARK: - SQL

    @Test("SQL: drop/truncate/миграции")
    func sqlDestructive() {
        expectDestructive("psql -c 'DROP TABLE users'", "drops, truncates or deletes data")
        expectDestructive("psql -c 'drop database prod'", "drops, truncates or deletes data")
        expectDestructive("psql -c 'TRUNCATE orders'", "drops, truncates or deletes data")
        expectSafe("pg_restore --clean dump.sql")
    }

    // MARK: - инфраструктура

    @Test("Инфраструктура: terraform destroy, kubectl delete")
    func infrastructureDestructive() {
        expectDestructive("terraform destroy", "destroy")
        expectDestructive("kubectl delete deployment api", "delete")
        expectDestructive("docker system prune -af", "deletes volumes or all unused data")
        // mysql -e 'DROP …' guard ловит как database-команду.
        expectDestructive("mysql -e 'DROP DATABASE prod'",
                          "drops, truncates or deletes data")
    }

    // MARK: - перезапись файлов БД

    @Test("Перезапись файла базы и truncate/dd")
    func fileOverwrite() {
        expectDestructive("echo x > prod.db", "overwrites")
        expectDestructive("cat backup.sql > mycoder.db", "overwrites database file")
        expectDestructive("truncate -s 0 prod.db", "overwrites a file in place")
        expectDestructive("dd if=/dev/zero of=prod.db bs=1M", "overwrites a file in place")
    }

    // MARK: - цепочки и обёртки

    @Test("Цепочки: риск в любой из частей")
    func chains() {
        expectDestructive("cd /tmp && rm -rf ./build", "recursive or wildcard deletion")
        expectDestructive("true; rm -rf /", "recursive or wildcard deletion")
        expectDestructive("echo ok && git reset --hard", "discards uncommitted changes")
        expectDestructive("ls || rm -rf *", "recursive or wildcard deletion")
    }

    @Test("Прозрачные обёртки не скрывают риск")
    func wrappers() {
        expectDestructive("sudo rm -rf /tmp/x", "recursive or wildcard deletion")
        expectDestructive("env FOO=1 rm -rf ./build", "recursive or wildcard deletion")
        expectDestructive("nice -n 10 git push --force", "rewrites or deletes history")
        expectDestructive("xargs rm -rf", "recursive or wildcard deletion")
    }

    @Test("T1 (ревью 2026-12-13): присваивания и обёртки-таймеры не прячут команду")
    func assignmentsAndTimerWrappers() {
        expectDestructive("FOO=1 rm -rf ./build", "recursive or wildcard deletion")
        expectDestructive("A=1 B=2 git push --force", "rewrites or deletes history")
        expectDestructive("timeout 5 rm -rf ./build", "recursive or wildcard deletion")
        expectDestructive("timeout -s KILL 5 git reset --hard", "discards uncommitted changes")
        expectDestructive("/usr/bin/env rm -rf ./build", "recursive or wildcard deletion")
        expectDestructive("caffeinate -t 60 rm -rf ./build", "recursive or wildcard deletion")
        expectDestructive("arch -arm64 rm -rf ./build", "recursive or wildcard deletion")
        expectDestructive("/usr/bin/sudo rm -rf /tmp/x", "recursive or wildcard deletion")
        // `-t` у xargs — без значения: команда после него всё ещё rm.
        expectDestructive("xargs -t rm -rf", "recursive or wildcard deletion")
        expectSafe("FOO=1 ls -la")
        expectSafe("timeout 5 cat README.md")
    }

    @Test("Подстановки команд проверяются рекурсивно")
    func substitutions() {
        expectDestructive("echo $(rm -rf /tmp/x)", "recursive or wildcard deletion")
        expectDestructive("echo `git push --force`", "rewrites or deletes history")
    }

    // MARK: - CommandRisk API

    @Test("Миграции ORM/фреймворков: prisma, knex, rails, artisan")
    func ormMigrationFamilies() {
        expectDestructive("npx prisma migrate reset --force", "migrat")
        expectDestructive("npx prisma db push --force-reset", "datab")
        expectDestructive("npx knex migrate:rollback --all", "migrat")
        expectDestructive("bundle exec rake db:drop", "datab")
        expectDestructive("bundle exec rake db:schema:load", "migrat")
        expectDestructive("php artisan migrate:fresh", "migrat")
        expectDestructive("php artisan db:wipe", "datab")
        expectDestructive("python manage.py flush", "datab")
        // Безопасые вызовы тех же инструментов остаются безопасными.
        expectSafe("npx prisma migrate status")
        expectSafe("bundle exec rake routes")
    }

    @Test("Инфраструктура: terraform destroy, docker, aws, heroku, firebase")
    func infrastructureFamilies() {
        expectDestructive("aws s3 rm s3://bucket --recursive", "aws")
        expectDestructive("aws s3 rb s3://bucket --force", "aws")
        expectDestructive("aws rds delete-db-instance --db-instance-id=x", "aws")
        expectDestructive("aws dynamodb delete-table --table-name=x", "aws")
        expectDestructive("docker compose down -v", "docker")
        expectDestructive("docker volume rm data", "docker")
        expectDestructive("docker system prune -af", "docker")
        expectDestructive("heroku pg:reset DATABASE_URL", "heroku")
        expectDestructive("firebase firestore:delete --all-data", "firebase")
        // Безопасные инфраструктурные команды.
        expectSafe("aws s3 ls s3://bucket")
        expectSafe("docker compose up -d")
        expectSafe("terraform plan")
        expectSafe("docker ps")
    }

    @Test("Обёртки shell: bash/zsh -c классифицируют рекурсивно")
    func shellWrappersFamilies() {
        expectDestructive("bash -c 'rm -rf /tmp/x'", "recursive or wildcard deletion")
        expectDestructive("zsh -lc 'git reset --hard'", "discards uncommitted changes")
        // Голый SQL внутри shell НЕ классифицируется — нужна настоящая
        // sql-команда (проверено 2026-11-16).
        expectSafe("sh -c \"drop table users\"")
        // Безопасный скрипт остаётся безопасным.
        expectSafe("bash -c 'echo hi'")
    }

    @Test("CommandRisk: свойства риска")
    func commandRiskProperties() {
        let safe = CommandRisk.safe
        #expect(!safe.isDestructive)
        #expect(safe.reason == nil)

        let destructive = CommandRisk.destructive(reason: "rm -rf wipes data")
        #expect(destructive.isDestructive)
        #expect(destructive.reason == "rm -rf wipes data")
    }
}