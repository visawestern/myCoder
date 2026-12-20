# Документы myCoder

Индекс корня `docs/` (книга улучшений, п. 9.4). В корне лежат только действующие
документы и машинные файлы, которые читают тесты и скрипты. Исторические планы,
отчёты и снимки — в [`archive/`](archive/README.md); их пункты не являются
открытой работой.

Канонические описания продукта вне `docs/`: [`README.md`](../README.md) и
[`TECHNICAL_SPECIFICATION.md`](../TECHNICAL_SPECIFICATION.md) в корне репозитория,
журнал изменений — [`CHANGELOG.md`](../CHANGELOG.md).

## Действующие документы

| Документ | О чём |
|---|---|
| [`CODING_STANDARDS.md`](CODING_STANDARDS.md) | Правила стандартов кода, которые проверяет `swift run mycoder-lint`, и политика ратчета |
| [`FEATURE_SPREADSHEET.csv`](FEATURE_SPREADSHEET.csv) | Канонический реестр user stories и статусов `PASS/PARTIAL/MISSING/FUTURE` |
| [`FEATURE_REGISTRY.md`](FEATURE_REGISTRY.md) | Реестр возможностей по функциям (с пометкой о снятых провайдерах от 19.12.2026) |
| [`activity-checklists/`](activity-checklists/) | Чеклисты по активностям приложения, на них ссылается ТЗ |
| [`audit/`](audit/) | Книга улучшений `myCoder-improvement-book.html` и материалы приёмки к ней |
| [`fixes/`](fixes/README.md) | Датированные планы и отчёты исправлений (аудиты, ревью, модулизация) |
| [`qa/`](qa/) | Чеклисты ручной проверки (дизайн, строки, MCP, локализация) |
| [`verification/`](verification/) | Доказательства прогонов по датам |
| [`screenshots/`](screenshots/) | Логотип и снимки, которые показывает README |

## Машинные файлы (не переносить: их читают тесты и скрипты)

| Файл | Кто пишет | Кто читает |
|---|---|---|
| [`project-facts.json`](project-facts.json) | `python3 scripts/gen_project_facts.py --write` | `ProjectFactsTests`, `gen_project_facts.py --check` (CI, задача `docs-facts`) |
| [`lint-ratchet-state.json`](lint-ratchet-state.json) | `python3 scripts/lint_ratchet.py --update` | `LintRatchetStateTests`, `lint_ratchet.py --check` (CI) |

## Исторические, но оставлены в корне из-за ссылок

| Документ | Почему здесь |
|---|---|
| [`FEATURE_TEST_REPORT.md`](FEATURE_TEST_REPORT.md) | Отчёт об ошибках раунда от 14.08.2026; на его коды E01–E08 ссылаются тесты и README |
| [`CONSOLIDATED_PROJECT_REPORT.md`](CONSOLIDATED_PROJECT_REPORT.md) | Сводка от 22.08.2026; на неё ссылается README. Числа в нём устарели — текущие в `project-facts.json` |
