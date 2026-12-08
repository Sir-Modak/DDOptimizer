# C6-F — финальный отчёт ограниченной попытки CPU

Дата: 08.12.2026  
База куратора: `3111b53c163439385c463f3ccc9def5b30878f12`  
Рабочая ветка: `cpu/ddoptimizer-0.3.0`  
Защищённая 0.2.0: `c758d7ccc1eb9d38f15fb72421306f28c504b107` — без изменения.

## Итог

**STOP C6-F: измерительный blocker естественного focus agreement на границе H-блока.**

Работоспособность измерительного пути доказана отдельным валидным контролем 0000, но единственный допущенный новый фактор H не был запущен: два последовательных начала его короткого блока были функционально корректны и полностью очищены, однако оба получили `focus agreement = 0`. Force-focus запрещён ТЗ. После одного адресного повтора невалидного начала блока серия остановлена; дополнительные факторы, маски и CI не запускались.

Это **не NO-GO по H и не NO-GO по CPU-оптимизации вообще**. Для H результат `not-tested / blocked by comparability`. Победителя нет, product integration не выполнялась.

## A. Ремонт QA

Устранены дефекты существующего C6 QA-пути без пересборки product runtime:
- C6 compile переиспользует установленный pinned BepInEx вместо повторной загрузки;
- SDK использует локальный SHA512-проверяемый cache, сеть только при отсутствии cache с bounded timeout;
- C6 errors сохраняют stage/type/action/sanitized message вместо общего `C1 failed`;
- PowerShell AST syntax и entrypoint parameters проверяются до запуска C6 entrypoint;
- cleanup считается успешным только при `CleanupDeferred=false`, exit 0, recovery clear, неизменных runtime/config/reference и фактическом отсутствии owned scratch/permit/adapter;
- сохранённый негативный receipt run 48037804337 правильно классифицирован FAIL;
- generic monitor оставлен контекстным, но не используется как ложный gate короткого C6 VideoProbe.

Успешный compile-only preflight:
- run `48042326160`;
- artifact `16159981185`, `DDOptimizer-C6F-preflight`;
- artifact ZIP SHA256 `1b1c41533e289f1520d1a2729d2d3aeb40b8a7fb8b62c04e0344a9fa037e617c`;
- QA adapter SHA256 `5CC840715D3D07C9F90267F279C494A0752D83BEF441BBFCCA2AB9086E3C727C`;
- editor не запускался;
- cold arms: 0.

## B. Валидный контроль 0000

Run `48042600539`, artifact `16160205720`, ZIP SHA256 `2fe997dfcf952827f25d584174e33a3dbaa71fa2dd1b9a66582aa215f80733d3`.

| Показатель | Фактическое значение |
|---|---:|
| mask | `0000` |
| settled samples | 6 × ~5 s |
| window | 30.0124244 s |
| weighted CPU | 3138.0233 ms/s |
| CPU, 16 LP | 19.61265% |
| camera FPS median | 112.069 |
| Private MiB median | 6592.515 |
| Working Set MiB median | 2861.33 |
| Dedicated VRAM MiB median | 3717.285 |
| Shared VRAM MiB median | 657.6 |
| focus | stable/agreed, focused |
| view/topology | stable |
| eight streams | advancing |
| AVPro backend | MF-MediaEngine-Hardware |
| cleanup | PASS |

Native evidence:
```
DDOPTAVPRO armed configured=0
DDOPTAVPRO open asset=1 original=1 forwarded=1 begin=nonzero
DDOPTAVPRO hap asset=1 original=1 forwarded=1
DDOPTAVPRO open asset=2 original=1 forwarded=1 begin=nonzero
DDOPTAVPRO hap asset=2 original=1 forwarded=1
```

Cleanup: `CleanupDeferred=false`, editor exit 0, adapter removed, owned scratch absent, recovery clear, runtime/config/reference unchanged.

## C. Offline applicability

| Factor | Decision | Фактическая точка | Основание / недостающий факт |
|---|---|---|---|
| L | deferred-not-proven | AVPro BeginOpenSource low-latency bool, 2 fixed H264 | C4 дал только −4.72565% CPU при focus mismatch и −5.1100% camera FPS; ниже KPI, причинность не подтверждена; новый cold budget не тратился |
| H | **admitted** | Native.SetHapNotchLCEnabled bool, 2 fixed H264 | effective=true, exact setter pinned, оба streams H264; не известна steady CPU величина |
| S | deferred-not-proven | Native.SetStereoDetectEnabled | active=true, fallback packing=None, но нет доказанной 2D/stereo semantics/consumer safety |
| D | deferred-not-proven | 6 Unity RT depth D16 | boundary реальный, но нет proof depth/stencil consumer absence, alpha/pixel equivalence и CPU attribution; эффект прежде всего RAM |
| U | inapplicable-proven | presentation copy | на наблюдаемом пути нет доказанного redundant copy/resolve |
| V | deferred-not-proven | invisible presentation work | 3 active cameras и renderer consumers; нет phase-safe multi-camera visibility boundary |
| R | inapplicable-proven | decoder sharing | 8 distinct sources / 8 players |
| C | deferred-not-proven | CatalogTexturePatch.Tick | managed path известен, но нет измеренной relevant catalog CPU attribution |
| M | deferred-not-proven | native/media active work | lifecycle уже закрывает media на static; не доказана избыточная активная работа |

