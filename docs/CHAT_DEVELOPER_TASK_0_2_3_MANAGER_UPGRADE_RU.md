# DDOptimizer 0.2.3 — manager-only upgrade hotfix

Дата: 09.12.2026  
Ветка: `fix/ddoptimizer-0.2.3-manager-upgrade`  
Статус: COMPLETED — CURATOR PASS  
Issue: #6

> Финальная приёмка: `docs/CURATOR_AUDIT_0_2_3_MANAGER_UPGRADE_RU.md`. Validation `48240097258` — PASS; public Manager flow `48240522709` — PASS; Release `v0.2.3` опубликован. Новых действий по этому ТЗ без отдельного поручения не выполнять.

## Дефект

При запуске публичного Setup 0.2.2 поверх уже установленного exact runtime 0.2.1 (SHA256 `B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289`) установка может остановиться:

`Конфигурация DDOptimizer была изменена после предыдущей операции. Автоматическая замена остановлена.`

Причина не в повреждении runtime. InstallerEngine выбирает `Install-UserPreset.ps1` даже когда целевой runtime уже установлен. Это повторно включает byte-exact preset guard, хотя обновление Setup/Manager не должно менять cfg.

## Исправление

Если существует install journal и:
- установлен exact target runtime; либо
- установлен известный predecessor,

использовать existing-install path `Update-UserPreset.ps1`.

При exact target runtime скрипт:
- проверяет journal/runtime/loader;
- не изменяет runtime;
- не изменяет preset transaction;
- не читает cfg как условие для замены;
- не пере-применяет cfg;
- после успешной проверки новый Setup обновляет Manager/Windows registration.

## Версия

Setup/Manager: `0.2.3`.

Runtime core остаётся exact 0.2.1:

`B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289`

TLS 1.2 fix из 0.2.2 сохраняется.

## Acceptance

1. Exact target runtime + install journal + изменённый после установки cfg.
2. Повторный запуск Setup должен завершиться успешно.
3. cfg SHA256 до/после manager-only update должен совпадать.
4. runtime SHA256 до/после должен совпадать с `B042...4289`.
5. Existing preset transaction не переписывается.
6. Exact predecessor upgrade по-прежнему работает.
7. Новый чистый install по-прежнему работает.
8. Compatibility matrix PASS.
9. Transactional installer E2E PASS.
10. TLS public GitHub probe PASS.
11. Собран автономный `DDOptimizer-0.2.3-GUI-Setup.zip`.
12. Публичный Release `v0.2.3` содержит manifest и точный package SHA256.
13. Реальный Manager 0.2.3 подтверждает `latest -> manifest -> package -> SHA256 -> extract Setup` без GitHub token.

Live DD повторно не требуется, если runtime byte-identical.
