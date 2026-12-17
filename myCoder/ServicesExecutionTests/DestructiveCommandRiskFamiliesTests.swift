import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServicesExecution

/// Покрытие семейств `DestructiveCommandGuard+Risk.swift`, которые не задевали
/// три существующие suite'ы (`DestructiveCommandRiskTests`,
/// `DestructiveCommandRiskEdgeTests`, `DestructiveCommandGuardTests`):
/// shred/truncate/dd, ORM-миграторы (supabase/flyway/liquibase/sequelize/helm),
/// eval, bundle exec, безопасные ветки git, импорт SQL-дампов, artisan/manage.py,
/// prisma/knex/rails, docker/aws/heroku/firebase, ssh и shell-обёртки, а также
/// прозрачные префиксы сканера (sudo/env/nice/xargs/npx) и подстановки.
///
/// Каждый случай проверяется с обеих сторон: деструктивно (с фрагментом
/// причины) и безопасно — иначе классификатор может «заблокировать всё».
@Suite("Destructive command risk — семейства и безопасные ветки")
struct DestructiveCommandRiskFamiliesTests {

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
        #expect(result.reason != nil, sourceLocation: sourceLocation)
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

    // MARK: - CommandRisk properties

    @Test("CommandRisk: свойства safe и destructive")
    func commandRiskProperties() {
        let safe = CommandRisk.safe
        #expect(!safe.isDestructive)
        #expect(safe.reason == nil)
        let bad = CommandRisk.destructive(reason: "потому что")
        #expect(bad.isDestructive)
        #expect(bad.reason == "потому что")
        #expect(safe != bad)
    }

    // MARK: - shred / truncate / dd

    @Test("shred, truncate -s и dd of= — перезапись/удаление без бэкапа")
    func overwriteFamily() {
        expectDestructive("shred secret.txt", "recursive or wildcard")
        expectDestructive("truncate -s 0 prod.db", "overwrites a file in place")
        expectDestructive("dd if=/dev/zero of=/dev/disk0", "overwrites a file in place")
        expectSafe("truncate access.log")
        expectSafe("dd --version")
    }

    // MARK: - rm / find / rsync

    @Test("rm и find: деструктивные формы и безопасные")
    func fileDeletionFamily() {
        expectDestructive("rm -rf build", "recursive or wildcard")
        expectDestructive("rm *", "recursive or wildcard")
        expectDestructive("rm --recursive .cache", "recursive or wildcard")
        expectDestructive("rm -Rf node_modules", "recursive or wildcard")
        expectDestructive("rm -Ir huge", "recursive or wildcard")
        expectDestructive("find . -name '*.log' -delete", "recursive or wildcard")
        expectDestructive("find . -exec rm {} +", "recursive or wildcard")
        expectDestructive("find . -execdir shred {} ;", "recursive or wildcard")
        expectSafe("rm notes.txt")
        expectSafe("rm -f build/output.o")
        expectSafe("find . -name '*.swift'")
        expectSafe("find . -exec ls {} +")
        expectSafe("rsync -a src/ dest/")
        expectDestructive("rsync -a --delete src/ dest/", "deletes files on the destination")
        expectDestructive("rsync --remove-source-files src/ dest/", "deletes files on the destination")
    }

    // MARK: - git: destructive subcommands and their safe twins

    @Test("git: сброс/чистка/ветки/stash/history и безопасные близнецы")
    func gitFamily() {
        expectDestructive("git reset --hard HEAD~1", "discards uncommitted")
        expectDestructive("git clean -f", "deletes untracked")
        expectDestructive("git clean -fd", "deletes untracked")
        expectDestructive("git branch -D feature", "deletes a branch")
        expectDestructive("git branch --delete --force feature", "deletes a branch")
        expectDestructive("git stash drop", "stashed changes")
        expectDestructive("git stash clear", "stashed changes")
        expectDestructive("git checkout .", "discards uncommitted")
        expectDestructive("git checkout -- src/", "discards uncommitted")
        expectDestructive("git checkout main", "discards uncommitted")
        expectDestructive("git checkout -b feature", "discards uncommitted")
        expectDestructive("git switch main", "discards uncommitted")
        expectDestructive("git restore .", "discards uncommitted")
        expectDestructive("git filter-branch --tree-filter 'rm -f x' HEAD", "history")
        expectDestructive("git reflog expire --expire=now --all", "history")
        expectDestructive("git gc --prune=now", "history")
        expectDestructive("git push --mirror", "history")
        expectDestructive("git push --force-with-lease", "history")
        expectDestructive("git push origin --delete feature", "history")
        // Глобальный флаг со значением не должен прятать подкоманду.
        expectDestructive("git -C /repo push --force", "history")
        // Только глобальные флаги — подкоманды нет, классификатор честно молчит.
        expectSafe("git --version")
        expectSafe("git status")
        expectSafe("git push origin main")
        expectSafe("git reset --soft HEAD~1")
        // Owner 2026-12-12 (git-shim): всё, что не в списке разрешённого, —
        // красная карточка, даже «мягкие» формы.
        expectDestructive("git clean -n", "can lose work")
        expectDestructive("git branch -d feature", "can lose work")
        expectDestructive("git stash push -m wip", "can lose work")
        expectDestructive("git gc", "can lose work")
        expectSafe("git reflog")
        expectSafe("git -C /repo status")
    }

