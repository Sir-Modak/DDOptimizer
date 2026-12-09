# DDOptimizer 0.2.4 — uninstall config preservation hotfix

Дата: 09.12.2026  
Ветка: `fix/ddoptimizer-0.2.4-uninstall-config`  
Статус: COMPLETED — CURATOR PASS  
Issue: #7

> Финальная приёмка: `docs/CURATOR_AUDIT_0_2_4_UNINSTALL_CONFIG_RU.md`. Validation `48244701127` — PASS; public Manager flow `48245107004` — PASS; Release `v0.2.4` опубликован. Новых действий по этому ТЗ без отдельного поручения не выполнять.

## Дефект

В публичном Setup 0.2.3 удаление с включённым восстановлением конфигурации может блокироваться, если текущий `BepInEx/config/org.ddoptimizer.core.cfg` после установки был изменён пользователем или BepInEx.

Показывается сообщение о невозможности безопасно восстановить конфигурацию и предлагается вручную снять флажок.

Это неверно: невозможность восстановить старый cfg не должна мешать удалить DDOptimizer, если текущий cfg можно безопасно сохранить.

## Исправление

При uninstall с restore enabled:
1. попытаться восстановить исходный cfg штатно;
2. если обнаружен именно `preset-restore-conflict-backup-preserved`:
   - не перезаписывать текущий cfg;
   - проверить, что cfg остаётся обычным bounded-файлом/отсутствует;
   - вывести активную preset-транзакцию из рабочего состояния, сохранив installer backup;
   - продолжить удаление runtime/journal/owned loader;
3. другие ошибки восстановления по-прежнему fail-closed.

## Версия

Setup/Manager: `0.2.4`.

Runtime core остаётся exact 0.2.1:

`B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289`

TLS fix 0.2.2 и manager-only cfg preservation 0.2.3 сохраняются.

## Acceptance

1. Чистая установка/удаление — PASS.
2. Установить exact target runtime.
3. Изменить cfg после установки.
4. Запустить uninstall с restore enabled.
5. Uninstall завершается успешно без ручного снятия флажка.
6. Текущий cfg SHA256 после uninstall совпадает с изменённым cfg до uninstall.
7. Plugin и install journal удалены.
8. Активная preset-транзакция отсутствует.
9. Installer backup сохранён в retired/preserved состоянии.
10. Изменённые/чужие BepInEx-файлы не удаляются.
11. Manager-only reinstall regression 0.2.3 — PASS.
12. TLS public GitHub probe — PASS.
13. Compatibility matrix — PASS.
14. Transactional installer E2E — PASS.
15. Runtime SHA256 остаётся `B042...4289`.
16. Собран автономный `DDOptimizer-0.2.4-GUI-Setup.zip`.
17. Public Release `v0.2.4` содержит manifest и точный package SHA256.
18. Реальный Manager 0.2.4 подтверждает `latest -> manifest -> package -> SHA256 -> extract Setup` без GitHub token.

Live DD повторно не требуется, если runtime byte-identical.
