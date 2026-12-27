# C01-07 · фактическая инвентаризация происхождения и проверок 61 карточки

Проверка 27.12.2026 UTC, каталог в `visawestern/myCoder` @ `659f86e64fd262d153192d780a8299a0e5732eb5`, ресурс
`myCoder/Sources/Storage/Resources/Catalog/agent_resource_catalog.json`, Git blob
`42cd4e7497b54be9bfd2db671930ffa3611d652b`. Только чтение и сравнение метаданных; никаких установок, запусков сторонних навыков, вызовов MCP, провайдеров или обращения к пользовательским данным.

## Как понимать доказательства

- 52 исходные активные карточки (все локальная декларация `1.0.0`), 52 привязанные редакторские справки и 9 самостоятельных ручных редакций: **61 отображаемая карточка**. 26 MCP-записей не входят в этот счёт. Историческая ручная редакция `verification-before-completion@mycoder-manual-2026-12-25` — отдельная запись сравнения, не 62-я карточка текущего списка.
- В каждой строке активного каталога указан исходный локальный `id`, версия, дословная метка `sourceRepo` и SHA-1 Git-объекта фактически поставляемого Markdown. Для `embeddedMarkdown` это вычисленный SHA-1 от UTF-8 с заголовком `blob <размер>\0`; он идентифицирует данные, а не означает, что отдельный объект записан в Git. Для шести `bundlePath` это SHA-1 отдельного файла. Ни одно имя репозитория, лицензия, Git-коммиттер, дата коммита или соответствие заголовка не доказывает авторство конкретной редакции исходного навыка.
- У всех 52 привязанных справок указан **автор редакторской справки** OpenAI Codex, редакция 1.0, дата 27.12.2026, источник `myCoder · agent_resource_catalog.json · skillGuides`. Проверка `SkillCatalogEnrichmentTests.bundledGuideCoverage` подтверждает поля и точную связь ID/версии/источника, не содержание исходного навыка или выполнение/совместимость. Во всех строках ниже исходный автор и дата исходной редакции неизвестны независимо от этой справки.
- Есть три буквальные декларации стека: `node>=18` для `mcp-builder` и `remotion-video`, а также параметры примера myCoder у ручной Swift 1.1; это **не** подтверждённые диапазоны. Есть три наблюдения отдельных локальных фикстур (две WebKit и одна SwiftUI), не матрица совместимости. Ни у одной из 61 карточек здесь нет независимой датированной полной проверки диапазона стека. Требования пользователя о фактической проверке не ослаблены; C01-07 остаётся открытым.
- Для 24 активных карточек есть три метки формы `owner/repo`; прочитаны текущие официальные первичные GitHub-заголовки на точных commit SHA. В 22 карточках совпадает имя, две имеют лишь явно отмеченную аналогию другого имени. SHA каждого соответствующего официального файла сравнивался с фактически поставляемым Markdown: **24/24 различаются**. Это сопоставление публичного текущего справочного источника, не доказанный источник локальной редакции и не проверка её поведения. Даты ниже — даты снимка репозитория в GitHub, не даты изменения/теста отдельных навыков.

