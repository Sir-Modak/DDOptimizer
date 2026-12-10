# DDOptimizer 0.2.5 — финальная кураторская проверка

Дата: 10.12.2026  
Ветка: `fix/ddoptimizer-0.2.5-user-facing-status`

## Итог

**DDOptimizer 0.2.5 — CURATOR PASS / RELEASED.**

Пользовательский UX исправлен:
- единая версия Setup/Manager/runtime — 0.2.5;
- при штатных 5/5 в главном меню показывается только `DDOptimizer 0.2.5 — РАБОТАЕТ (5/5)`;
- внутренние baseline/build/hash/monitoring термины убраны из обычного пользовательского UI;
- конкретные ошибки совместимости/целостности по-прежнему выводятся только когда реально мешают операции;
- служебная перезапись BepInEx version-header в cfg не считается пользовательским изменением, реальное изменение настройки по-прежнему защищено.

## Принятый кандидат

Product source revision:

`911c3175299cb5e7e6c36a37a3487520b9d4172d`

Runtime SHA256:

`015B7D1BA8EFBFEF73D90D02BD6A0262DC64DB8829AAEAF53D58CE1F30BFDB22`

Setup SHA256:

`7F7E992FE5ACF2F5F591138BC969BBAD6C1688B6251AC470CE5CD2CD2C483918`

User ZIP SHA256:

`1BEC0B5E9EE0E7D96F4131320C35943E296E4F3482CF81B9AD76E3818355E922`

## Полная локальная validation

Final local-runner run:

`48400525039` — **success**

Без GitHub Actions artifacts.

PASS:
- deterministic runtime build;
- focused synthetic exact user status;
- user-facing source audit;
- updater fixtures/TLS;
- Setup selftest;
- BepInEx runtime-version-header apply/restore regression;
- installer matrix 15/15;
- clean install/update/uninstall/rollback;
- update public 0.2.4 runtime -> 0.2.5;
- live Dynamic Dungeons Editor;
- features `1 1 1 1 1`;
- exact single-line badge;
- badge hidden in editor/player output;
- badge returns to main menu;
- normal DD exit;
- rollback after live validation.

## Публикация

Публичный Release:

- tag: `v0.2.5`;
- release id: `475991103`;
- target: `911c3175299cb5e7e6c36a37a3487520b9d4172d`;
- draft: false;
- prerelease: false.

Assets:
- `DDOptimizer-0.2.5-GUI-Setup.zip` — SHA256 `1BEC0B5E9EE0E7D96F4131320C35943E296E4F3482CF81B9AD76E3818355E922`;
- `ddoptimizer-update.json` — release asset digest `sha256:ae0b58923f2522d5337d274eca2640d97113c85b8608dfb2011aabb1eb07c7d6`;
- `RELEASE-SHA256.txt` — release asset digest `sha256:75692a642c000410d7ca4910b6bf1765a1d72b42cf2be653caedfbe5872b3296`.

Publication/finalization run:

`48437365545` — **success**

Проверено реальным кодом Manager 0.2.5 без GitHub token:
`latest -> ddoptimizer-update.json -> ZIP -> SHA256 -> extract Setup`.

Маркеры:
- `PUBLIC_0_2_5_MANAGER_FLOW=PASS`;
- `PUBLIC_V025_CHANNEL=PASS`;
- `PUBLIC_RELEASE_CLEANUP=PASS`.

При первой публикации manifest был записан PowerShell 5.1 с UTF-8 BOM и текущий JSON parser его отверг. Manifest заменён без BOM, после чего реальный Manager flow прошёл. Runtime/Setup/ZIP при этом не пересобирались и не менялись.

## Старые публичные релизы

Публичный Release `v0.2.4` удалён только после успешной проверки 0.2.5 updater channel.

В публичном разделе Releases остаётся только `v0.2.5`.

Git-теги и история исходников не удалялись.

## Решение

**DDOptimizer 0.2.5 является текущим принятым и опубликованным пользовательским релизом.**

Активного ТЗ по 0.2.5 больше нет.
