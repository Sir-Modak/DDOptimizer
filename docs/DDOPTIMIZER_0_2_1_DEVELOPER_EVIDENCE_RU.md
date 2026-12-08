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

8. **Все пять оптимизаций фактически активны в работающем DD — NOT TESTED.**
   - Workflow не запускал Dynamic Dungeons Editor.
   - Fixture/metadata proof не заменяет runtime proof по действующему ТЗ.

9. **Изоляция несовместимой точки/минимальной группы — PASS на targeted model/unit fixture.**
   - `PASS thumbnail minimal-group fallback policy`.
   - Реальная несовместимая сторонняя сборка DD не запускалась.

10. **Status lifecycle `menu -> editor -> playback/secondary -> menu` — NOT TESTED фактическим запуском DD.**
    - unit fixture: `PASS main-menu lifecycle fail-closed policy`;
    - metadata binding реального `DynamicDungeons.MainMenu.CampaignLoader` проверен;
    - фактический UI переход в живом DD не выполнялся.

11. **Unsupported/Partial/Error не протекают в остальные экраны — NOT TESTED фактическим запуском DD.**
    - код fail-closed/menu-only и unit fixture проверены;
    - live UI proof отсутствует.

12. **Uninstall/rollback ownership — PASS в isolated E2E.**
    - clean install/uninstall: `STATUS_LOCAL_CLEAN_E2E=PASS`;
    - post-DD-update reinstall/remove: `STATUS_LOCAL_POST_UPDATE_E2E=PASS`;
    - upgrade accepted 0.2.0 -> 0.2.1 -> remove/restore:
      `STATUS_LOCAL_UPGRADE_E2E=PASS`;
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

## Ограничения результата

- Dynamic Dungeons Editor в этом финальном acceptance run не запускался.
- Поэтому пункты 8, 10 и 11 остаются **NOT TESTED** по правилам активного ТЗ.
- Не проверены реальные пользовательские переходы main menu/editor/player/secondary display.
- Не выполнялась ручная визуальная приёмка badge.
- Release/tag/merge/default branch не создавались и не менялись.
- Этот receipt не объявляет релиз 0.2.1 принятым; финальную приёмку выполняет куратор.
