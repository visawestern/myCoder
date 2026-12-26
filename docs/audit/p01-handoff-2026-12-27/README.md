# P01 — передача работ Астре (27.12.2026)

По просьбе владельца работа остановлена. Последняя подтверждённая версия main до этой фиксации: 5b73936d4612500b1fb2905fb184f50c19a7f67c. Книга: 15/18; P01 3/10; атомарный P01: 14 доказанных, 3 частично, 11 оставшихся. Не повышать счётчики без фактической приёмки.

Это снимок наработок, а не внедрение в рабочую архитектуру. Файлы .swift.txt не участвуют в сборке. Не переносить целиком: локальные снимки происходят из изолированного тестового дерева, которое включало более ранние правки. Сравнить каждый файл с актуальным main и сохранить изменения пользователя. Без reset/rebase/force.

## Фактические результаты
- 93c4c4e3: 11/11 native inline 40+6+60; один документ, нативные якоря, однофизически-пиксельный запрет автопрокрутки. Не закрывает P01 целиком.
- Реальный запуск предыдущего QA: пользователь увидел окно, подтвердил кнопку, таймер был запущен; тест отменился до 300 с из-за объединённой проверки фокуса/видимости. Пользователь сообщил, что окно не исчезало. Нельзя считать PASS.
- QA candidate: видимость проверяется отдельно от потери key/appActive; события и наблюдения именованы. Новый кандидат не собран и не запущен.
- Callback candidate: нативный LazyVStack удержал четыре TextKit-элемента даже после смены идентификаторов; 25/26 целевых тестов, отсутствие реального detach. Не объявлять разгрузку доказанной.
- Owned-shell: автономная альтернативная заготовка. Не интегрирована/не собрана. Idle baseline и intermediate: незавершённые снимки, нельзя объединять вслепую или включать по умолчанию; финальный upload агентом не подтвердился.
- Целевой повтор NativePassiveFullResidentExitTests не стартовал по команде остановки. Никаких новых запусков, тестов или изменений production после остановки.

