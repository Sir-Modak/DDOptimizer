# CAT-V1 — результат обязательного feasibility gate

Дата: 13.12.2026. Ветка: `catalog/virtualization-prototype`.
Проверенная исходная ревизия: `10bb9de86b80591d08a6e4c8e03d4d587bd8b403`.
Основание: [CAT-V1](CHAT_DEVELOPER_TASK_CATALOG_V1_RU.md), разделы 3, 6, 7 и [AGENTS](../AGENTS.md).

**Решение разработчика: STOP / NO-GO для перехода к реализации в текущих условиях.** A1 частично подтверждён архивным IL и существующим runtime; A2 не выполнен, A3 не подтверждён. Это отказ в допуске к реализации по заданному gate, а не доказательство бесполезности или принципиальной невозможности виртуализации. Новая DLL не создана.

## A1. Адресная проверка контракта

Прочитаны первичные статические evidence [46906685460](research/46906685460.json), [46907922994](research/46907922994.json), [46912965138](research/46912965138.json), их [карта R1](research/R1_ARCHITECTURE_RU.md) и текущие [CatalogTexturePatch](../src/CatalogTexturePatch.cs), [CatalogLayoutPatch](../src/CatalogLayoutPatch.cs).

Архивный источник: Steam AppID 1694430, BuildID 26266074, Unity 6000.3.6f1, Mono AMD64, Assembly-CSharp SHA256 A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A. Hashes Unity CoreModule/VideoModule/UI и loader в существующем [CompatibilityGate](../src/CompatibilityGate.cs) — прежние baseline pins, не новый замер текущей установленной копии. Свежая проверка на Windows не выполнялась. Не приписывать старым метаданным текущую identity.

В архивном IL подтверждены следующие методы (все void, кроме SetupDragable, возвращающего GameObject; имена типов сокращены в таблице):

| Метод и параметры | IL bytes | IL SHA256 |
| --- | ---: | --- |
| LoadedFilesVisualizer.CreateDragable(LoadedFile, LoadedFilesPanel) | 172 | 08B5505A1B7CE35C9FCFA0B8B8E01105E11D9C422635AE1D9231815CF60D1485 |
| LoadedFilesVisualizer.OnLoadedFileCreated(LoadedFile, OpenableType) | 200 | F2BA332D6939AF18478D45BA40F9CB6308F9BB52D72D0740A26567C5EC08FFA5 |
| LoadedFilesVisualizer.SetupDragable(Sprite, GameObject) | 79 | EB07CAE2547A2750CD852F6A313DA617A3B247C00F7033C42FE3DFE2C9057352 |
| LoadedFilesPanel.AddDragable(LoadedFile, GameObject) | 31 | 9C7279458F238A454732660E3D7CC60CC1949DAEB1E7CFFCBBC3300563776C5A |
| DragableLoadedFile.set_LoadedFile(LoadedFile) | 102 | B82A74B8A175FAE1B191B2C7D585E37DF28C1EC1B6980A5E72A7EE99395CBC48 |
| DragableLoadedFile.OnRefresh() | 56 | B5E0E40C8C6193E98895EFA3F693AC1160C24D76EB79E93603275D3AF7F3CA28 |
| HoverMouseMenu.SetOverlay() | 83 | 550C57C9DCE11B2368A93E7EE0594A2ACF63BE4FEB26F4E087E1DC83B88FD9A2 |

