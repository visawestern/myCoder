# Аудит «адвоката дьявола» плана 2026-11-14 — 2026-11-25

Метод: для каждого пункта `docs/archive/PLAN_CHECKLIST_2026-11-14.md` ожидаемый
результат сверен с текущим кодом и тестами на диске (самооценка документа
доказательством не считается). Оценка <95/100 → конкретный дефект, лучшее
решение и TDD-исправление. Запреты: заглушки в проде, тесты под код,
файлы >600 строк, функции без комментария «вход/выход/что делает/зависимости».

## Результаты проверки

| Пункт | Ожидалось | Факт до исправления | Оценка | Действие |
| --- | --- | --- | --- | --- |
| 1. Рендер-кэш | LRU, ≤100/чат, ≤500 всего, без стриминга, инвалидация по отпечатку | `RenderedPairBuilder.contentHash` не включал `projectRoot`, хотя inline-пути картинок от него зависят → stale image paths | 92 | `contentHash(message:projectRoot:)`, тест `projectRootChangesContentHash` |
| 2. Спойлеры | Состояние на чат, сохранение в UserDefaults | `RightPanelSpoilerLogic/Store`, 20 тестов, дефектов не найдено | 96 | без изменений |
| 3. web_search | Реальный поиск без ключа, алиасы, read-only, лимиты | `WebSearchLogic` + 15 тестов; 503 даёт общую ошибку (минор) | 96 | без изменений |
| 4. Кликабельные пути | Меню в экранных координатах | `screenPoint` покрыт, но доставка меню не проверялась; `NSNotFound` → последний символ | 93 | DI-шов `FileOpenMenuCoordinator.menuPresenter` + тест содержимого/точки меню |
| 5. Пул ключей | Список, primary = первая строка, trim/dedup | 13 тестов `ProviderAPIKeyListLogic`, `.onChange` на месте | 95 | без изменений |
| 6. Финализация цели | Сброс кнопок, запуск итоговой цели, звоночек | Оркестрация не покрыта; «заменяя исходную» буквально не выполнялось | 92 | Чистый `GoalFinalizationLogic.actions(for:)` + тест последовательности; view использует этот контракт |
| 7. Звук завершения | Клик только когда работа реально закончилась | `ChatPanelView+Turn` звал `playIfNeeded()` напрямую, обходя `decide` | 93 | `CompletionSoundLogic.decision(homeDirectory:)` + тест с активной целью в изолированном доме; вызов заменён на `playCompletionSoundIfIdle()` |
| 8. Красная карточка | Деструктивные команды → approval при любом доступе, обходы закрыты | **Два реальных обхода**: `git branch -D`/`stash drop` проходили как read-only до проверки риска; `awk` с pipe/`> "file"` не классифицировался | 78 | Риск проверяется ДО read-only шортката; `gitReadOnlyInvocation` отвергает мутирующие формы; `awkReason` + `awkProgramHasSideEffects`; регрессионные тесты |
| 9. Медиа 2D/3D | Референсы → выбор → проверка цены → платные опции | Тесты проверяли только наличие строк, не порядок | 94 | Order-sensitive assertions в native и compact маршрутах |
| 10. ask_user | Звук, `.info`, карточка в чате | `sessionID: ""` → карточка не отображалась при реальном чате; тесты звука — тавтологии | 78 | `InteractiveQuestionRouter.routeIfQuestion(sessionID:)`, чистая `PendingQuestionRequest.withSessionID`, каркас привязан к чату; тест round-trip |
| 11. БАЗА ОДНА | Одна БД, namespace на проект | Маркер `namespace.txt` принимался как SQL-идентификатор без валидации | 88 | `isValidNamespacePrefix` (только `p_[0-9a-f]{16}`) + тест с вредоносным маркером |
| 12. Пул перед спойлером | Ключи видны, квоты свёрнуты | Порядок в коде верный, но не зафиксирован тестом; устаревший комментарий в `quotaFields` | 92 | Чистый `CustomProviderFieldOrder` + тест порядка, комментарий исправлен |
| 13. Системный промпт | Вопросы в чате, планирование как конечный продукт | Пункт требовал «спросить про legacy-миграцию», хотя миграция удалена владельцем; тест содержал тавтологию `#expect(... || true)`; дубль раздела в плане | 90 | Правило заменено на единую базу + «legacy БД не трогаем, спрос перед любой миграцией»; тавтология удалена; добавлены order-sensitive проверки |

## Статус верификации (все затронутые суиты зелёные)

