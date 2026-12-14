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