| Официальный репозиторий | Точный снимок | Дата снимка (UTC) |
|---|---|---|
| anthropics/skills | [719bc4d770751e89b8937629f83a2f87bcdef070](https://github.com/anthropics/skills/commit/719bc4d770751e89b8937629f83a2f87bcdef070) | 2026-12-22T19:49:57Z |
| obra/superpowers | [522986dabe61efd8bee711a6ffe30df679cf6195](https://github.com/obra/superpowers/commit/522986dabe61efd8bee711a6ffe30df679cf6195) | 2026-12-12T00:00:15Z |
| remotion-dev/remotion | [0af97f6829df0c7291a9381e55fc94fee4737ad1](https://github.com/remotion-dev/remotion/commit/0af97f6829df0c7291a9381e55fc94fee4737ad1) | 2026-12-27T09:36:52Z |

У 11 заголовков Anthropic обнаружены `name`/`description` и в десяти — ссылка на условия лицензии; автор, отдельная версия/дата и диапазон среды в прочитанных заголовках не утверждаются. У проверенных Superpowers заголовки содержат только `name`/`description`, не автора, версию, дату или диапазон. У актуального Remotion название `remotion-best-practices` и собственная версия `4.0.551` — не версия поставляемой `remotion-video@1.0.0`.

## Активные карточки · 52

### mimo-macos (6)

Метка источника локальная, не URL и не доказанное публичное происхождение. Автор/дата исходника неизвестны.

| ID@версия | Фактический локальный источник / SHA-1 Markdown | Официальная внешняя ссылка только для сверки | Декларация стека / подтверждение |
|---|---|---|---|
| `lazyweb@1.0.0` | `skill-lazyweb.md` · `088c77a00ecede2044e0b2cf89aedcae19059813` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `canvas@1.0.0` | `skill-canvas.md` · `952a71db9b083c40f6b37edf5a502fbd5cc2ddae` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `create-skill@1.0.0` | `skill-create-skill.md` · `5b96100a218660f61eb24fe13607ab5f54f67e94` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `create-hook@1.0.0` | `skill-create-hook.md` · `f519075a719807cd8922eb5d52b3fb5d97f2967d` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `review-bugbot@1.0.0` | `skill-review-bugbot.md` · `2795586594c551c89c8349e22ced362ee7738a40` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `systematic-debugging@1.0.0` | `skill-systematic-debugging.md` · `7a751fa946b7fd801feb504cb1af6b5b62adcf43` | Локально **несовпадение содержимого**: frontmatter `name: test-driven-development` и заголовок `Test-Driven Development (TDD)`. См. ниже. | Диапазон не указан; совместимость не подтверждена |

### anthropics/skills (11)


| ID@версия | Фактический локальный источник / SHA-1 Markdown | Официальная внешняя ссылка только для сверки | Декларация стека / подтверждение |
|---|---|---|---|
| `pdf@1.0.0` | `embeddedMarkdown` · `093ae580dc077df468617282dbd17e50efbe3973` | [pdf](https://github.com/anthropics/skills/blob/719bc4d770751e89b8937629f83a2f87bcdef070/skills/pdf/SKILL.md) · `9f606f1cd68dcab9dabb75b548e90c1de028b8a2` | Диапазон не указан; совместимость не подтверждена |
| `docx@1.0.0` | `embeddedMarkdown` · `ce157db33e10cef4483e2e69fb3f010d557e7ee0` | [docx](https://github.com/anthropics/skills/blob/719bc4d770751e89b8937629f83a2f87bcdef070/skills/docx/SKILL.md) · `a95379e1bb058bbca8c51edbd30de4d31ae4785b` | Диапазон не указан; совместимость не подтверждена |
| `pptx@1.0.0` | `embeddedMarkdown` · `d8d21d9ea853c213c1c4470f9f1c3b1cb231aeef` | [pptx](https://github.com/anthropics/skills/blob/719bc4d770751e89b8937629f83a2f87bcdef070/skills/pptx/SKILL.md) · `6857031b6d9942039b9fe1871887910e8f5c5ff5` | Диапазон не указан; совместимость не подтверждена |
| `xlsx@1.0.0` | `embeddedMarkdown` · `9a376670313d5447679e63bf5ebe8032e8dc3bc2` | [xlsx](https://github.com/anthropics/skills/blob/719bc4d770751e89b8937629f83a2f87bcdef070/skills/xlsx/SKILL.md) · `419ecd344b776826107eef93a9727af3772cb755` | Диапазон не указан; совместимость не подтверждена |
| `mcp-builder@1.0.0` | `embeddedMarkdown` · `feab748bc2a3757769da09550d9dbc77e768a340` | [mcp-builder](https://github.com/anthropics/skills/blob/719bc4d770751e89b8937629f83a2f87bcdef070/skills/mcp-builder/SKILL.md) · `d61a9056202a0f8b2d064c896e62f415c45b1bf1` | Заявлено `node>=18`; совместимость не подтверждена |
| `web-artifacts-builder@1.0.0` | `embeddedMarkdown` · `0a8a40cf415acb7a0aee5d864825f9bce0a081fe` | [web-artifacts-builder](https://github.com/anthropics/skills/blob/719bc4d770751e89b8937629f83a2f87bcdef070/skills/web-artifacts-builder/SKILL.md) · `8b39b19f259b4216ecb07574741dd8eaa9863a07` | Диапазон не указан; совместимость не подтверждена |
| `webapp-testing@1.0.0` | `embeddedMarkdown` · `683f665b6a1ceb96bfc937c8f9fa77fed79eccfe` | [webapp-testing](https://github.com/anthropics/skills/blob/719bc4d770751e89b8937629f83a2f87bcdef070/skills/webapp-testing/SKILL.md) · `4726215301db64a0cc4d41fc3219c61f37a30f4a` | Диапазон не указан; совместимость не подтверждена |
| `skill-creator@1.0.0` | `embeddedMarkdown` · `ac6449a394c580aa423733afd83579d821c9dfee` | [skill-creator](https://github.com/anthropics/skills/blob/719bc4d770751e89b8937629f83a2f87bcdef070/skills/skill-creator/SKILL.md) · `65b3a402dbd09b8e83f9d637c6b553875189085c` | Диапазон не указан; совместимость не подтверждена |
| `canvas-design@1.0.0` | `embeddedMarkdown` · `c2773651f50acbd589ce61ed75d13bed1f380755` | [canvas-design](https://github.com/anthropics/skills/blob/719bc4d770751e89b8937629f83a2f87bcdef070/skills/canvas-design/SKILL.md) · `9f63fee82de84cd4230e1d0e322247b61eb4c94c` | Диапазон не указан; совместимость не подтверждена |
| `brand-guidelines@1.0.0` | `embeddedMarkdown` · `601fb22c08193dec27cdf0d2fff0290fb2a844f1` | [brand-guidelines](https://github.com/anthropics/skills/blob/719bc4d770751e89b8937629f83a2f87bcdef070/skills/brand-guidelines/SKILL.md) · `47c72c607bdb5dd81bdea5de2b5e4f3992a5fd59` | Диапазон не указан; совместимость не подтверждена |
| `algorithmic-art@1.0.0` | `embeddedMarkdown` · `ec6e1a9277e639aa2601b7173df1a5ffaa96588f` | [algorithmic-art](https://github.com/anthropics/skills/blob/719bc4d770751e89b8937629f83a2f87bcdef070/skills/algorithmic-art/SKILL.md) · `634f6fa42e4e697fa6afd293acd7fb8246574876` | Диапазон не указан; совместимость не подтверждена |

### obra/superpowers (12)


| ID@версия | Фактический локальный источник / SHA-1 Markdown | Официальная внешняя ссылка только для сверки | Декларация стека / подтверждение |
|---|---|---|---|
| `brainstorming@1.0.0` | `embeddedMarkdown` · `a86549aacd1a55c8970e328024e78c8871a61c24` | [brainstorming](https://github.com/obra/superpowers/blob/522986dabe61efd8bee711a6ffe30df679cf6195/skills/brainstorming/SKILL.md) · `742286abdee17f63de7dde95b3e665ab0ebea124` | Диапазон не указан; совместимость не подтверждена |
| `dispatching-parallel-agents@1.0.0` | `embeddedMarkdown` · `bc4724acb24e5f31d1fec3443dec89c16500e2b4` | [dispatching-parallel-agents](https://github.com/obra/superpowers/blob/522986dabe61efd8bee711a6ffe30df679cf6195/skills/dispatching-parallel-agents/SKILL.md) · `3fa091b348bbe0a18eaa0e17e9092c97f7005cbe` | Диапазон не указан; совместимость не подтверждена |
| `executing-plans@1.0.0` | `embeddedMarkdown` · `4291296b7ce70771d7f586b270b4e022762536e4` | [executing-plans](https://github.com/obra/superpowers/blob/522986dabe61efd8bee711a6ffe30df679cf6195/skills/executing-plans/SKILL.md) · `b6c166c6fa75ae20ee19e37708ea0119089d21db` | Диапазон не указан; совместимость не подтверждена |
| `finishing-dev-branch@1.0.0` | `embeddedMarkdown` · `04ff416d66e07a57d693f1835f302945f91dd012` | Точный путь `skills/finishing-dev-branch/SKILL.md` на указанном снимке отсутствует. Аналог другого имени: [finishing-a-development-branch](https://github.com/obra/superpowers/blob/522986dabe61efd8bee711a6ffe30df679cf6195/skills/finishing-a-development-branch/SKILL.md) · `88794d2723179b2eb546c9145b981df462dfab9e`; это не точное совпадение. | Диапазон не указан; совместимость не подтверждена |
| `receiving-code-review@1.0.0` | `embeddedMarkdown` · `d9d69a8a2ec442c050e197444530fb4f5ff1cb3e` | [receiving-code-review](https://github.com/obra/superpowers/blob/522986dabe61efd8bee711a6ffe30df679cf6195/skills/receiving-code-review/SKILL.md) · `950da7b74bf6dbed6b8726d12ddadd65a9f5fda7` | Диапазон не указан; совместимость не подтверждена |
| `requesting-code-review@1.0.0` | `embeddedMarkdown` · `1cb33ec4f111136a1744091c6f85a9db796f53d0` | [requesting-code-review](https://github.com/obra/superpowers/blob/522986dabe61efd8bee711a6ffe30df679cf6195/skills/requesting-code-review/SKILL.md) · `be75605981baf26ef0b1d450129894c8fbb92c52` | Диапазон не указан; совместимость не подтверждена |
| `subagent-driven-development@1.0.0` | `embeddedMarkdown` · `890580c0e24d01d9deb1b707303e057a878afb29` | [subagent-driven-development](https://github.com/obra/superpowers/blob/522986dabe61efd8bee711a6ffe30df679cf6195/skills/subagent-driven-development/SKILL.md) · `a58a66434953139af6c04fde9afd69028f96eb80` | Диапазон не указан; совместимость не подтверждена |
| `test-driven-development@1.0.0` | `embeddedMarkdown` · `58455a2a8626f201f242e0000aea0b2dde63c2d6` | [test-driven-development](https://github.com/obra/superpowers/blob/522986dabe61efd8bee711a6ffe30df679cf6195/skills/test-driven-development/SKILL.md) · `46838cc9e893c06259e3bdad0fc2425b36242f15` | Диапазон не указан; совместимость не подтверждена |
| `using-git-worktrees@1.0.0` | `embeddedMarkdown` · `ba1b27ee4e914c7502b8f32b9ac38b58ca5d3768` | [using-git-worktrees](https://github.com/obra/superpowers/blob/522986dabe61efd8bee711a6ffe30df679cf6195/skills/using-git-worktrees/SKILL.md) · `6c582179f7859f267ff34de225828f69dd208430` | Диапазон не указан; совместимость не подтверждена |
| `verification-before-completion@1.0.0` | `embeddedMarkdown` · `7365497706baf1ca69bc8df79607f2e115777268` | [verification-before-completion](https://github.com/obra/superpowers/blob/522986dabe61efd8bee711a6ffe30df679cf6195/skills/verification-before-completion/SKILL.md) · `7d45333cc4a49c57a80df6c1fe2fa777a207afbc` | Диапазон не указан; совместимость не подтверждена |
| `writing-plans@1.0.0` | `embeddedMarkdown` · `dea8a008060989a1a5f020c0d40752a45ae938e1` | [writing-plans](https://github.com/obra/superpowers/blob/522986dabe61efd8bee711a6ffe30df679cf6195/skills/writing-plans/SKILL.md) · `28c09bbf30026af83b23a6f51749f6cbbe65b7df` | Диапазон не указан; совместимость не подтверждена |
| `writing-skills@1.0.0` | `embeddedMarkdown` · `bb8c2a3293705fb0ac069b4a6ec069c145505e77` | [writing-skills](https://github.com/obra/superpowers/blob/522986dabe61efd8bee711a6ffe30df679cf6195/skills/writing-skills/SKILL.md) · `fc60efbf2fef0eef1a2380a003eaa690ae4d246e` | Диапазон не указан; совместимость не подтверждена |

### cursor-team-kit (16)

Метка источника локальная, не URL и не доказанное публичное происхождение. Автор/дата исходника неизвестны.

| ID@версия | Фактический локальный источник / SHA-1 Markdown | Официальная внешняя ссылка только для сверки | Декларация стека / подтверждение |
|---|---|---|---|
| `check-compiler-errors@1.0.0` | `embeddedMarkdown` · `6752637f4ddc81abe9adf6255ba4090942baa0d1` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `control-cli@1.0.0` | `embeddedMarkdown` · `726abafa52b43864d7dba4d86337300c1c3eb1d5` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `control-ui@1.0.0` | `embeddedMarkdown` · `52b1a04bfe3bc95b64c3b2ee887bd6b9cf610ba1` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `deslop@1.0.0` | `embeddedMarkdown` · `a988d06cbb19a4ba0b42aac30148e0253321070a` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `fix-ci@1.0.0` | `embeddedMarkdown` · `53f071b2514081b407853aa5797631100b00ccab` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `fix-merge-conflicts@1.0.0` | `embeddedMarkdown` · `8ac7c044d5c76bf827417bdde1e6be68d428f3f6` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `get-pr-comments@1.0.0` | `embeddedMarkdown` · `04523146af99aa6db2da3a85e5bb22f1f6ead1f5` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `loop-on-ci@1.0.0` | `embeddedMarkdown` · `c55b8101141de1af20036bf9160f742877d615b1` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `make-pr-easy-to-review@1.0.0` | `embeddedMarkdown` · `0f833000b58c09a93694ea3be92306c8c83979da` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `new-branch-and-pr@1.0.0` | `embeddedMarkdown` · `c1181a8f4fa8ff3d0fc69531bcd4b8e4ac0bfb66` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `review-and-ship@1.0.0` | `embeddedMarkdown` · `8034594909d0a394f8721eab2c4078b0cba7858e` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `run-smoke-tests@1.0.0` | `embeddedMarkdown` · `fff043957365de9141eafaec792252c605c85432` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `verify-this@1.0.0` | `embeddedMarkdown` · `95108d528e4ff5127927fc9aa4c954cc2cbae64d` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `weekly-review@1.0.0` | `embeddedMarkdown` · `4b7b3c53e0258b64e5752d5d760422f7f825d4a8` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `what-did-i-get-done@1.0.0` | `embeddedMarkdown` · `e4c238035607e11b6f4fdca21dc5bab7f53fa9bc` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `workflow-from-chats@1.0.0` | `embeddedMarkdown` · `8b436ced4bf295cc8f875192d77b385da516575d` | Не установлен | Диапазон не указан; совместимость не подтверждена |

### appdisign (6)

Метка источника локальная, не URL и не доказанное публичное происхождение. Автор/дата исходника неизвестны.

| ID@версия | Фактический локальный источник / SHA-1 Markdown | Официальная внешняя ссылка только для сверки | Декларация стека / подтверждение |
|---|---|---|---|
| `design-create@1.0.0` | `embeddedMarkdown` · `b41e3f3a1933ef4dc868a3bebd023613cc1c502d` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `design-umbrella@1.0.0` | `embeddedMarkdown` · `98c86ead0963ffa90b202fe17bb92d05a42898c0` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `explain-flow@1.0.0` | `embeddedMarkdown` · `812e4e9796eac503b67274c32c3d8162d79c7b27` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `propose-ui-changes@1.0.0` | `embeddedMarkdown` · `1ab1cee4c836770b47b8b9025893a7bfc06a5822` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `quick-search@1.0.0` | `embeddedMarkdown` · `2c0e5f47a82a97a71816dc919782315649b901ca` | Не установлен | Диапазон не указан; совместимость не подтверждена |
| `design-update@1.0.0` | `embeddedMarkdown` · `5d1f347d0aff314a827443edde12b375f1221403` | Не установлен | Диапазон не указан; совместимость не подтверждена |

### remotion-dev/remotion (1)


| ID@версия | Фактический локальный источник / SHA-1 Markdown | Официальная внешняя ссылка только для сверки | Декларация стека / подтверждение |
|---|---|---|---|
| `remotion-video@1.0.0` | `embeddedMarkdown` · `82a7909dcaed1e59d7ed8d7ad1ce944ac194218d` | Не установлен точный upstream `remotion-video`; отдельная текущая справка [remotion-best-practices](https://github.com/remotion-dev/remotion/blob/0af97f6829df0c7291a9381e55fc94fee4737ad1/packages/skills/skills/remotion-best-practices/SKILL.md) · `a537266a6557d707f6648729ed7c050456fe6b5d` rev 4.0.551; это не локальная редакция 1.0.0. | Заявлено `node>=18`; совместимость не подтверждена |

### Конкретные расхождения

- `systematic-debugging@1.0.0` с меткой `mimo-macos`: только локальный файл `skill-systematic-debugging.md` (`7a751fa946b7fd801feb504cb1af6b5b62adcf43`) найден в отслеживаемых и доступных неигнорируемых исходниках проекта; имя и заголовок говорят о TDD. Файл уже был в начальном коммите `6de760ea11c1ca9e08b4ada5af4e9ade977ada9c`, затем перенесён в Storage `71f85e4ebc43629adbe257a0b93b7761a9ec98ee`. Это наблюдение о несовпадении исходника, не авторство. Официальный отдельный `obra/superpowers` [systematic-debugging](https://github.com/obra/superpowers/blob/522986dabe61efd8bee711a6ffe30df679cf6195/skills/systematic-debugging/SKILL.md) · `49ac00f03e8d6cd4e5bcc231baab562530e0841d` имеет такое имя, но указан другой локальный источник; его нельзя приписать или подменить. Нужен однозначный оригинал `mimo-macos` или явно утверждённая владельцем корректировка; до этого не подтверждать и не менять активный навык. В пассивном справочнике допустимо сообщить несовпадение ID и имени ресурса, не называя его исправленным.
- `finishing-dev-branch`: локальное имя не равно официальному `finishing-a-development-branch`; нельзя присвоить локальному описанию дату или автора текущего upstream.
- `remotion-video`: официальный отдельный ресурс Remotion имеет имя `remotion-best-practices` и версию 4.0.551; `node>=18` — декларация локального описания, не доказанная совместимость официального Remotion 4.0.551.

## Самостоятельные ручные редакции · 9

У этих редакций нет отдельного исходного устанавливаемого навыка. Их собственные автор, дата, версия и источник записаны явно как авторские; эта запись не выдаётся за независимую проверку. Все девять строк находятся в `manualReferences[]` того же точного blob каталога; ID и версия однозначно задают находящуюся там редакцию.

| ID@версия · автор и дата | Дословная декларация источника | Декларация стека | Фактическое наблюдение / неизвестное |
|---|---|---|---|
| `manual-pwa-render-planning@1.0` · OpenAI Dot, 2026-12-25 | Новая авторская ручная справка myCoder; не исторический источник и не подтверждённая внешняя методика. | Диапазон не указан | 2026-12-26; visawestern/myCoder @ 9a16295db5c1d6358ffe16d50cd1940bf48f2031 · NativeOfflineSkillGuideRenderingTests.staticAndRenderedExamples; На синтетической странице без внешней сети итоговой строки не было в исходнике. Нативный WebKit подтвердил её видимый текст и положительный размер DOM-элемента после JavaScript.. Не подтверждает диапазон стека. |
| `manual-3d-model-workflow@1.0` · OpenAI Dot, 2026-12-25 | Новая авторская ручная справка myCoder; не исторический источник и не подтверждённая внешняя методика. | Диапазон не указан | Нет отдельного наблюдения; независимая проверка и совместимость неизвестны. |
| `manual-3d-video-workflow@1.0` · OpenAI Dot, 2026-12-25 | Новая авторская ручная справка myCoder; не исторический источник и не подтверждённая внешняя методика. | Диапазон не указан | Нет отдельного наблюдения; независимая проверка и совместимость неизвестны. |
| `manual-swift-architecture-planning@1.0` · OpenAI Dot, 2026-12-25 | Новая справка, основана на структуре visawestern/myCoder @ d396e3b2 (Package.swift; docs/CODING_STANDARDS.md). Не независимое подтверждение совместимости. | Диапазон не указан | Нет отдельного наблюдения; независимая проверка и совместимость неизвестны. |
| `manual-rust-architecture-planning@1.0` · OpenAI Dot, 2026-12-25 | Новая авторская ручная справка myCoder; не исторический источник и не подтверждённая внешняя методика. | Диапазон не указан | Нет отдельного наблюдения; независимая проверка и совместимость неизвестны. |
| `manual-react-architecture-planning@1.0` · OpenAI Dot, 2026-12-25 | Новая авторская ручная справка myCoder; не исторический источник и не подтверждённая внешняя методика. | Диапазон не указан | Нет отдельного наблюдения; независимая проверка и совместимость неизвестны. |
| `manual-static-html-source-reading@1.0` · OpenAI Dot, 2026-12-26 | Новая авторская ручная справка myCoder; не исторический источник и не подтверждённая внешняя методика. | Диапазон не указан | 2026-12-26; visawestern/myCoder @ 9a16295db5c1d6358ffe16d50cd1940bf48f2031 · NativeOfflineSkillGuideRenderingTests.staticAndRenderedExamples; На локальной статической странице видимый и скрытый маркеры были в исходнике; нативный WebKit подтвердил видимость первого и отсутствие второго в видимом тексте.. Не подтверждает диапазон стека. |
| `manual-swift-architecture-planning@1.1` · OpenAI Dot, 2026-12-26 | Новая авторская редакция на основе visawestern/myCoder @ d396e3b2194e1d3391a0cd7f428eccb55b06e33f, Package.swift (blob cabeb37a52abdcfe0c698e89fd20fca8b67cb999). Декларации проекта, не независимая проверка совместимости. | Только пример myCoder (Package.swift): swift-tools-version: 6.0; минимальная цель macOS 26.0 | Нет отдельного наблюдения; независимая проверка и совместимость неизвестны. |
| `manual-swiftui-macos-line-wrapping@1.0` · OpenAI Dot, 2026-12-26 | Новая авторская справка: visawestern/myCoder @ e885a33f24017fb35058f6dc14bfe69ef88cda43; SkillCatalogReferenceCardContent.swift (blob de4417d2e27248dd7c3242f45560600f5f9770fe), NativeSkillCatalogMetadataLayoutTests.swift (blob 22d237b244ca506b6c1c049a374a9e278d48ce49). Геометрия локальной фикстуры, не общая совместимость ОС. | Диапазон не указан | 2026-12-25; visawestern/myCoder @ e885a33f24017fb35058f6dc14bfe69ef88cda43 · NativeSkillCatalogMetadataLayoutTests; Локальная нативная проверка показала изменение высоты длинной карточки при переносе и восстановление после возвращения исходной ширины.. Не подтверждает диапазон стека. |

## Следующие реальные проверки

1. Получить исходный коммит/версию/путь 52 активных навыков от владельца или источника установки. Для трёх локальных меток (28 карточек) необходимо установить происхождение; для 24 публичных меток нужны исторические точные экземпляры или честно отмеченные авторские локальные редакции с доказанным происхождением, а не сегодняшнее совпадение имени. Не приписывать авторов и не заменять содержимое автоматически.
2. Для каждой конкретной редакции сохранить независимое фактическое основание или явно зарегистрированный неположительный результат: точный источник, фактически проверенные версия среды/платформа, дата, ограничение, сценарий, измеряемый результат, локальная ссылка на свидетельство. Наблюдаемый результат одной среды не расширять на неподтверждённый диапазон; несовпадение ID, версии или источника не переносит статус.
3. Сначала ручные справки — они не требуют исполнения навыков. Повторно проверить точные версии среды для двух независимых WebKit-фикстур и SwiftUI line-wrapping; отдельно для двух Swift-редакций проверить контракт синтетического хранилища, сборку конкретного модуля и нативный UI; для 3D-модели — локальный синтетический экспорт/повторный импорт с точными измерениями геометрии/материалов; для 3D-видео — короткий локальный синтетический ролик, покадровые границы и метаданные; для Rust — изолированный синтетический контракт; для React — локальный компонент с фиксированными состояниями загрузки/ошибки/успеха. Не запускать сторонний навык, не устанавливать зависимости, не открывать пользовательские данные или внешние ресурсы. Если проверяемой версии/среды нет, результат остаётся неизвестным. Наличие установленного инструмента не является проверкой.
4. Для активных навыков не запускать неизвестные команды/инструкции. Проверка происхождения и конкретных ручных примеров независима от их исполнения; фактическое подтверждение интеграций с внешними сервисами, моделями или просроченной средой не следует из синтетической справки. Повторять только безопасные отдельные сценарии с тестовыми данными и явно заданным контрактом.

**Итог:** 61/61 карточек инвентаризировано; 52/52 исходных авторов/дат не подтверждены; 28/52 локальных меток без установленного upstream; 22 именованных и 2 неточных внешних сопоставления из 24, все 24 Markdown различны; 9/9 ручных записей заявляют своего автора и дату; 3 декларации среды и 3 узких наблюдения; 0/61 подтверждённых полных диапазонов. C01-07 не закрыт.
