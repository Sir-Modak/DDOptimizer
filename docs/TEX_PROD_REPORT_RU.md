# TEX-PROD — внутренний кандидат 0.2.6

**Актуальный статус на 14.12.2026: FUNCTIONAL PASS (ограниченный объём) / MEMORY INCONCLUSIVE / RELEASE NOT ACCEPTED.** Сборка и фактическая enabled/disabled QA завершены; штатная 0.2.5 восстановлена. См. независимую проверку и продолжение в конце документа. Разделы подготовки ниже — исторические evidence, не текущие поручения.

## Реализация

- Исходники кандидата: `de58776cadbddcd5d9785df16603ecc4303d1c69`. `src/StaticTexturePatch.cs`, `src/StaticTexturePolicy.cs`: независимый Harmony owner; точные структурные/IL guards native publication/cache/refresh/disposal, восемь ранее подтверждённых штатных DLC backgrounds, проверка имени/корня/размера/SHA256/геометрии/формата, reparse exclusion, weak identity, bounded queue, worker hash, main-thread Apply(false,true), проверка alias/alpha-hit, без CPU backup. Не обрабатывает произвольную библиотеку. Opt-in StaticTextures/ReleaseStockCpuCopy=false; выключение прекращает новые операции, перезапуск возвращает CPU-копии штатно. Пять прежних patch-файлов не изменены; badge интегрирован в candidate core.
- Точная stock identity и native binding: [49168852744](https://github.com/Sir-Modak/DDOptimizer/actions/runs/49168852744), job 151254667028. Использованы ранее замороженные данные, без повторного исследования и без публикации личных путей.
- Кандидат 0.2.6, прежние installer/manager и updater endpoint, не новый установщик. Сборка подставляет точный runtime hash в staged installer/preset; принятая 0.2.5 остаётся неизменной.

## Артефакты и проверка

[Build 49169340733](https://github.com/Sir-Modak/DDOptimizer/actions/runs/49169340733), job 151256243377, success. Две воспроизводимые сборки; TEX_PRODUCT_FIXTURE_PASS 78; DDO026_CLEAN_INSTALL_UNINSTALL=PASS; DDO026_PUBLIC_PREDECESSOR_UPGRADE=PASS. Fixtures проверяют identity/eligibility и установочные операции, не все native lifecycle paths.

[Внутренний пакет / DLL / build.json](https://github.com/Sir-Modak/DDOptimizer/actions/runs/49169340733/artifacts/16698669649), retention 7 days. SHA256:
- Runtime E3CF84257F66A8A9C603400A9712CA18F893889304644E627BB914F9124CF033
- Setup E90F86E38C2F162B3CD82C27A0DB7658FE6287846F4D1F6FF43BB6051B776F33
- Inner ZIP 2D87F6182F2B7A7B64A08F8D92CA1CC91EAF0121CF6742CE5A09032D7C308379

[Dry-run 49170273931](https://github.com/Sir-Modak/DDOptimizer/actions/runs/49170273931), job 151259206383, success. Revision `3aab40cba0a8c481d90dedebafebd86a46965fb3`. TEX_PRODUCT_ACCEPTANCE=prepared, TEX_LIVE_RECEIPT=prepared, Issues=[], LiveBlockers=[], EditorLaunched=false, InstallationModified=false, OwnedCopyVerified=true, ScratchRemoved=true. QA compiled (CS0618 deprecation warnings only). QA does not invoke Apply. Exact live pin: `[tex-prod-qa:49170273931:47A64D6215D630369164C2820915016382CB5DCF48CA1576DB64B75E31E9B32D:E3CF84257F66A8A9C603400A9712CA18F893889304644E627BB914F9124CF033]`. Config enabled SHA256 759753A346DB183D29D76951903BCEA955EE7EA2D0DD40B694D5799ED812A5B2; disabled 539F8B1AFCADEB3D4124FFFC6B5256C1C60FF5422FDEED4A7D54AB1240460C2A. Frozen allowlist 60B0F2B03151D81299D2D46C5271A37FABE69CBC8742E4D33A726AF01415DBC8. Preparation uses exact installed dependencies and native config parser. 

## Историческая граница подготовленного сценария

Только после отдельного явного допуска владельца: временная замена собственной DLL/config на DESKTOP-CR6BKMP, два owned запуска enabled/disabled на копии reference, observer verifies actual product release, publication identity, accepted GPU hashes, native catalog/refresh/raycast/drag/selection inspector, alpha, scenes, badge и short memory sanity, затем восстановление exact original 0.2.5 DLL/config, preset and journal ownership; не обещается byte-identical regenerated deployment journal. `Windows-TexProdAcceptance.ps1` / `Windows-TexProdArm.ps1` используют backup/rollback primitives и guards. При чужом процессе, конфликте или неопределённом восстановлении — fail closed и сохранение backup. Dry-run не выполнял саму временную замену/rollback на личной установке.

Непроверенные применимые release risks: фактическая Harmony активация/5+1, 8 реальных освобождений и отсутствие native read failures, production refresh/replacement/duplicate lifecycle и consumer compatibility, disable/restart, качество/геометрия в native DD, измерение памяти именно нового DLL, реальный возврат 0.2.5. Save/reopen и внешний импорт не включены в этот сценарий, P2/P5.2 release gate не считается закрытым. Не экстраполировать TEX-V1 memory deltas на новый DLL. Не считать candidate-built/fixture/dry-run доказательством готового продукта.

Проверено: stable branch 785c8b3fab8aad32af9a8fc69f4e25ea767c7360; main 558ecd8179e9ffa31a10d0e4ad481956836ebfc5; public release v0.2.5 → 911c3175299cb5e7e6c36a37a3487520b9d4172d; CAT-V1 и CPU branches не изменены. Merge/release не выполнялись.


## Фактическое исполнение и кураторская оценка — 14.12.2026

Куратор независимо прочитал первичные job logs, проверил ревизии и пересчитал показатели. Runtime остался `E3CF84257F66A8A9C603400A9712CA18F893889304644E627BB914F9124CF033` (build 49169340733). 
- [49170923338](https://github.com/Sir-Modak/DDOptimizer/actions/runs/49170923338), job 151261292297: действительный продуктовый runtime освободил 8/8 экземпляров, GPU hashes совпали; observer остановил сценарий на plateau-sanity-TimeoutException. Rollback restored-025-runtime-cfg-preset. Отказ измерительной готовности, не доказанная поломка runtime.
- [49171244115](https://github.com/Sir-Modak/DDOptimizer/actions/runs/49171244115), job 151262307176: повторная подготовка только observer. QA DLL 86741F12F2A4DEEAA240F3C1A13F8682F5EF8B4BA9785B7DC42771708AA5EBC5; source 8E64953D6304F0B21C72FEB8811818BB505EC99CFF9F79B3AAE24BCE62674C07. Не новая сборка runtime. 
- [49171314084](https://github.com/Sir-Modak/DDOptimizer/actions/runs/49171314084), job 151262530191, revision 7caa2f714860ef045e94a5e9688c84463ced0961: оба arms product-functional/complete, Issues=[], ExitCode=0. Exact same HMAC manifest, allowlist, 845 registered, 8 eligible, pre-publication identity/readable 8/8. Enabled: 8/8 product-released, 368560752 logical bytes; disabled: 0/8, исходные CPU copies читаемы. Все восемь native/half-scale GPU hashes совпадают между arms и с принятым TEX-V1; alpha ARGB32 unchanged; actual native preview refresh visible/raycast, native-new-prop, native-selection-bound inspector, same 8 on return; errors 0/0/0; badges 6/6 vs 5/5, editor hidden path. Probe/scratch removed, reference unchanged, runtime/config/preset restored; deployment journal regenerated штатно, не обещается byte-identical исходный журнал. Shared profile rollback not claimed. Save/reopen, native source refresh/replacement/duplicate не испытаны (preview refresh не то же самое).

### Первичные данные memory sanity (байты; CPU % полной логической ёмкости)

| Arm | Sample | Private commit | Working Set | CPU |
|---|---:|---:|---:|---:|
| enabled | 0 | 8065437696 | 2785099776 | 7.9716 |
| enabled | 1 | 8065429504 | 2785099776 | 8.1667 |
| enabled | 2 | 8065429504 | 2785099776 | 7.7272 |
| disabled | 0 | 5080084480 | 2324250624 | 7.9447 |
| disabled | 1 | 5080084480 | 2324262912 | 7.2591 |
| disabled | 2 | 5080084480 | 2324267008 | 8.6718 |

Enabled ready-sanity = timeout 70.7180 s, readiness range 60260352 Private / 55222272 WS bytes, Unity focus 1 / native 0, memory-quality=inconclusive. Disabled stable 26.7964 s, readiness range 0 / 512000, Unity/native focus 1/1, memory-quality=qualified. Все окна после GPU readback и WarmReadback (GC); его вклад не измерен. Primary acceptance: MemoryComparable=false; Rollback=restored-025-runtime-cfg-preset.

| Median MiB | enabled | disabled | enabled−disabled |
|---|---:|---:|---:|
| Private commit | 7691.793 | 4844.746 | +2847.047 |
| Working Set | 2656.078 | 2216.590 | +439.488 |

CPU medians 7.9716 vs 7.9447%; причинный эффект не установлен. **Не считать это доказанным перерасходом продукта или доказанной экономией.** Причина разницы не определена; сначала проверить QA readbacks/allocator, native lifecycle и затраты нового patch. Не повторять принятый функциональный сценарий без изменённого основания.

Ориентир пользы — отдельно принятый matched TEX-V1 run 49163113361: −287.492 MiB Private и −297.465 MiB WS, logical 351.487 MiB. Это не результат runtime 0.2.6. Если такая же чистая экономия WS достижима на ноутбуке при исходных ~3.8 GB и восьми eligible экземплярах, ожидаемый порядок ~3.5 GB (~8% меньше), не измерение на Intel. Расширение штатных backgrounds имеет смысл только при дополнительной реальной eligibility. Кураторская приёмка продукта не завершена. **Следующее и единственное активное поручение — §0 [TEX-PROD](CHAT_DEVELOPER_TASK_TEX_PROD_RU.md)**. Не выпускать 0.2.6 в текущем виде. 0.2.5 защищена.


## Коррекция измерений 14.12.2026 — подготовлена, нового live A/B ещё нет

**Текущий источник после целевой QA-правки:** `9d58a40edb418494e060665f248170b8610097d6` (`experiment/static-texture-memory`). Runtime-код/allowlist **не изменены**, внутренний 0.2.6 остаётся `E3CF84257F66A8A9C603400A9712CA18F893889304644E627BB914F9124CF033` из build [49169340733](https://github.com/Sir-Modak/DDOptimizer/actions/runs/49169340733). Ранее доказанные 8/8 functional и rollback 0.2.5 остаются историческими доказательствами, не переобъявляются новым тестом.

Разбор исходника observer выявил **конфактор**, а не доказанный единственный корень аномалии: TEX-PROD делал 16 полноразмерных/уменьшенных GPU readback для восьми текстур, создавая RT, временные Texture2D и managed pixel arrays, **до** сравнительного memory-window; затем вызывал `GC.Collect`. Их накопленные native/managed последствия в частных показателях не были атрибутированы. Теперь количественное окно PSAPI `Ready("sanity")` + три 2-секундных наблюдения выполняется **до любого GPU readback, принудительного GC, интерактивного UI и переходов**. Прежние полные/half GPU hashes, native panel, alpha, inspector и transitions оставлены после измерения без ослабления функциональных проверок. Добавлены bounded memory-снимки до загрузки, при первых native публикациях, после регистрации и выпуска, после окна и после readback (Private/WS/процессный PeakWorkingSet, время Unity); `Read-Signals` сохраняет их в первичных receipts. PeakWorkingSet — максимум процесса с запуска, не текущая RAM. Никакой новый hook/Apply не добавлен. Если чистые arms по-прежнему расходятся, потребуется проверить native loading / worker / alias-проверки, а не объявлять observer причиной задним числом.

**Windows подтверждение только безопасной подготовки:** [Actions 49262357957](https://github.com/Sir-Modak/DDOptimizer/actions/runs/49262357957) — success, `TEX_PRODUCT_ACCEPTANCE=prepared`, `TEX_LIVE_RECEIPT=prepared`, Issues=[], compiler errors=0 (5×CS0618 warnings), QA observer SHA256 `721100F3E1FDA3DCBA8EF5B0D0F517B3EDE5708A4A91357AB4DA539C764B7D65`, source SHA256 `7FA48850BE78A4938321C0BC89EB74AAB8CF4EC999C896ED30361B00CA3DF64F`; exact candidate 0.2.6, native enabled/disabled cfg, allowlist и installed references совпали. Owned QA copy verified/scratch removed; `EditorLaunched=false`, `InstallationModified=false`, `Rollback=not-required`. Во время dry-run Steam-процессов было не ровно одно (`steam-not-unique`): подготовка теперь допускает этот **только launch-related** blocker, а сам live gate, проверка занятого редактора, временная замена и rollback **не ослаблены**. Новый live A/B не запускался; live receipt и количественные значения пока отсутствуют.

**Предел дополнительного охвата по уже полученным stock evidence, без нового inventory:** [49158654665](https://github.com/Sir-Modak/DDOptimizer/actions/runs/49158654665) ранее подтвердил 12 записей verified stock backgrounds из depot 1695440; текущий allowlist охватывает первые 8. Остальные четыре: 3×3840×2160 и 1×3598×2024; расчёт полный RGB24 mip chain даёт *условные* дополнительные 128658465 байт = **122.698 МиБ logical** (не измеренная экономия Private/WS). Их реальная native RGB24/LoadedSprite/alias/alpha eligibility и наличие именно в matched workload не подтверждены. Поэтому расширять необратимый продуктовый Apply без проверки не стали; обе arms должны сначала доказать чистую пользу текущих восьми. Восстановление source stock.tsv с pinned SHA либо проверка новых instance — только при наличии безопасного сценария, без повторного общего depot parser.

**Оставшийся gate:** один новый явно разрешённый owned enabled/disabled A/B на DESKTOP-CR6BKMP по подготовленному pin `[tex-prod-qa:49262357957:721100F3E1FDA3DCBA8EF5B0D0F517B3EDE5708A4A91357AB4DA539C764B7D65:E3CF84257F66A8A9C603400A9712CA18F893889304644E627BB914F9124CF033]`, с временной конфигурацией/собственной DLL и штатным rollback 0.2.5. Live только при `steam-not-unique` resolved по штатному preflight и безопасных write-set/recovery guards; без forced focus и пользовательских файлов. После A/B сравнить согласованные окна, full-load/peak/processing duration, выбрать при наличии оснований адресное исправление runtime и отдельно решать 4 stock расширения. Save/reopen и native source refresh/replacement/duplicate по owned копии остаются непроверенными, поэтому RELEASE NOT ACCEPTED. Никакого merge/release и изменения публичной 0.2.5.


## Live-допуск владельца: текущий запуск

Владелец в чате явно разрешил подготовленные **два controlled owned запуска DD (enabled/disabled)** на `DESKTOP-CR6BKMP` с временной заменой собственной runtime DLL/config, pin `[tex-prod-qa:49262357957:721100F3E1FDA3DCBA8EF5B0D0F517B3EDE5708A4A91357AB4DA539C764B7D65:E3CF84257F66A8A9C603400A9712CA18F893889304644E627BB914F9124CF033]`, с preflight, backup, fail-closed и rollback 0.2.5. Разрешение **не** расширяет область QA на личные сохранения, внешний импорт, forced focus, release или merge. Это запись допуска, а не утверждение об исполнении: фактические receipts и измерения фиксируются отдельно после GitHub Actions.

**Попытка live №49270058945:** read-only preflight заблокировал выполнение на `steam-not-unique` (`Stage=guards`, `EditorLaunched=false`, `InstallationModified=false`, `Rollback=not-required`, Issues=[]); runtime/config не заменялись. Причина — число процессов Steam в текущей интерактивной сессии отлично от одного, не дефект texture runtime. Следующий read-only preflight уточняет count, без вмешательства в процессы пользователя. Новый A/B не выполнен.

**Адресный live 49270394982 (14.12.2026), после разрешения:** prerequisite Steam (ранее SteamCount=0) был запущен через штатный `steam.exe -silent`, native preflight пропустил. Выполнен **один owned enabled запуск** реального runtime 0.2.6. Original publication observer зарегистрировал восемь `stock-01..08`, но на границе native cache `manifest-count=855` вместо ранее наблюдавшихся 845, а строгий selector нашёл только **7/8 eligible**; он корректно прервал сценарий `registered-InvalidOperationException`, без memory window и без disabled arm. Core 5+1, badge 6/6, native logs 0/0/0; короткие PSAPI phase точки сохранены в первичном [run 49270394982](https://github.com/Sir-Modak/DDOptimizer/actions/runs/49270394982), но чистой экономии ещё нет. `TEX_PRODUCT_ACCEPTANCE=INCOMPLETE`; `EditorLaunched=true`, `InstallationModified=true`, **`Rollback=restored-025-runtime-cfg-preset`**, Issues=[]; owned process exited, probe removed, scratch removed, reference unchanged. **Не считать это доказанным дефектом или экономией продукта.**

Проверка причины: порог `Registered>=845` мог завершаться раньше фактического native catalog settle при 855 записанных assets. Для одной адресной проверки QA добавлена ограниченная пауза публикации 3 с **до** отбора и failure-only классификация `eligibility-debug` (ID/reason, без путей и личных данных); порог 8/8 и product guards **не ослаблены**. Новый observer [compile/dry-run 49270725167](https://github.com/Sir-Modak/DDOptimizer/actions/runs/49270725167) — PASS, 0 compiler errors; SHA256 `F9C8DFCCEC054C63EB175E28DE9C52BA681882E2DED819621E11BBB58DD13D60`. Конфигурации и core candidate прежние, no editor launch/install change в dry-run. Следующий запуск — **единственная адресная повторная попытка уже разрешённого A/B**; если 8/8 не подтверждены или нет сопоставимых окон, дальнейшие live повторы без новой оценки не проводить.


### Итог адресного повтора и следующий допустимый шаг

[Live 49270895055](https://github.com/Sir-Modak/DDOptimizer/actions/runs/49270895055), revision `5fe053196e3e2bbcf510aa3bded00283c76e48bd`: фактически выполнен **второй owned enabled запуск**; `TEX_LIVE_RECEIPT=blocked`, `eligible=7`, `manifest-count=855`. Исправление одной только задержкой публикации не помогло. Непосредственная failure-only диагностика обнаружила **две записи stock-01 с одинаковым полным путём** в native cache (`stock-01 duplicate-registered-path`), остальные семь — `selector-unclassified` (в данном контексте селектор их принял). На этой границе probe аварийно завершался **до** memory window, по ошибке требуя единственную запись каталога, хотя реальный runtime применяет identity/alias guards к объектам. Из текущих receipts неизвестно, являются ли две записи одной объектной ссылкой под разными тегами либо разными владельцами; не подменять эти случаи. Core 5+1, badge 6/6, native logs 0/0/0; `EditorLaunched=true`, `InstallationModified=true`, `Rollback=restored-025-runtime-cfg-preset`, Issues=[]; owned process exited, own probe removed, scratch removed и reference unchanged. **Disabled arm не запускался. Никакой чистой экономии нового runtime не доказано.**

В исходнике QA устранено ложное равенство *одна запись каталога = один владелец*: `UniqueOwners` сворачивает **только побайтово ту же object reference**, но если путь относится к двум разным владельцам, остаётся `eligible<8` и fail-closed; runtime 0.2.6 **не менялся**. В receipts добавлен bounded `cache-multiplicity` (ID, число записей, число разных object reference), без логирования личных путей. Добавлены диагностические причины при полном отказе. **[Dry-run 49271331974](https://github.com/Sir-Modak/DDOptimizer/actions/runs/49271331974)**: compile probe PASS без ошибок, 5 исторических CS0618 warnings; `TEX_PRODUCT_ACCEPTANCE=prepared`, `EditorLaunched=false`, `InstallationModified=false`, Issues=[], exact original 0.2.5 intact. Новый observer SHA256 `4F02EB5674ECF7E698442100175BBAE7C8FC2C7754EE7043D65665887252DB7D`, source SHA256 `A15E9598D3E8935D06DF6999DECC0B77C17CDA70CA24CD5A6B4D527747707911`, PreparedQA `49271331974`; runtime candidate SHA остаётся `E3CF84257F66A8A9C603400A9712CA18F893889304644E627BB914F9124CF033`.

Согласованные владельцем два owned запуска из этой серии **исчерпаны двумя enabled попытками, один из них адресный повтор**, оба остановлены штатным guard. **Никаких следующих live запусков до отдельного допуска на полноценный новый A/B.** Подготовленный pin `[tex-prod-qa:49271331974:4F02EB5674ECF7E698442100175BBAE7C8FC2C7754EE7043D65665887252DB7D:E3CF84257F66A8A9C603400A9712CA18F893889304644E627BB914F9124CF033]`. Для следующего допуска тот же controlled enabled/disabled сценарий, safety preflight и rollback 0.2.5; прежние memory/functional и save/reopen gates не изменены. 0.2.6 не выпускать.


## Подготовка после §0А — 15.12.2026 (без нового live допуска)

**Итог: BUILD / OFFLINE FIXTURES / CHECK-ONLY PASS; LIVE NOT RUN; MEMORY INCONCLUSIVE; RELEASE NOT ACCEPTED.** Ветка `experiment/static-texture-memory`. Исходный checkpoint `bbba61504fd85ea2c5aa230c3cd235a224169a3b`; компиляция на исходниках `55b21461d400785030d387859cc1c6a7e17c175c`, безопасная подготовка observer на `32ce6a598ce59feb5c73451ada502023224fb603`. Новую публичную версию, merge и изменение принятой 0.2.5 не выполняли.

### Причина и адресные изменения

- Сверены сохранённые первичные native IL/метаданные `OpenFileHandler.LoadAllFromCache` и `CreateOrUpdateLoadedSprite` из [binding run 49168852744](https://github.com/Sir-Modak/DDOptimizer/actions/runs/49168852744) с `tests/TexProdProbe.cs` и `src/StaticTexturePatch.cs`. Native cache перечисляет значения `loadedSprites` (словарь `tag → LoadedSprite`) наряду с другими категориями. Две записи одного пути могут оказаться **одной** ссылкой на owner под двумя тегами либо **разными** owner: предыдущее live доказало только совпадение пути, не object identity.
- QA селектор оставлен fail-closed: повтор одной и той же CLR-ссылки считается одним owner; два различных owner с одинаковым stock path не дают 8/8. `UniqueReferences` покрыт отдельными identity-regressions. Отбор начинается после стабильного native fingerprint (три последовательные секундные проверки) и отсутствия pending catalog work; числа 845 и 855 не считаются точным инвариантом. Добавлены bounded сигналы `native-settle`, `stock-owner-shape` (entries/distinct owners/distinct Texture2D references для всех восьми ID), `stock-stamp`. Они читаются в обеих arms, но не публикуют пути или пиксели. Для сопоставимости требуются совпадающие manifest, count, shape, stock stamp, готовность и чистое окно перед GPU readback/GC; прежние memory plateau/focus guards сохранены.
- Выявлен и закрыт конкретный **product runtime** пробел безопасности: `StaticTexturePatch.Apply` уже отклонял alias того же `Texture2D`, но не исключал **два различных native owner одного stock path с разными Texture2D**. Теперь через `StaticTexturePolicy.DifferentOwnerSameSource` этот случай приводит к `CountSkip` без `Apply`; дублирование той же owner reference не блокируется. Добавлены адресные regressions (same-reference, distinct-owner, регистронезависимый путь, другие пути, null). Результат подтверждён fixtures/компиляцией, **не новым live наблюдением**.
- Подготовка exact new candidate разрешает отдельный `[tex-prod-build-pin:RUN:SHA]` в существующем workflow для `-CheckOnly` и будущего отдельно разрешённого `-Live`. Старые pin для прежней DLL не используются как подтверждение нового runtime. Самопроизвольных live вызовов не было.

### Первичные evidence — Windows self-hosted runner `ddoptimizer`

**Build [49405735535](https://github.com/Sir-Modak/DDOptimizer/actions/runs/49405735535), job `152067300737`: success.** Фактическая строка `TEX_PRODUCT_BUILD`:

```json
{"Revision":"55b21461d400785030d387859cc1c6a7e17c175c","Status":"candidate-built","EditorLaunched":false,"InstallationModified":false,"Stage":"complete","Fixture":"TEX_PRODUCT_FIXTURE_PASS 84","RuntimeSHA256":"E002ECCA5B995FE05C6A2DA83052497C95A487DD83087F29786E97EE50099E7D","SetupSHA256":"EA914DE557AB1BCE61593BF8EEA96BCACD188DBC196FA91D1B894C18FE70AC57","FixtureInstall":"PASS","PackageSHA256":"91377BFC08412FE9F0E7AE208BBF52B829F31FBBD19E2916D7CCA761F64D150B","PreparedRun":"49405735535"}
```

Также в том же job: `DDO026_CLEAN_INSTALL_UNINSTALL=PASS`, `DDO026_PUBLIC_PREDECESSOR_UPGRADE=PASS`. Внутренний кандидат собран заново из исправленного source, поэтому его SHA **отличается** от исторического 0.2.6. Артефакт workflow имеет ограниченное GitHub retention; исходники и описанные SHA сохранены в ветке.

**Первый compile observer [49405964817](https://github.com/Sir-Modak/DDOptimizer/actions/runs/49405964817), job `152068116340`: failure** `CS0411/CS1061`: QA-выражение вызывало `Asset` на `LoadedFile`. Исправлено адресно через `owners.OfType<LoadedSprite>()`, без смены product runtime и без ослабления тестов.

**Повторная безопасная подготовка [49406109125](https://github.com/Sir-Modak/DDOptimizer/actions/runs/49406109125), job `152068620930`: success**, revision `32ce6a598ce59feb5c73451ada502023224fb603`. Фактические receipts (сокращены исключительно до неперсональных значений):

```text
TEX_LIVE_RECEIPT Status=prepared; Stage=complete; PreparedRun=49406109125; Mode=enabled; Requested=false; ProbeInstalled=false; OwnedProcess=false; RuntimeChanged=false; OwnedCopyVerified=true; ScratchRemoved=true; Issues=[]; LiveBlockers=[steam-not-unique]
TEX_PRODUCT_ACCEPTANCE Status=prepared; Stage=complete; CandidateRun=49405735535; RuntimeSHA256=E002ECCA5B995FE05C6A2DA83052497C95A487DD83087F29786E97EE50099E7D; EditorLaunched=false; InstallationModified=false; Rollback=not-required; Issues=[]; CacheIdentityFixture=TEX_POLICY_PASS 31; PreparedQA=49406109125
```

Compiled observer: SHA256 `235A94E7572118401492FE3BD48872863B6BB0939E0B3935C6E5A11F53E3A122`, source SHA256 `BCE48B0B076D28371E4A4E9CD32A888542AE134DBE443CA7B68B4D9C6EC950F6`, policy SHA256 `EEF1258F6ECA838840C6BBF55992CC79057AF62B99F09BFCF579BC9D6498010C`. Compiler: 0 errors, 5 исторических `CS0618` warnings. Prepared enabled/disabled config hashes не менялись: `759753A346DB183D29D76951903BCEA955EE7EA2D0DD40B694D5799ED812A5B2` / `539F8B1AFCADEB3D4124FFFC6B5256C1C60FF5422FDEED4A7D54AB1240460C2A`. Служебная owned reference copy проверена и удалена; личная установка не менялась. `steam-not-unique` — live-preflight blocker, допускаемый только в offline подготовке; его не обходить в live.

### Точный следующий live gate — НЕ РАЗРЕШЁН

Для *новой* пары owned enabled/disabled необходимо **отдельное явное разрешение владельца** с двумя независимыми pin:

```text
[tex-prod-qa:49406109125:235A94E7572118401492FE3BD48872863B6BB0939E0B3935C6E5A11F53E3A122:E002ECCA5B995FE05C6A2DA83052497C95A487DD83087F29786E97EE50099E7D]
[tex-prod-build-pin:49405735535:E002ECCA5B995FE05C6A2DA83052497C95A487DD83087F29786E97EE50099E7D]
```

При разрешении — только `DESKTOP-CR6BKMP`, native preflight, owned reference, временная собственная DLL/config, **два** controlled запуска, без forced focus/закрытия чужих процессов; затем штатный rollback 0.2.5. Разделить functional PASS, сопоставимый quantitative A/B и исторический PoC. До такого испытания не подтверждены runtime-эффект в MiB, новая корректность работы при `stock-01` duplicate, полный save/reopen, native source refresh/replacement/duplicate. **RELEASE NO-GO.**

## Live §0А — 49413069938 (2026-12-14 UTC)

**INCOMPLETE / RELEASE NO-GO.** [Run](https://github.com/Sir-Modak/DDOptimizer/actions/runs/49413069938), job 152093308688. Разрешённая пара остановлена на enabled: native-settle timeout до отбора восьми owner и до количественного окна. Disabled не запускался. Причина таймаута не установлена: gate одновременно требует стабильный fingerprint и Pending()==0, а receipt не различает эти условия. Нельзя считать это доказательством регрессии product runtime либо отсутствия эффекта. Нельзя повторно запускать прежнюю конфигурацию без устранения причины и безопасной подготовки. Steam был запущен silent как prerequisite; job cleanup завершил созданные job процессы Steam. Owned editor exited, probe/scratch removed; outer rollback restored-025-runtime-cfg-preset. Первичные строки job (без персональных путей):

```text
TEX_LIVE_RECEIPT {"Schema":1,"Status":"blocked","Stage":"observe","Revision":"2910670eeb93d630767ab002ce5fe500ae5c580b","PreparedRun":"49406109125","Mode":"enabled","Requested":true,"ProbeInstalled":true,"ProbeRemoved":true,"OwnedProcess":true,"Exited":true,"RuntimeChanged":false,"ProfileRollback":"not-claimed","GpuCounters":{},"Signals":{"features":"1 1 1 1 1 1","badge":"6 6 60","native-settle":"timeout","phase-pre-load":"4.6319 855412736 579538944 579543040","log-counts":"0 0 0","error":"native-settle-TimeoutException","quit-accepted":"native-force-quit"},"Issues":[],"AllowlistSHA256":"60B0F2B03151D81299D2D46C5271A37FABE69CBC8742E4D33A726AF01415DBC8","ProbeSHA256":"235A94E7572118401492FE3BD48872863B6BB0939E0B3935C6E5A11F53E3A122","SourceSHA256":"BCE48B0B076D28371E4A4E9CD32A888542AE134DBE443CA7B68B4D9C6EC950F6","PolicySHA256":"EEF1258F6ECA838840C6BBF55992CC79057AF62B99F09BFCF579BC9D6498010C","GameSHA256":"A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A","RuntimeSHA256":"E002ECCA5B995FE05C6A2DA83052497C95A487DD83087F29786E97EE50099E7D","ReferenceSHA256":"50EDB829929720E67F6016151EBFCDC47F995BC6B7BE0F94645C75161369B702","WorkloadSHA256":"F0B0A8313DFD01DC29616C842C62F9175E4BC91470334CC28DA6A878A30DEE63","JournalBeforeSHA256":"C9E8A5E0761A141954AEC093B967893F017F9CA6E872EE834B4748C7CADE1AF9","CfgBeforeSHA256":"759753A346DB183D29D76951903BCEA955EE7EA2D0DD40B694D5799ED812A5B2","PresetTransactionBeforeSHA256":"3B9D94495EF19A331C9D3F2464A281B9718DA5DB0364947B493DE1DDBEBF0186","OwnedCopyVerified":true,"FailureLine":217,"Reason":"tex-product-functional-incomplete","ExitCode":0,"RuntimeUnchanged":true,"JournalUnchanged":true,"LoaderUnchanged":true,"PresetTransactionUnchanged":true,"CfgByteIdentical":true,"CfgEffectiveUnchanged":true,"ReferenceUnchanged":true,"RecoveryClear":true,"ScratchRemoved":true}
TEX_PRODUCT_ACCEPTANCE {"Status":"incomplete","Stage":"arm-enabled","Revision":"2910670eeb93d630767ab002ce5fe500ae5c580b","CandidateRun":"49405735535","RuntimeSHA256":"E002ECCA5B995FE05C6A2DA83052497C95A487DD83087F29786E97EE50099E7D","EditorLaunched":true,"InstallationModified":true,"Rollback":"restored-025-runtime-cfg-preset","Issues":[],"LiveBlockers":[],"Reason":"tex-live-incomplete","FailureLine":287}
```
