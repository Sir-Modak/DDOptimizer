# DDOptimizer 0.2.4 — финальная кураторская проверка uninstall config preservation

Дата: 09.12.2026  
Ветка: `fix/ddoptimizer-0.2.4-uninstall-config`

## Итог

**CURATOR PASS.**

Исправлен дефект публичного Setup 0.2.3: удаление больше не блокируется только потому, что текущий `org.ddoptimizer.core.cfg` отличается от снимка установщика.

## Исправление

При uninstall с включённым восстановлением:
- штатное восстановление исходного cfg выполняется как раньше;
- если обнаружен именно конфликт `preset-restore-conflict-backup-preserved`, текущий cfg не перезаписывается;
- активная installer-owned preset transaction переводится в preserved-состояние с сохранением backup;
- удаление runtime/journal/owned loader продолжается;
- остальные ошибки восстановления остаются fail-closed.

Setup/Manager version: `0.2.4`.

Runtime core не менялся:

`B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289`

## Validation

Product source revision:

`acb36f158af078fc59367d03d75f793d5fdb33d8`

Validation run:

`48244701127` — **success**

Artifact:

`16255582512 / DDOptimizer-0.2.4-Uninstall-Hotfix-Candidate`

Artifact digest:

`sha256:69e83434fb5bf4b908e533ecdc21e14f4aab98685543f7cfaac9042a39c08349`

Ключевой regression:
- exact runtime установлен;
- cfg изменён после установки;
- uninstall запускается с restore enabled;
- uninstall завершается успешно;
- cfg SHA256 остаётся тем же изменённым значением;
- plugin удалён;
- install journal удалён;
- active preset transaction отсутствует;
- installer backup сохранён в preserved-состоянии.

Маркер:
`STATUS_LOCAL_UNINSTALL_MODIFIED_CFG_PRESERVE_E2E=PASS`.

Также PASS:
- compatibility matrix 15/15;
- transactional installer regression;
- manager-only cfg preservation из 0.2.3;
- TLS 1.2 public probe;
- setup self-test.

## Package

`DDOptimizer-0.2.4-GUI-Setup.zip`

SHA256:

`87F1DF5A697A401397F4A057DA894EC8BD5648CD5012C2517B79C925AFA5CB78`

Setup EXE SHA256:

`9EE52EEE27852AF5E0575AA5F9E6C70BC6805F1569A49CA768163083E5664A21`

## Public Release

Release `v0.2.4`:
- release id: `474774799`;
- target: `acb36f158af078fc59367d03d75f793d5fdb33d8`;
- draft: false;
- prerelease: false.

Assets:
- `DDOptimizer-0.2.4-GUI-Setup.zip`;
- `ddoptimizer-update.json`;
- checksum asset.

Public Manager verification:

`48245107004` — **success**

Реальный Manager 0.2.4 без GitHub token прошёл:
`latest -> manifest -> ZIP -> SHA256 -> extract Setup`, скачанный Setup имеет FileVersion `0.2.4.0`.

## Решение

**DDOptimizer 0.2.4 — CURATOR PASS и текущий публичный Release.**

Пользователи 0.2.1–0.2.3 могут установить 0.2.4 прямо поверх существующей установки. Runtime и пять оптимизаций не менялись.