    // MARK: - SQL clients

    @Test("SQL: delete/update без WHERE и импорт дампа")
    func sqlFamily() {
        expectDestructive("psql -c 'delete from users'", "drops, truncates or deletes")
        expectDestructive("mysql -e 'delete from orders'", "drops, truncates or deletes")
        expectDestructive("psql -c \"update users set active = true\"", "drops, truncates or deletes")
        expectDestructive("redis-cli flushall", "drops, truncates or deletes")
        expectDestructive("redis-cli FLUSHDB", "drops, truncates or deletes")
        expectDestructive("psql db < backup.sql", "importing a sql dump")
        expectDestructive("psql db < nightly.dump", "importing a sql dump")
        expectSafe("psql -c 'select 1'")
        expectSafe("psql -c 'delete from users where id = 1'")
        expectSafe("psql -c \"update users set active = true where id = 1\"")
    }

    // MARK: - Interpreters and ORM migrators

    @Test("artisan, manage.py, prisma, knex, rails/rake")
    func ormFamily() {
        expectDestructive("php artisan migrate --force", "migration resets")
        expectDestructive("php artisan db:wipe", "drops, truncates or deletes")
        expectDestructive("python manage.py flush", "drops, truncates or deletes")
        expectDestructive("prisma migrate reset", "migration resets")
        expectDestructive("prisma db push --force-reset", "drops, truncates or deletes")
        expectDestructive("knex migrate:rollback --all", "migration resets")
        expectDestructive("rails db:drop", "drops, truncates or deletes")
        expectDestructive("rake db:reset", "drops, truncates or deletes")
        expectDestructive("rails db:wipe", "drops, truncates or deletes")
        expectDestructive("rails db:schema:load", "migration resets")
        expectDestructive("rake db:migrate:reset", "migration resets")
        expectSafe("php -v")
        expectSafe("php artisan migrate")
        expectSafe("python -c 'print(1)'")
        expectSafe("python manage.py runserver")
        expectSafe("prisma migrate deploy")
        expectSafe("prisma db push")
        expectSafe("knex migrate:latest")
        expectSafe("knex migrate:rollback")
        expectSafe("rails db:migrate")
        expectSafe("rake routes")
    }

    @Test("supabase, flyway, liquibase, sequelize, migrate, helm")
    func migratorFamily() {
        expectDestructive("migrate --force", "migration resets")
        expectDestructive("supabase db reset", "migration resets")
        expectDestructive("flyway clean", "migration resets")
        expectDestructive("liquibase drop-all", "drops, truncates or deletes")
        expectDestructive("sequelize db:drop", "drops, truncates or deletes")
        expectDestructive("helm uninstall prod", "kubernetes")
        expectDestructive("helm delete prod", "kubernetes")
        expectSafe("migrate")
        expectSafe("supabase db pull")
        expectSafe("flyway migrate")
        expectSafe("liquibase update")
        expectSafe("sequelize db:migrate")
        expectSafe("helm install prod ./chart")
        expectSafe("helm list")
        expectSafe("kubectl get pods")
    }

    @Test("eval и bundle exec раскрывают внутреннюю команду")
    func evalAndBundleFamily() {
        expectDestructive("eval 'rm -rf /tmp/x'", "recursive or wildcard")
        expectDestructive("bundle exec rails db:drop", "drops, truncates or deletes")
        expectSafe("eval 'echo hello'")
        expectSafe("bundle exec rspec")
        expectSafe("bundle install")
    }

    // MARK: - Infrastructure and cloud CLIs

