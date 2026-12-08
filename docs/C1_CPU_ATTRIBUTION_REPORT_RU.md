# C0/C1 — CPU attribution 0.2.0, результат разработчика

08.12.2026. **C0 verified; C1 measured partial attribution, NO-GO for a new product patch on available evidence.** Submit to curator; C2–C5 not started. No additional runs, no changes to src/, runtime, monitor, installation, protected 0.2.0 branch. Earlier C0/preflight evidence: C1_PREPARATION_RU.md.

## Evidence and scope

[Run 47955573521](https://github.com/Sir-Modak/DDOptimizer/actions/runs/47955573521), HEAD b23cfcf7849c8b8a4a890d43cc34779495a296bd, [artifact 16121516091](https://github.com/Sir-Modak/DDOptimizer/actions/runs/47955573521/artifacts/16121516091), 442952 bytes, SHA256 60ED8F92F3D000C482D2E138C0F62168FD26C1FB1E17197C583D074A8F9252EA; CRC verified on all five entries. Primary data reference-ab-Thumbnail-1-B.json (44 FullSamples), samples-B.jsonl, reference-receipt.json, C1-adapter-receipt.json and launch.json. No raw user assets or logs exported. C0 P7 ZIP 9B6E94C732A198F838520F0139C7FD2533BE2757725E041F31371BEACC69585C, runtime 00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36, game A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A, Steam 26266074, reference 50EDB829929720E67F6016151EBFCDC47F995BC6B7BE0F94645C75161369B702, workload F0B0A8313DFD01DC29616C842C62F9175E4BC91470334CC28DA6A878A30DEE63, 13 fixed assets; protected branch HEAD c758d7ccc1eb9d38f15fb72421306f28c504b107 unchanged. Exact adapter 3809E348BE1CADDE6C45084DF79DA22588E873B3AFD4C0521D1448AAD924C66A.

One owned ordinary Steam process PID 448, start 00:39:00.8566727 UTC Dec 8; 845 catalog entries, two native scroll/return cycles, static 3 assets, animated 11 assets / 8 advancing videos. 1920x1129, vSync 1, targetFPS -1, 16 logical processors; natural focus (one change, catalog focus changed, static/animated stable unfocused according to window evidence). No ablation, control, import, repeat transition/recovery or quality changes. Benchmark valid, zero issues, native exit 0, monitor footer quit-notified, 22 samples / 21 fresh active, monitor validation valid; old benchmark FeatureValidation unknown because diagnostic markers absent in ordinary preset (not five failed hooks). Runtime/config/reference unchanged, recovery clear, adapter removed, owned scratch cleaned; no full profile rollback claim. launch.json reports exception-NullReferenceException without stack; scenario completed, origin/impact not established. CI success is not a CPU optimization PASS.

## Quantitative attribution

Aggregate only the five catalog and 12+12 settled scene OS samples, not startup/transition. For each phase, rate = sum ticks / 10000 / sum CPUAttribution.Seconds; CPU logical capacity = CPU ms/s / 160. TID plus creation time, actual main thread TID 2832 from adapter, all other thread names unavailable. Percentages use process CPU time denominator. No classification of unknown worker functionality by TID/order. Main-thread timing is actual Windows kernel+user, not inclusive elapsed Unity recorder.

| | Catalog | Static | Animated |
|---|---:|---:|---:|
| Intervals / seconds | 5 / 24.98836 | 12 / 59.98261 | 12 / 60.01009 |
| Process CPU ms/s | 1738.935 | 1628.076 | 2507.000 |
| Weighted CPU % all logical | 10.86834 | 10.17547 | 15.66875 |
| OS CPU % median (min–max) | 10.639 (9.884–12.165) | 9.9855 (7.861–12.305) | 15.3345 (14.655–18.374) |
| Main thread ms/s (% process) | 825.384 (47.46%) | 802.316 (49.28%) | 588.703 (23.48%) |
| Accounted other threads ms/s (% process) | 903.546 (51.96%) | 825.760 (50.72%) | 1917.646 (76.49%) |
| Signed residual ms/s (% process) | 10.005 (0.575%) | 0.000 (0%) | 0.651 (0.026%) |
| Sum absolute per-window residual ms/s | 10.005 | 1.823 | 1.692 |
| Process boundary CPU spread ms/s | 0 | 3.647 | 4.426 |
| Thread reads failed before/after | 0/0 | 0/0 | 0/0 |
| Thread births / exits / ambiguous | 2 / 15 / 0 | 5 / 4 / 0 | 7 / 13 / 0 |
| Distinct thread identities / positive CPU | 183 / 41 | 172 / 32 | 211 / 47 |
| Added external sampler CPU ms/s | 3.126 | 3.126 | 6.509 |
| Max thread snapshot elapsed ms | 5.8996 | 6.5749 | 6.0151 |
| Private commit MiB median | 5415.08 | 5219.64 | 6638.055 |
| Working set MiB median | 2680.32 | 2505.285 | 3787.95 |
| Dedicated VRAM MiB median | 3100.97 | 3062.09 | 3319.295 |
| Shared VRAM MiB median | 341.2 | 77.95 | 171.975 |
| Camera FPS median | 194.1105 | 235.9375 | 145.7905 |

Signed residual is not a certified error bound; exits and sampling skew can cancel. Animated 99.974% accounted by threads, but only 23.48% attributed to known main thread, remaining functionally unknown 76.52% (other threads plus residual). Static/animated difference +878.924 ms/s process, +1091.886 auxiliary, -213.613 main; NOT decoder cost, scenes and rendered FPS differ. Historical P6 animated median CPU 22.2515% vs C1 15.3345%, no intervening product change: illustrates variability, not 31% improvement. Catalog includes scroll/return, five complete 5s intervals only, not a 60s steady window.

Top five nonmain in animation, same TID+creation in static:

| TID | Animated CPU ms/s | Static CPU ms/s | Animated process share |
|---|---:|---:|---:|
| 25316 | 475.96 | 92.74 | 18.99% |
| 29512 | 272.09 | 44.54 | 10.85% |
| 14132 | 259.07 | 162.81 | 10.33% |
| 28608 | 160.65 | 31.78 | 6.41% |
| 31348 | 155.44 | 35.43 | 6.20% |

Together 1323.215 ms/s, 52.78% process. TID 12184 additional 153.62 vs 37.25 ms/s, 6.13%. A large measured target for attribution, not proof of waste or thread/backend ownership. All thread names unavailable; no module/symbol/stack attribution. WPR present, WPA absent; no ETW/ablation. No new instrumentation run warranted merely for an unknown number.

## Unity / video evidence

ProfilerRecorder availability: only frame-time counters yield actual values; six selected Blit/Layout time markers have zero event counts in all windows, not proof that operations never ran. Main/render summed elapsed ns (inclusive, not exclusive CPU, not additive to OS) per catalog/static/animated window: 28.118/2.927 s over 32.992 s; 52.630/7.135 s over 64.979 s; 36.288/9.418 s over 62.323 s. Event counts 6106,15064,9039 respectively; no wraps. No measured managed method CPU, decoder call frequency, texture updates/copies, or Canvas/Tick cost. Recorder start/end boundary costs max 10.914/4.771 ms; in-window recorder overhead not independently isolated. External added sampler 6.509 ms/s (0.0407 percentage points of total logical capacity) in animation, not editor CPU. Existing monitor weighted sampler 0.02175 pp, main max .037 ms. This is diagnostic only, not final baseline/candidate A/B.

Two AVPro WindowsMediaPlayer actual MediaFoundation backend, effective hardware option True, texture mip option False, surfaces 3840x2160 and 1920x1080. H.264 nominal from fixed workload. Six Unity VideoPlayer VP8 WebM alpha nominal, playing/prepared, 30 fps, speed 1, looping, skipOnDrop true, RenderTexture; actual sizes 1920x1080, 2200x1600 twice, 4000x400, 1400x1400, 2400x2400. Before/after frame positions change; camera observer confirms advances; exact delivered/dropped frame count unknown. Nominal 311.040 Mpixel/s H.264 and 553.008 Mpixel/s VP8, not measured decoded throughput. WDDM PID engines all 29 available. LUID 0x00000000_0x000130E8, physical 0: VideoDecode engine 2 median catalog 0 (max14), static 0 (max0), animated 26 (max31)%; 3D engine 0 median 9/9/23.5%; Copy engine 4 median 30/30/23.5%. Separate engines not additive, copy activity already substantial on static, no per-video/backend attribution. Actual hardware decoder active in animated process; consistent with AVPro H.264 hardware decoding, not proof each stream uses it. No evidence of disabled hardware option, no supported VP8 alpha hardware path demonstrated.

## Decision for curator

A (video presentation/decode path) highest attribution priority, but NO-GO for a patch now. Native managed boundaries PropVideo.BeginOpenMedia, OnVideoReady, PropVideoUnity and AVPro WindowsMediaPlayer.UpdateTexture(IntPtr) known from R1/P5.1/preflight; no measured repeated expensive call with unchanged input. 1917.646 ms/s auxiliary is only theoretical total containing many essential operations, not removable savings. No evidence to skip texture publication/copy/update; cannot safely replace decoder, reduce frame rate, cache raw frames, or change alpha. At this C1 rate 15% = 376.05 ms/s, 20–25% = 501.40–626.75 ms/s; would require eliminating 19.61% of all auxiliary CPU or 63.88% of main CPU for 15%, implausible to assume without a measured target. No nonzero defensible lower bound for safe savings. Candidate and rollback/negative test cannot be certified until actual managed callsite and redundant work are demonstrated; any future opt-in patch must preserve frame/loop/seek/alpha/geometry/dual-output/restore and native fallback.

B (enable hardware decoding on current AVPro) close this hypothesis: option already true in actual native backend, process decoder active. Per-stream HW attribution not conclusive, but no configuration deficit to patch. Do not switch backend or install codec.

C (offscreen) NO-GO: no measured invisible-object cost, no safe multi-camera visibility/phase/audio semantics. Native pooled Unity players already inactive on static (P5.1); no evidence of extra live decoding after leaving scene. Do not pause video or infer offscreen from camera culling.

D (catalog/UI) secondary local research candidate, not solution to animated target. Exact CatalogTexturePatch.Tick() -> IsVisible(Behaviour item, object owner), 0.1s interval, up to 32 queued owners per scan (not a bound on all owner checks), GetWorldCorners / InverseTransformPoint. Actual frequency/cost not measured. Catalog CPU 1738.935 ms/s, main 825.384 ms/s total ceiling, no attribution to Tick. Existing deferred layout/lazy optimizations already active. No patch on speculative caching. If independently measured cost justifies it, only guarded visibility reuse with invalidation on reparent/scroll/resize/drag/filter/close, preserve lease/retry/eviction and native fallback; negative tests stale visibility/row lifetime; separate opt-in rollback. No such candidate accepted now.

E excluded as plan. Rank research priority A > D > C; B closed as configuration change. Measured partial C1 sufficient for a NO-GO on implementation, not proof that 0.3.0 is impossible. Do not begin C2/C3 or run another broad profile. If curator explicitly chooses further attribution, only address concrete question: which native modules/call stacks account for TIDs carrying 52.8% of animation CPU and whether any measured redundant managed boundary is actionable using existing allowed tools. No assumed access to ETW, symbols, ablation or new profiler. Otherwise preserve 0.2.0 and stop this optimization branch. No manual action required from owner.