Конкретные выводы:
- CreateDragable: IL_0010 Instantiate itemPrefab; IL_0019 AddDragable; IL_003E SetupDragable; IL_004A set_LoadedFile; IL_0056 set_SiblingImageGO; IL_005D set_TopLevelGameObject; IL_0068 SetSearchBar; затем обновление текста/имени и масштаба. SetupDragable отдельно инстанцирует объект. Семь статических входящих вызовов CreateDragable находятся в OnLoadedFileCreated. Это доказывает аллокацию при вызове, не количество постоянно живых строк.
- AddDragable: IL_0002 get_Tag, IL_0007 GetHeaderOfTag, IL_0014 get_ItemsParent, IL_0019 SetParent. Нативное представление группируется по CollapsibleHeader; предположение о единственном плоском content/grid необоснованно. Требуется знать раскрытие групп, порядок, вложенные layout и фильтрацию; произвольная высота N * cellHeight не является эквивалентной заменой.
- set_LoadedFile снимает OnRefresh со старого refreshed (IL_0020 Delegate.Remove), записывает loadedFile (IL_0031), подписывает новый (IL_0056 Delegate.Combine). Это частичный контракт перепривязки, не полная очистка row state. OnRefresh обновляет image и siblingsImage и запрашивает layout для parentRectTransform.
- HoverMouseMenu.SetOverlay хранит прямую ссылку TempLoaded на DragableLoadedFile; IL_002D читает LoadedFile, IL_0037 вызывает CreateProp. При смене ресурса в живой строке между выбором и действием возможен выбор не того ресурса. Это конкретная гипотеза регрессии, не наблюдавшийся дефект. Нужна проверенная граница сброса/блокировки hover/context; одного drag lock недостаточно.
- CatalogTexturePatch перехватывает setter через Detach/Attach, sibling setter через AttachSibling, OnBeginDrag через BeforeDrag. Detach удаляет WeakReference к строке из старого Preview.Rows и заменяет owned sprite; Attach регистрирует видео и обновляет обе Image. Tick проверяет фактическое ReferenceEquals(row.LoadedFile, owner) и пересечение viewport. Это полезные существующие hooks, но они не доказывают отсутствие устаревших native search/context references при reuse. CatalogLayoutPatch хранит Pending по Component, переносит layout в MarkLayoutForRebuild и Flush перед drag; смена parent/header должна сохранять это условие.
- Полный контракт GetHeaderOfTag, SetSearchBar, фильтра/порядка, уничтожения, внешних ссылок, BeginDrag/EndDrag/Drop/Cancel и атомарного восстановления строк не сертифицирован. Точный target ScrollRect/content, типы layout, размеры ячеек, padding/spacing, колонки, live/visible counts неизвестны. A1 = partial archival evidence, не PASS.

## A2. Исходная нагрузка

