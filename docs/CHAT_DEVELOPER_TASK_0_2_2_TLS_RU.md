# DDOptimizer 0.2.2 — TLS hotfix updater

Дата: 09.12.2026  
Ветка: `fix/ddoptimizer-0.2.2-tls`  
Статус: COMPLETED — CURATOR PASS  
Issue: #5

> Финальная приёмка: `docs/CURATOR_AUDIT_0_2_2_TLS_RU.md`. Validation `48200063095` — PASS; public Manager flow `48200698071` — PASS; Release `v0.2.2` опубликован. Новых действий по этому ТЗ без отдельного поручения не выполнять.

## Дефект

В опубликованном Manager/Setup 0.2.1 кнопка «Проверить обновления» на целевой Windows воспроизводимо падает:

`SecureChannelFailure / Не удалось создать защищённый канал SSL/TLS`.

Дефект подтверждён отдельным live-probe на том же Windows self-hosted runner против публичного GitHub Releases API.

Причина: updater использует .NET Framework `HttpWebRequest` без явного TLS 1.2 и может наследовать устаревший process default.

## Исправление

Минимально:
- для HTTPS-запросов updater включить TLS 1.2;
- не отключать штатную проверку сертификатов;
- не добавлять certificate bypass;
- не менять runtime DDOptimizer;
- не менять пять оптимизаций;
- не менять игровые/Unity DLL;
- не добавлять фоновые сетевые проверки или telemetry.

## Версия

Distribution/Setup/Manager hotfix — `0.2.2`.

Встроенный runtime core остаётся точным принятым 0.2.1:

`B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289`

Это сознательный installer-only patch: live DD повторно не требуется, если runtime hash не изменился.

## Acceptance

Обязательно:
1. Старый transport до fix на целевом Windows воспроизводит `SecureChannelFailure`.
2. Исправленный transport на той же машине получает публичный `/releases/latest`.
3. Certificate validation не обходится.
4. Update source fixtures PASS.
5. Setup compile/selftest PASS.
6. Compatibility matrix PASS.
7. Transactional installer E2E PASS.
8. Exact runtime SHA256 остаётся `B042...4289`.
9. Собран автономный `DDOptimizer-0.2.2-GUI-Setup.zip`.
10. Создан публичный GitHub Release `v0.2.2` с `ddoptimizer-update.json`.
11. После публикации anonymous test подтверждает latest release -> manifest -> ZIP -> SHA256.
12. README явно указывает: уже установленный 0.2.1 требует однократной ручной установки 0.2.2, потому что его собственный updater сломан.

После подтверждения всех пунктов закрыть Issue #5 и статус задачи.