Конечный admit до серии: **только H**.

## D. Ограниченная H-серия

План короткого блока: `0000 → 0010 → 0000`.

### Попытка 1

Run `48043517457`, artifact `16160063317`, ZIP SHA256 `734fced948f2aa00bcc4ddbaf6af35f7f33371de4e33a40a4967155ba5f82674`.

Первый boundary-control `0000`:
- functional/native forwarding: PASS;
- six settled samples: PASS;
- cleanup: PASS;
- CPU 3538.4951 ms/s;
- FPS median 113.944;
- `p4-window = 0 1 1 1 1 1 31.507 3550 0.035 31 1 1`.

Первый `0` = focus agreement false; второй `1` = focus в начале окна. Arm **inconclusive**, численно не сравнивается. H `0010` не запускался.

### Один адресный повтор невалидной границы

Run `48044126372`, artifact `16159303003`, ZIP SHA256 `c72333c88ab99c296317a8ba2981250d1cb2a599b7e51ebd38d9038905b336ca`.

Повторный boundary-control `0000`:
- functional/native forwarding: PASS;
- six settled samples: PASS;
- cleanup: PASS;
- CPU 3500.0714 ms/s;
- FPS median 81.039;
- `p4-window = 0 0 1 1 1 1 33.298 2780 0.220 33 2 2`.

Focus agreement снова false; окно уже начиналось unfocused. Arm **inconclusive**. По C6-F дальнейшая серия не расширялась, force-focus не применялся, H `0010` снова не запускался.

## E. Матрица фактического результата

| Factor / mask | Status | Raw evidence | Native flags | CPU/FPS/RAM/VRAM | Comparability | Decision |
|---|---|---|---|---|---|---|
| control 0000 | measured | run 48042600539 / ZIP `2fe997…33d3` | L=1, H=1 forwarded on assets 1/2 | 3138.023 ms/s; 112.069 FPS; 6592.515 / 2861.33 / 3717.285 / 657.6 MiB | PASS | valid baseline |
| boundary 0000 #1 | measured but invalid | run 48043517457 / ZIP `734fce…2674` | L=1, H=1 | 3538.495 ms/s; 113.944 FPS | FAIL: focus agreement=0 | excluded |
| boundary 0000 #2 | measured but invalid | run 48044126372 / ZIP `c72333…36ca` | L=1, H=1 | 3500.071 ms/s; 81.039 FPS | FAIL: focus agreement=0 | excluded |
| H 0010 | not executed | — | — | — | — | not-tested; blocked before candidate arm |
| L 1000 | not executed in C6-F | C4 historical only | historical forwarding verified | historical −4.72565% CPU, −5.1100% FPS with focus mismatch | historical comparison inconclusive | deferred |
| 1010 | not executed | — | — | — | — | not-tested |

Frame-interval P95 for C6-F remains `not-tested`; это не трактуется как PASS.

## Installation/source integrity

Каждый завершённый cold arm сохранил:
- Runtime `00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36`;
- Config `981F9A38D4F3896EDF7C8965058B50227A6587B8FC1FD3F389A699789038E0A1`;
- Journal `573F04B7CF23F2B0F8C6859F671D3D043A5224A87FBA2CE44AD1F6407B64E3D2`;
- Game `A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A`;
- AVPro managed `54BE3F29182EBA34D30D945D71CD39F32AC4233A725F2F2174A1E9F9E1452D23`;
- AVPro native `9F030822D810FB2C771FE5935A5494F310C32789ECA8C55DB80B51B611CF5464`;
- reference/workload pins без изменения.

Product runtime не пересобирался и не переустанавливался. Личная campaign/config не заменялись. Protected 0.2.0 не менялась.

## Стоимость C6-F

- workflow runs C6-F: 7;
- фактических Windows runner jobs: 6;
- cold arms: **3 / 12**;
- фактически исполненных уникальных масок: **1 / 8** (`0000`);
- `0010` не запускалась;
- product integration: 0.

## Решение

Победителя и shortlist нет. Product patch не предлагается, поскольку единственный admitted новый фактор H не получил сопоставимого candidate arm.

**C6-F закрыт как STOP / measurement blocker under natural-focus constraint.**  
Не утверждать, что H неэффективен; не утверждать общий NO-GO CPU. Возобновление CPU-направления 0.3.0 требует отдельного нового основания/решения куратора или владельца; автоматического следующего этапа нет.