Переиспользованы [P6](P6_ACCEPTANCE_REPORT_RU.md) и [P5.1](P5_1_RESIDUAL_REPORT_RU.md). Исторический [run 47925282283](https://github.com/Sir-Modak/DDOptimizer/actions/runs/47925282283), artifact 16107338625: 845 элементов в manifest (675 видео, 124 изображения, остальные иные типы), два цикла scroll/evict/regenerate, catalog CPU median 11.945% всех logical CPU, Private commit 5417.97 MiB, WS 2322.52 MiB, dedicated 3508.16 MiB, shared 318.83 MiB. Это прежний 0.2.0 runtime 00569D1E…, не A1-arm CAT-V1 на 0.2.5. Manifest ресурсов не равен числу DragableLoadedFile под одним content.

P5.1 наблюдал другой manifest (855, 683 video, 126 sprite); 104 layout calls/104 queued/0 forced — счётчики патча, не полное число native layout rebuilds или их стоимость. Прежний отчёт явно не атрибутирует UI CPU. Не смешивать 855 и 845, не выводить из них размер пула или эффект.

Свежие total/active/live/visible rows, creation/destruction, layout rebuild count/time, CPU/Private/WS/VRAM, catalog-ready latency, scroll/frame latency, GC allocations и MAD для 0.2.5: **not-measured**. Причина — безопасный путь фактической проверки A3 не установлен. Никаких нулей вместо отсутствующих метрик. Польза виртуализации ещё не доказана.

## A3. Блокирующее ограничение безопасности

Проверен существующий [Windows-P6Reference.ps1](../tests/Windows-P6Reference.ps1): pin 00569D1E… (строка 12), Find-DDInstallation и Assert-ReferenceInstall (97–100), чтение личного cfg и проверка SessionMonitor.Enabled=true (108–116), собственная копия reference (145–172), установка DDScenario.dll в BepInEx/plugins найденной установки (173–186), Steam -applaunch 1694430 (204–213). Исторически этот путь проверял 0.2.0 в установленной игре, не отдельную исполнимую QA-копию DD. Он не подходит неизменённым для A1/B на публичной 0.2.5: другая DLL identity, публичный preset с SessionMonitor=false, отсутствует отдельно доказанный способ запуска candidate без замены личной DLL/config/journal. Guard не ослаблялся.

[P6, раздел 9](P6_ACCEPTANCE_REPORT_RU.md) фиксирует, что даже при проверке принадлежащей QA копии кампании cfg менялся при инициализации BepInEx. [Аудит 0.2.5](CURATOR_AUDIT_0_2_5_USER_STATUS_RU.md) подтверждает live test с rollback, но не независимую QA-среду без замены личной установки. [Windows-StatusReleaseE2E.ps1](../tests/Windows-StatusReleaseE2E.ps1) New-StatusFixture копирует exe и selected managed assemblies для install/upgrade/uninstall fixtures; это не подтверждённая среда полноценного игрового запуска.

[R1](research/R1_ARCHITECTURE_RU.md) и [LocalImport-Preflight](../tools/source-collector/LocalImport-Preflight.ps1) фиксируют shared PlayerPrefs/LocalLow и незакрытый startup-registry-write-set-unverified; отдельная копия файлов Steam не равна изолированному профилю. CAT-V1 не требует внешнего импорта; этот старый blocker не распространяется автоматически на любые безопасные read-only действия, но не позволяет считать копирование установки доказанной изоляцией. Не возобновлять исчерпанный P2 audit. Не обходить guard.

Ветке CAT-V1 на момент проверки не принадлежит ни одного Actions run, существующие маршруты — legacy; новый маршрут сам по себе не создаёт безопасный способ запуска. Не найден подтверждённый практический путь, удовлетворяющий A3 на существующей инфраструктуре. Это результат проверки доступных исходников и прежних evidence, **не** свежий preflight файлов/процессов Windows и **не** утверждение, что такой путь принципиально невозможен. Наличие пригодной независимой QA-среды на ПК не проверено. По §3 A3 отсутствие доказательства требует STOP до editor launch/runtime implementation.

## Решение и минимальная альтернатива

A1 partial; A2 not-run; A3 not-confirmed → §3 STOP. Не создавать CatalogVirtualizationPatch, config flag, comparator или новый workflow; B/5.1/5.2/5.3 не начаты. Offline fixtures, compile, A/B и QA artifact отсутствуют по причине gate, а не PASS. Не открывать другие направления. Runtime/DLL SHA256 candidate: not-created. Сохранена публичная 0.2.5 (source 911c3175299cb5e7e6c36a37a3487520b9d4172d, accepted runtime SHA256 015B7D1BA8EFBFEF73D90D02BD6A0262DC64DB8829AAEAF53D58CE1F30BFDB22).

Если куратор решит, что гипотеза оправдывает продолжение, минимальный следующий допуск — доказать уже существующий независимый QA-путь (без замены личной DLL/config/journal) либо согласовать отдельный ограниченный способ наблюдения обычной 0.2.5 без изменения runtime. Только после доказанного безопасного пути собрать одно структурное измерение целевого каталога по группам и проверить полный native lifecycle/search/hover/drag. Наблюдение baseline само по себе не разрешает реализацию B. Не требовать нового раннера/VM, ручного удержания фокуса, переустановки пользователем или нового общего framework. При отсутствии безопасного пути оставить гипотезу закрытой на текущем gate.

**Передача куратору:** независимо проверить указанные IL, границы A3 и обоснованность STOP; при необходимости предложить конкретный допустимый путь, не принимать частичный A1 за завершённую виртуализацию. В этом цикле выполнены только GitHub read-only проверки и запись этого отчёта. Windows runner не запускался; новый сбор журналов не выполнялся из-за недоказанного практического пути и отсутствия разрешённого CAT-V1 маршрута. Первичные бинарные Actions ZIP не распаковывались. Runtime, installer, preset, stable branches, tag/release и пользовательская установка не изменялись.