## Сохранённые источники (точные Git blob SHA)
- `qa/PassiveLazyViewportQA.swift.txt` — `3731128ec8409b3ccc96705dccf1ce431a562243` → `myCoder/QATools/PassiveLazyViewport/PassiveLazyViewportQA.swift`
- `idle/baseline/reload.swift.txt` — `1c44630e549602af8d6d324f72c0dc4ab3b18977`
- `idle/baseline/box.swift.txt` — `222b9d83b10e212c8d089ab9a7a20dfb75df628f`
- `idle/baseline/coordinator.swift.txt` — `8d2ceb454e272c400fc3fca7d7311acd7cbabac1`
- `idle/baseline/marker.swift.txt` — `85efb3ae3a3e5b1332585f26ce3177e9a8961f1e`
- `idle/baseline/state.swift.txt` — `0c5dd245ce8ce855130b603c923a370d13ca9da3`
- `idle/baseline/transaction.swift.txt` — `961c90cfa944c595564b89d0f58ba873f28fbde0`
- `idle/baseline/surface.swift.txt` — `4a7aef9f18e0bda1b81448e96d444803fabcf9c2`
- `idle/baseline/state-tests.swift.txt` — `65525813dc96aedc0530e8c78ab84dc00566cd84`
- `idle/baseline/native-tests.swift.txt` — `54f9794805900f66808bd0fb51843a8533f4e73d`
- `idle/intermediate/box.swift.txt` — `da31294377260289770fbd4217c7e1dba9c8d9c6`
- `idle/intermediate/marker.swift.txt` — `7dd86013a923c1b988c45615b89f4a4020af48c4`
- `idle/intermediate/coordinator.swift.txt` — `56d270aa9c26e03168f64088939375932f2cb53e`
- `idle/intermediate/tests.swift.txt` — `8665aa21f1f436bb64ff8d75fd5ddf25b2f925ba`
- `owned-shell/PassiveLazyOwnedTextPublication.swift.txt` — `e1177ac997d65baf0c9b66a4eb39416822954d18` → `myCoder/Sources/UILayer/Views/Components/PassiveLazyOwnedTextPublication.swift`
- `owned-shell/PassiveOwnedMarkdownTextHost.swift.txt` — `2e003c001a09533f342a0eadea1bcb0eeecd86d3` → `myCoder/Sources/UILayer/Views/Components/PassiveOwnedMarkdownTextHost.swift`
- `owned-shell/PassiveOwnedMarkdownTextRepresentable.swift.txt` — `94fa7e0a3b995ce8a03526a152bb469be06de23d` → `myCoder/Sources/UILayer/Views/Components/PassiveOwnedMarkdownTextRepresentable.swift`
- `owned-shell/NativePassiveOwnedMarkdownTextHostTests.swift.txt` — `324c9fe5c5ab6979ccfebc0a37eab4249d15bed4` → `myCoder/PassiveUITests/NativePassiveOwnedMarkdownTextHostTests.swift`
- `callback/NativeDetachDiagnosticTests.swift.txt` — `f11fe6f4d00571b3ca8533d3644088ad54b09d31`
- `root/PassiveFullResidentExitTransaction.swift.txt` — `2c7fd3544315019a6de0182cb88cf309f46f9401` → `myCoder/Sources/UILayer/Views/PassiveFullResidentExitTransaction.swift`
- `root/NativePassiveFullResidentExitTests.swift.txt` — `cb4f5250e6a9e362dacb53617db9feead84e49a0` → `myCoder/PassiveUITests/NativePassiveFullResidentExitTests.swift`
- `local-snapshot/myCoder/Sources/UILayer/Views/ChatPanelView+PassiveInlineHistory.swift.txt` — `6dd763a5b5427a5398f874ae093d0378dfaf4dc1` → `myCoder/Sources/UILayer/Views/ChatPanelView+PassiveInlineHistory.swift`
- `local-snapshot/myCoder/Sources/UILayer/App/OrdinaryOpeningQAIsolation.swift.txt` — `a35bc8d292a070f4b0885911bb84d6bb8b856fc1` → `myCoder/Sources/UILayer/App/OrdinaryOpeningQAIsolation.swift`
- `local-snapshot/myCoder/QATools/OrdinaryOpening/OrdinaryOpeningQAHost.swift.txt` — `f1089febc81119bcd191a76194e9018bafb8995a` → `myCoder/QATools/OrdinaryOpening/OrdinaryOpeningQAHost.swift`
- `local-snapshot/myCoder/Sources/Core/AppLog.swift.txt` — `828b9ef8f2c83ca90bd60d7f31559fb57f05c22f` → `myCoder/Sources/Core/AppLog.swift`
- `local-snapshot/myCoder/Sources/ServicesLayer/MiMoColors.swift.txt` — `bacfc6dd957c0c151d5c47813a35a227702a035c` → `myCoder/Sources/ServicesLayer/MiMoColors.swift`
- `local-snapshot/myCoder/Sources/UILayer/Views/ChatPanelView+Body.swift.txt` — `41da979a0c2a4e0eb5cb2315e29d38cc9f531d18` → `myCoder/Sources/UILayer/Views/ChatPanelView+Body.swift`
- `local-snapshot/myCoder/Sources/UILayer/Views/PassiveFullResidentExitTransaction.swift.txt` — `2c7fd3544315019a6de0182cb88cf309f46f9401` → `myCoder/Sources/UILayer/Views/PassiveFullResidentExitTransaction.swift`
- `local-snapshot/myCoder/PassiveUITests/NativePassiveFullResidentExitTests.swift.txt` — `cb4f5250e6a9e362dacb53617db9feead84e49a0` → `myCoder/PassiveUITests/NativePassiveFullResidentExitTests.swift`
- `local-snapshot/myCoder/Sources/UILayer/Views/PassiveInlineHistoryState.swift.txt` — `f74e2c34d0b478986e23322742f21a8f954c3bef` → `myCoder/Sources/UILayer/Views/PassiveInlineHistoryState.swift`
- `local-snapshot/myCoder/Sources/UILayer/Views/PassiveInlineHistoryAnchorTransaction.swift.txt` — `55a9e467233bd78e01517c1304c89dece6e933ac` → `myCoder/Sources/UILayer/Views/PassiveInlineHistoryAnchorTransaction.swift`
- `local-snapshot/myCoder/Sources/UILayer/Views/ChatPanelView+PassiveLazyIdleDeadline.swift.txt` — `733a96a804d1dad0ebe3d69bca8eb57d86444c9a` → `myCoder/Sources/UILayer/Views/ChatPanelView+PassiveLazyIdleDeadline.swift`
- `local-snapshot/myCoder/Sources/UILayer/Views/ChatPanelView+PassiveLazyIdleRelease.swift.txt` — `bb2d4eb46b3e8a78109e6feee03c1cf99823d85e` → `myCoder/Sources/UILayer/Views/ChatPanelView+PassiveLazyIdleRelease.swift`
- `local-snapshot/myCoder/Sources/UILayer/Views/ChatPanelView+PassiveStructuralIdleRehide.swift.txt` — `d80308423f788c7bc374a95b2cc0e0a49631583e` → `myCoder/Sources/UILayer/Views/ChatPanelView+PassiveStructuralIdleRehide.swift`
- `local-snapshot/myCoder/Sources/UILayer/Views/PassiveLazyIdleDeadlineState.swift.txt` — `9c6581e040c14db02e36da70e4b94fe816cecc2c` → `myCoder/Sources/UILayer/Views/PassiveLazyIdleDeadlineState.swift`
- `local-snapshot/myCoder/Sources/UILayer/Views/PassiveLazyIdleDerivativeRelease.swift.txt` — `114f738fe4b72aa0f70f5a8763fdb4f6147cc8f2` → `myCoder/Sources/UILayer/Views/PassiveLazyIdleDerivativeRelease.swift`
- `local-snapshot/myCoder/Sources/UILayer/Views/PassiveLazyIdleEncounterTracker.swift.txt` — `4001bf55733acac9668e67c268fc492c97201f97` → `myCoder/Sources/UILayer/Views/PassiveLazyIdleEncounterTracker.swift`
- `local-snapshot/myCoder/Sources/UILayer/Views/PassiveLazyIdleRehideHandoff.swift.txt` — `e27b10abb25267ab345463225a6dd212b761471e` → `myCoder/Sources/UILayer/Views/PassiveLazyIdleRehideHandoff.swift`
- `local-snapshot/myCoder/Sources/UILayer/Views/PassiveLazyIdleReturnSubscription.swift.txt` — `a3ef0e11e992cdaa091b8456fc7268de7a0b7388` → `myCoder/Sources/UILayer/Views/PassiveLazyIdleReturnSubscription.swift`
- `local-snapshot/myCoder/Sources/UILayer/Views/Components/PassiveLazyNativeEventScope.swift.txt` — `fde718433f18b6719a87048a64df9a88583d6ae8` → `myCoder/Sources/UILayer/Views/Components/PassiveLazyNativeEventScope.swift`
- `local-snapshot/myCoder/Sources/UILayer/Views/Components/PassiveLazyRowRegistry.swift.txt` — `61cb94fabed97f2e756934217a0260d3ba7b8ee4` → `myCoder/Sources/UILayer/Views/Components/PassiveLazyRowRegistry.swift`
- `local-snapshot/myCoder/Sources/UILayer/Views/Components/PassiveLazyResidentTailTrim.swift.txt` — `74ca5f4c37f5b06330ee169378e2dd72ae04a7fa` → `myCoder/Sources/UILayer/Views/Components/PassiveLazyResidentTailTrim.swift`
- `local-snapshot/myCoder/Sources/UILayer/Views/Components/PassiveVisualHistoryPageSurface.swift.txt` — `7e5bfff687690c2ba34bb9331b4314a3a8d9fdde` → `myCoder/Sources/UILayer/Views/Components/PassiveVisualHistoryPageSurface.swift`
- `local-snapshot/myCoder/PassiveUITests/NativePassiveLazyIdleRehideTests.swift.txt` — `76c382d3915396f9e840160acb374b9c46453d49` → `myCoder/PassiveUITests/NativePassiveLazyIdleRehideTests.swift`
- `local-snapshot/myCoder/PassiveUITests/PassiveInlineHistoryStateTests.swift.txt` — `908d86fd4a0ebec341918755a2e304271a655c4d` → `myCoder/PassiveUITests/PassiveInlineHistoryStateTests.swift`
- `local-snapshot/myCoder/Sources/UILayer/Services/RenderedTextViewPool.swift.txt` — `acd931fb8f9839453cba924848426e3a1b2db07d` → `myCoder/Sources/UILayer/Services/RenderedTextViewPool.swift`