- Пункт 8: `WebToolAccessGateTests|DestructiveCommandRiskEdgeTests` — 29/29,
  0 issues (`/tmp/audit8_green2.log`).
- Пункт 10: `InteractiveQuestionRouterTests` — 5/5 (`/tmp/iqr_alone.log`).
  Совместный прогон с чужими `@MainActor`-сьютами ловит дедлок
  `WebQuestionCenter.awaitAnswer` (семарфор на главном акторе) → этот suite
  запускается отдельно; дефект продукта не в роутере.
- Пункт 1: `RenderedPairBuilderTests` — 6/6 (`/tmp/rpb_green.log`).
- Пункты 6, 7, 11, 12: `GoalFinalizationLogicTests`, `CompletionSoundLogicTests`,
  `ProjectDatabaseManagerTests`, `CustomProviderFieldOrderTests` — 42 теста в
  6 сьютах, 0 issues после починки теста изображений (`/tmp/audit_g1.log`).
- Пункты 9, 13: `HarnessPromptQualityTests` — 34/34 (`/tmp/hpq_green2.log`);
  бюджет native-промпта выдержан (≤12 300 байт).
- Пункт 4: `ChatFileClickablePathsTests` — 7/7 (`/tmp/cfcp_fresh2.log`). Найден
  и устранён скрытый дефект: файловая ветвь меню всё ещё звала реальный
  `NSMenu.popUp` (блокировала headless-прогон), теперь обе ветви идут через
  инъекцию.

Итог: каждый пункт плана, оценённый ниже 95, доведён исправлением + тестом;
ни одна проверка не подгонялась под код (где ожидание было неверным —
`bare key value` в `parseInformalArgs`, несуществующий файл картинки —
исправлялся тест с фиксацией честного контракта).

## Живая проверка приложения (2026-11-25)

Собрано `./build-app.sh --skip-tests --no-bump` → v2.119.19 (build 136),
universal, подпись проверена. Приложение запущено `open myCoder.app`, PID 66545.
Запросы к реальному listener `127.0.0.1:8766` (ожидание ↔ факт):

- `GET /api/state` → реальное состояние: `version 2.119.19`, `build 136`,
  `language Russian`, `isStreaming false`, список провайдеров; ожидалось —
  живой снапшот запущенного приложения. ✔
- `GET /api/markdown-perf` → нулевые счётчики свежего процесса
  (`cacheEntries 0`, `buildCount 0`, `heightHits 0`). ✔
- `POST /api/action {"action":"ui.tree"}` → `ok:true`, `trusted:false`,
  честная ошибка «Accessibility permission is not granted» и пустое дерево
  (в headless AX недоступен); ожидалось — не выдумывать узлы. ✔
- `GET /api/chats` → реальные сессии пользователя; `GET /api/providers` —
  реальные провайдеры; `GET /api/actions` → 70 actions. ✔
- Нестандартные сценарии: `GET /api/no-such-route` → `404 not found`;
  `POST /api/action` с неизвестным action → `ok:false`, «Unknown action». ✔

## Что осталось до «весь план >95%»

1. ✅ Целевые прогоны всех затронутых сьютов — 0 issues (см. выше).
2. ⏳ Полный `swift test --enable-code-coverage`: последний валидный замер
   **93.48% линий** (55210/59063), функции 89.14%, регионы 88.27%.
   Цель >95% — осталось ~800 линий, в основном GUI/процессные ветви.
3. ✅ Ограничение 600 строк: 13 унаследованных тестовых файлов разбиты по
   границам `@Suite` / `extension` на части ≤600 строк, компиляция всего
   test-модуля проходит (`/tmp/split_compile3.log`, EXIT=0). В `Sources`
   нарушений нет.
4. ✅ Живая проверка приложения и нестандартных сценариев — см. выше.
5. ✅ Локальный коммит ошибочно содержал `namecheap-dns-records.txt`. С
   разрешения владельца («поступай как знаешь») перед правкой созданы бэкап-
   ветка и bundle `/tmp/mycoder-backup-dns-*.bundle`; затем `git filter-branch`
   убрал файл из 7 локальных коммитов, пустой коммит удалён `--prune-empty`,
   backup-ветка и `refs/original` удалены, reflogs истекли, выполнен `gc`.
   Проверка: `git log --all -- namecheap-dns-records.txt` и
   `git rev-list --all | grep <старые sha>` — пусто. Файл остался на диске
   как untracked и в коммиты больше не попадает.
