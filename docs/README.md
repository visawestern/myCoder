# Документы myCoder

Индекс корня `docs/` (книга улучшений, п. 9.4). В корне лежат только действующие
документы и машинные файлы, которые читают тесты и скрипты. Исторические планы,
отчёты и снимки — в [`archive/`](archive/README.md); их пункты не являются
открытой работой.

Добавляйте ссылки на новые файлы корня в таблицы ниже. Команда
`python3 -B scripts/gen_project_facts.py --check` сверяет этот индекс с путями,
отслеживаемыми Git, без чтения файлов по ссылкам. Она не проверяет очистку
истории; для текущих снимков деревьев есть отдельная
[проверка артефактов](audit/repository-artifacts-2026-12-21.md).

Канонические описания продукта вне `docs/`: [`README.md`](../README.md) и
[`TECHNICAL_SPECIFICATION.md`](../TECHNICAL_SPECIFICATION.md) в корне репозитория,
журнал изменений — [`CHANGELOG.md`](../CHANGELOG.md).

## Действующие документы

| Документ | О чём |
|---|---|
| [Бизнес-план myCoder](mycoder-business-plan-2026.html) | Бюджет запуска и финансовая модель на шесть месяцев |
| [`CODING_STANDARDS.md`](CODING_STANDARDS.md) | Правила стандартов кода, которые проверяет `swift run mycoder-lint`, и политика ратчета |
| [`FEATURE_SPREADSHEET.csv`](FEATURE_SPREADSHEET.csv) | Канонический реестр user stories и статусов `PASS/PARTIAL/MISSING/FUTURE` |
| [`FEATURE_REGISTRY.md`](FEATURE_REGISTRY.md) | Реестр возможностей по функциям (с пометкой о снятых провайдерах от 19.12.2026) |
| [`activity-checklists/`](activity-checklists/) | Чеклисты по активностям приложения, на них ссылается ТЗ |
| [`audit/`](audit/) | [Предыдущая книга улучшений](audit/myCoder-improvement-book.html) и [новый цикл кодревью 23.12](audit/myCoder-next-improvement-book.html), материалы приёмки |
| [`fixes/`](fixes/README.md) | Датированные планы и отчёты исправлений (аудиты, ревью, модулизация) |
| [`qa/`](qa/) | Чеклисты ручной проверки (дизайн, строки, MCP, локализация) |
| [`verification/`](verification/) | Доказательства прогонов по датам |
| [`screenshots/`](screenshots/) | Логотип и снимки, которые показывает README |

## Машинные файлы (не переносить: их читают тесты и скрипты)

| Файл | Кто пишет | Кто читает |
|---|---|---|
| [`project-facts.json`](project-facts.json) | `python3 scripts/gen_project_facts.py --write` | `ProjectFactsTests`, `gen_project_facts.py --check` (локальный гейт `local-ci.sh`) |
| [`lint-ratchet-state.json`](lint-ratchet-state.json) | `python3 scripts/lint_ratchet.py --update` | `LintRatchetStateTests`, `lint_ratchet.py --check` (локальный гейт `local-ci.sh`) |
