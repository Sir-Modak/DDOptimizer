# DDOptimizer 0.2.1 — developer evidence receipt

Дата: 08.12.2026  
Рабочая ветка: `release/ddoptimizer-0.2.1-status`  
Протестированный source HEAD: `95b4f2446c278c2898913454a9b826990425fc6e`  
Workflow run: `48105507299`  
Job: `147616026167 / status_release`  
Итог CI: `success`

## Собственные артефакты

### Runtime artifact
- GitHub Actions artifact: `16187604380 / DDOptimizer-0.2.1-status-runtime`
- artifact ZIP SHA256: `076619C719BBDED03B7F66710F499C76FD7262C17ACFBF8F8F909C2DC717131C`
- `DDOptimizer.dll` SHA256: `B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289`
- version: `0.2.1`
- reproducible builds: `MatchingBuilds = 2`
- build SDK: `8.0.416`
- bundled BepInEx archive pin: `F881201B79DA03E513BF97CDF39607FFA7F9E0D31A519B1AEECA8EB60F8309E7`

### GUI installer artifact
- GitHub Actions artifact: `16188098333 / DDOptimizer-0.2.1-GUI-Setup`
- artifact ZIP SHA256: `3C20464D4989A42EAA4A120AF050A8936BD25ABE5AF31564DE5E4F32B6539DBA`
- inner user package `DDOptimizer-0.2.1-GUI-Setup.zip` SHA256:
  `F5C717C66E066384B084CB39F7D835FE0A98981FA5E10B2630C09282D76D56AB`
- `DDOptimizer-Setup.exe` SHA256:
  `B646A417C06AB2284B58AA7C8BC9CE0EA255090F2FE799A5DAFEB6B8C7D16C5B`
- inner package members checked exactly:
  - `DDOptimizer-Setup.exe`
  - `BepInEx_win_x64_5.4.23.4.zip`
  - `README.txt`
  - `SHA256.txt`
- ZIP CRC check: PASS.

## Acceptance evidence

1. **Build/compile всех затронутых компонентов — PASS.**
   - policy fixtures compiled and executed;
   - runtime built reproducibly twice;
   - GUI installer compiled and self-tested.

2. **Известная Steam-папка — PASS (installer fixture/E2E).**
   - `steam-supported` => install PASS.

3. **Технически распознаваемая копия вне Steam — PASS (installer fixture/E2E).**
   - `nonsteam-supported`, Unicode/spaces => PASS.

4. **BuildID/hash чужой DD не являются глобальным запретом — PASS (installer/runtime policy tests).**
   - wrong Steam BuildID => install PASS;
   - changed Assembly-CSharp hash => install PASS;
   - post-update reinstall => PASS.
   - Глобальный runtime hash gate чужих DD/Unity assemblies убран; конкретные patch guards сохранены.

5. **Неполная/невалидная папка DD — PASS.**
   - missing exe / Assembly-CSharp / VideoModule => reject.

6. **Повреждённый собственный payload/BepInEx — PASS.**
   - `STATUS_BEPINEX_TAMPER_REJECTED=PASS`.

7. **Фактические runtime bindings — PASS без запуска Unity player.**
   - `STATUS_REAL_BINDINGS=PASS`;
   - проверены фактические DD/Unity metadata, исходные IL boundaries и Harmony/transpiler bindings;
   - в логах: `Verified all lazy reflection bindings and the normalized Harmony instruction guards without a Unity player.`

8. **Все пять оптимизаций фактически активны в работающем DD — PASS (live acceptance).**
   - live run: `48125931084 / status_live_acceptance`, conclusion `success`;
   - exact runtime: `B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289`;
   - receipt: `Features = "1 1 1 1 1"`;
   - update выполнен точным автономным Setup, `SetupExitCode = 0`.

9. **Изоляция несовместимой точки/минимальной группы — PASS на targeted model/unit fixture.**
   - `PASS thumbnail minimal-group fallback policy`.
   - Реальная несовместимая сторонняя сборка DD не запускалась.

10. **Status lifecycle `menu -> editor -> player output -> menu` — PASS фактическим запуском DD.**
    - main menu до перехода: `true=4 false=0 eligible=2 rendered=2 active=1`;
    - editor: `true=0 false=696 eligible=0 rendered=0 active=0`;
    - player output: `true=0 false=996 eligible=0 rendered=0 active=0 shown=1 displays=1`;
    - возврат в menu: `true=4 false=2 eligible=2 rendered=2 active=1`;
    - player output считался открытым только после подтверждения штатного `MultiWindow.ProjectWindow()` и реального top-level окна `Dynamic Dungeon Player` того же PID.

11. **Badge не протекает из main menu в editor/player output — PASS фактическим запуском DD.**
    - в editor и player output `true=0`, `eligible=0`, `rendered=0`, `active=0`;
    - после возврата в menu badge снова подтверждён как `active=1`;
    - отдельные состояния Unsupported/Partial/Error не форсировались в живом DD; их fail-closed поведение остаётся покрыто unit/policy fixtures.

