# TEX-PROD — внутренний кандидат 0.2.6, подготовка к приёмке

Статус: **BUILT / PREPARED / LIVE NOT AUTHORIZED**. Механизм TEX-V1 принят ранее; прежний A/B не повторялся. Кандидат не опубликован как релиз и не установлен на личную систему.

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

## Граница приёмки

Только после отдельного явного допуска владельца: временная замена собственной DLL/config на DESKTOP-CR6BKMP, два owned запуска enabled/disabled на копии reference, observer verifies actual product release, publication identity, accepted GPU hashes, native catalog/refresh/raycast/drag/selection inspector, alpha, scenes, badge и short memory sanity, затем восстановление exact original 0.2.5 DLL/config, preset and journal ownership; не обещается byte-identical regenerated deployment journal. `Windows-TexProdAcceptance.ps1` / `Windows-TexProdArm.ps1` используют backup/rollback primitives и guards. При чужом процессе, конфликте или неопределённом восстановлении — fail closed и сохранение backup. Dry-run не выполнял саму временную замену/rollback на личной установке.

Непроверенные применимые release risks: фактическая Harmony активация/5+1, 8 реальных освобождений и отсутствие native read failures, production refresh/replacement/duplicate lifecycle и consumer compatibility, disable/restart, качество/геометрия в native DD, измерение памяти именно нового DLL, реальный возврат 0.2.5. Save/reopen и внешний импорт не включены в этот сценарий, P2/P5.2 release gate не считается закрытым. Не экстраполировать TEX-V1 memory deltas на новый DLL. Не считать candidate-built/fixture/dry-run доказательством готового продукта.

Проверено: stable branch 785c8b3fab8aad32af9a8fc69f4e25ea767c7360; main 558ecd8179e9ffa31a10d0e4ad481956836ebfc5; public release v0.2.5 → 911c3175299cb5e7e6c36a37a3487520b9d4172d; CAT-V1 и CPU branches не изменены. Merge/release не выполнялись.