    @Test("terraform, docker, aws, heroku, firebase")
    func infraFamily() {
        expectDestructive("terraform destroy", "managed infrastructure")
        expectDestructive("terraform apply -destroy", "managed infrastructure")
        expectDestructive("docker system prune -af", "docker")
        expectDestructive("docker volume rm data", "docker")
        expectDestructive("docker volume prune", "docker")
        expectDestructive("docker compose down -v", "docker")
        expectDestructive("aws s3 rm s3://bucket --recursive", "aws")
        expectDestructive("aws s3 rm 's3://bucket/*'", "aws")
        expectDestructive("aws s3 rb s3://bucket --force", "aws")
        expectDestructive("aws rds delete-db-instance --db-instance-id x", "aws")
        expectDestructive("aws dynamodb delete-table --table-name t", "aws")
        expectDestructive("heroku pg:reset", "heroku")
        expectDestructive("heroku apps:destroy", "heroku")
        expectDestructive("firebase firestore:delete --all-collections", "firebase")
        expectDestructive("firebase database:remove", "firebase")
        expectSafe("terraform plan")
        expectSafe("terraform apply")
        expectSafe("docker compose down")
        expectSafe("docker ps")
        expectSafe("docker volume ls")
        expectSafe("aws s3 ls")
        expectSafe("aws s3 rm s3://bucket/key")
        expectSafe("heroku logs --tail")
        expectSafe("heroku pg:info")
        expectSafe("firebase deploy")
        expectSafe("firebase projects:list")
    }

    // MARK: - Remote execution and shell wrappers

    @Test("ssh: безопасная удалённая команда против деструктивной")
    func sshFamily() {
        expectDestructive("ssh prod 'rm -rf /srv/app'", "recursive or wildcard")
        expectDestructive("ssh -p 2222 prod 'git reset --hard'", "discards uncommitted")
        expectSafe("ssh prod ls -la")
        expectSafe("ssh prod")
        expectSafe("ssh -i ~/.key prod echo ok")
    }

    @Test("bash/zsh -c классифицируют скрипт; без -c — честный nil")
    func shellWrapperFamily() {
        expectDestructive("bash -c 'rm -rf /tmp/x'", "recursive or wildcard")
        expectDestructive("sh -c 'psql -c \"drop table t\"'", "drops, truncates or deletes")
        // Флаг без 'c' не делает строку командой — классификатор честно молчит.
        expectSafe("bash -e 'rm -rf /tmp/x'")
        expectSafe("zsh script.sh")
    }

    // MARK: - Scanner wrappers, chains and substitutions

    @Test("Прозрачные префиксы не скрывают риск внутри")
    func scannerWrappers() {
        expectDestructive("sudo rm -rf /var/log/old", "recursive or wildcard")
        expectDestructive("doas rm -rf /", "recursive or wildcard")
        expectDestructive("env FOO=1 rm -rf /tmp/x", "recursive or wildcard")
        expectDestructive("nice -n 10 rm -rf build", "recursive or wildcard")
        expectDestructive("xargs -0 rm -rf", "recursive or wildcard")
        expectDestructive("npx prisma migrate reset", "migration resets")
        expectDestructive("time rm -rf build", "recursive or wildcard")
    }

    @Test("Цепочки и подстановки проверяются рекурсивно")
    func chainsAndSubstitutions() {
        expectDestructive("echo ok && rm -rf /", "recursive or wildcard")
        expectDestructive("echo $(rm -rf /tmp/x)", "recursive or wildcard")
        expectSafe("echo ok && ls -la")
        expectSafe("echo $(date)")
    }

    @Test("Редирект в файл базы — деструктивно, в обычный файл — нет")
    func outputRedirectionFamily() {
        expectDestructive("echo x > prod.db", "overwrites database file")
        expectDestructive("cat backup > data.sqlite3", "overwrites database file")
        expectSafe("echo hello > notes.txt")
        expectSafe("echo hello > /tmp/out.log")
    }

    // MARK: - Пустые/усечённые команды: nil-ветки без падения

    @Test("Команды без подкоманды или аргументов остаются безопасными")
    func truncatedCommandsAreSafe() {
        expectSafe("sudo")              // только обёртка — команды нет
        expectSafe("helm")              // verb(args) == nil → ?? ""
        expectSafe("kubectl")           // verb(args) == nil
        expectDestructive("git stash", "can lose work") // owner git-shim 2026-12-12
        expectSafe("bash -c")           // -c без скрипта
        expectSafe("ssh -4 prod ls")    // флаг без значения перед хостом
        expectSafe("ssh -v")            // только флаги — хоста/команды нет
        expectSafe("")                  // пустая строка
        expectSafe("   ")               // только пробелы
    }
}