12. **Uninstall/rollback ownership — PASS в isolated E2E и live rollback.**
    - clean install/uninstall: `STATUS_LOCAL_CLEAN_E2E=PASS`;
    - post-DD-update reinstall/remove: `STATUS_LOCAL_POST_UPDATE_E2E=PASS`;
    - upgrade accepted 0.2.0 -> 0.2.1 -> remove/restore:
      `STATUS_LOCAL_UPGRADE_E2E=PASS`;
    - exact predecessor `7ACC140845D4C52BA750E5ADFAA8A1590445780D175A4086D29CE5219A75B811` -> финальный 0.2.1:
      `STATUS_LOCAL_UPGRADE_021_PREDECESSOR_E2E=PASS`;
    - installer E2E не меняет реальную Windows registration/manager:
      `STATUS_LOCAL_REGISTRATION_ISOLATION=PASS`;
    - live acceptance после полного доказательства вернул личную установку к исходному `7ACC...B811`:
      `Rollback = restored-original-0.2.1`, probe удалён, config и preset transaction сохранены;
    - источник 0.2.0: accepted package SHA256
      `9B6E94C732A198F838520F0139C7FD2533BE2757725E041F31371BEACC69585C`,
      runtime SHA256
      `00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36`.

13. **Update-source foundation — PASS unit/offline.**
    - GitHub Releases + direct URL source model;
    - manifest parser;
    - package SHA256 verifier;
    - explicit-action/prerelease-opt-in policy;
    - обычный runtime не содержит сетевого updater.

## Installer matrix

`MATRIX_RESULT=PASS;COUNT=15`.

В том числе:
- Steam supported;
- non-Steam supported;
- Unicode/spaces;
- repeat install;
- wrong BuildID;
- changed game hash;
- invalid/missing structural components;
- incomplete loader;
- pre-existing DDOptimizer destination;
- oversized config rejection;
- shared pinned BepInEx + foreign plugin.

Сторонний plugin без валидного/pinned loader по-прежнему не разрешает небезопасную установку loader; сам факт стороннего plugin при корректной общей BepInEx-инфраструктуре глобальным запретом не является.

## Live acceptance 08.12.2026

Финальный продуктовый gate перед live:
- source revision: `e651cd79cd5a2e0ef977f49c4df68a9c36a6832c`;
- workflow: `48122746191 / status_release` — `success`;
- `DDOptimizer.dll` SHA256: `B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289`;
- `DDOptimizer-Setup.exe` SHA256: `1832111A0626C6C1D340847AEC7859EEC29AF05BDE69C9813FFBA7602272F3B3`;
- user package ZIP SHA256: `6BC58CF61A9A41CF9D6CAB16594FC548DF9425D772B74A87637D25029370BCCA`;
- legacy 0.2.1 predecessor upgrade E2E и registration-isolation gate — PASS.

Финальный live:
- acceptance harness revision: `37299c24afbeced72f33d1582b52f5943cba4e0b`;
- workflow run: `48125931084` — `success`;
- evidence artifact: `16197487956 / DDOptimizer-0.2.1-Live-Acceptance`;
- artifact digest: `sha256:957e0990daa6a055edaa28ebef347ec7435f4e144a54f184108028c3c7e16985`;
- `Status = pass`, `ProofComplete = true`, `ExitCode = 0`;
- launcher: `direct` (Steam не был запущен в runner session);
- точный переход runtime: `7ACC...B811 -> B042...4289`;
- `ConfigUnchanged = true`;
- `PresetTransactionUnchanged = true`;
- временный acceptance probe установлен и удалён: `ProbeInstalled = true`, `ProbeRemoved = true`;
- после PASS личная установка намеренно восстановлена к исходному `7ACC...B811`; замена личной установки остаётся отдельным решением владельца.
- независимая post-live read-only проверка: run `48126309891` — `success`; runtime/journal `7ACC...B811`, loader `Pinned`, `OtherExtensions=false`, deployment lock отсутствует, editor process count `0`, acceptance probe отсутствует, config/preset transaction hashes совпадают с исходными.

В ходе live-подготовки адресно исправлены два выявленных продуктовых дефекта:
- installer/update path теперь поддерживает точный ранее установленный predecessor `7ACC...B811`, не расширяя список неизвестными runtime;
- внутренние installer E2E больше не трогают реальную HKCU registration/manager.

Также исправлены только acceptance-harness дефекты: compiler flag, способ запуска без обязательного уже работающего Steam и штатный player-window caller contract `ProjectWindow/HideProjectedWindow`.

## Ограничения результата

- Автоматический live acceptance по активному ТЗ выполнен и PASS; ручная визуальная приёмка badge отдельно не проводилась.
- Отдельные live-состояния Unsupported/Partial/Error не форсировались; их policy/unit coverage сохранён.
- Release/tag/merge/default branch не создавались и не менялись.
- Личная установка после теста восстановлена; финальная установка 0.2.1 и публичный release остаются отдельными решениями владельца/куратора.
