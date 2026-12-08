# C4 — practical screen: NO-GO for AVPro Standard Latency

08.12.2026. One pair completed, exactly two cold owned editor launches, no repetitions of A/B, no product or adapter rebuild. **Recommend close candidate; measured small apparent reduction within variability and A focus disagreement, not demonstrated causal benefit.** No C5 or other optimization started. Accepted 0.2.0 restored byte-exact.

## Evidence

- [A, run 48028345215 / artifact 16152332789](https://github.com/Sir-Modak/DDOptimizer/actions/runs/48028345215/artifacts/16152332789), SHA256 3E6A142B86749122CB323C6FE3CC936A5FCD00C488BAED1993283901EF7018FC, CRC verified; actual PID 12828, complete 12-sample window, native receipt configured=0, both asset 1/2 original=1 forwarded=1 begin=nonzero. Exit 0, adapter removed, owned scratch removed, reference and runtime unchanged. CI failure solely config byte difference, not failed playback or forwarding. Scratch rollback exercise passed before first temporary swap.
- [Recovery / artifact 16152134313](https://github.com/Sir-Modak/DDOptimizer/actions/runs/48029365499/artifacts/16152134313), SHA256 DB65862996D9FCE2303AC71545C18823059F95628CF5FA5608328164BD029669, CRC verified. A cfg expected D66A653863D16A9751485C79F29F1408BB70F42079355FBCC423E7FDA3D7D69E, actual 179101E7305BF044E41DE2CABEBC8612B15A65980D1CAEB2139EE9F55F25D7E0. The expected parser lacked actual SessionMonitor binding description lines; exact observed config added three comments, no values changed. Hash B3649E641119D12E431DB7098AC912966941FB1F6A8159FC8DCCB1CA03E24BE6 equals UTF8 of "## Record local prerelease load samples every ten seconds; restart to change."; other additions "# Default value: true" and "# Setting type: Boolean". Owned A config timestamp and loader log verified. Conservative original guard blocked auto rollback, recovery restored DLL/journal exactly while preserving observed config. No editor launch in recovery. No assumptions of ownership from semantic match alone.
- [B, run 48029838506 / artifact 16154550382](https://github.com/Sir-Modak/DDOptimizer/actions/runs/48029838506/artifacts/16154550382), SHA256 3E142192010EBA3CAB8082055A2C55F37C4D8ED7E2C8BD07449DB09FB7A01EC8, CRC verified; CI success. Before B, independently verified the three exact comments in SessionMonitor and remaining canonical content equality, restored original cfg hash, verified old runtime/journal. Same frozen candidate/adapter reinstalled for only unrun B, using actual A serialized config with one flag changed. Actual PID 15180, 12-sample window, native receipt configured=1, both asset 1/2 original=1 forwarded=0 begin=nonzero. B cfg unchanged during session. Native exit 0, adapter removed, owned scratch cleaned, reference unchanged. No A rerun.

Exact candidate DLL 6D49B7711657ED6DD71160088A3B7F740F6F4B56F67C7099B8FF1D09E9BEBEA7, adapter 8FD3EB222671E8C28D5DF21D974A2FAC409D3DBDD847B988AB299241701AF102, Steam 26266074, game/AVPro/loader verified by guards. Reference 50EDB829929720E67F6016151EBFCDC47F995BC6B7BE0F94645C75161369B702, workload F0B0A8313DFD01DC29616C842C62F9175E4BC91470334CC28DA6A878A30DEE63, 13 fixed assets. No pause/ablation. All 8 actual playing, 11 displayed assets verified. MF-MediaEngine-Hardware on both AVPro in each arm. Playback advancement/render/visible/stable view observed, no stalls at before/after snapshots; AVPro before/after displayRate A 29.80947/31.90635 on both, B 23.65194->29.63724 background, 25.62293->29.63724 weather. No certified frame-drop count or pixel/seek/loop/secondary physical display acceptance. Both camera view hash 94FD54B6CBB2148D71669CC249670CBE3C908F9E6AC5F4F073FF24527E2697EE, 1920x1129, vSync1 targetFPS -1, one active display, same camera topology.

## Actual data and decision

Compute weighted CPU from sum CPUAttribution.ProcessTicks / 10000 / sum CPUAttribution.Seconds; percentage of 16 logical processors = CPU ms/s / 160. CPU median and range from independent OS CPUPercent, RAM/VRAM medians from 12 OS samples per arm; FPS median from existing actual camera observer's 1s samples, not process frame count.

| Metric | A off | B on |
|---|---:|---:|
| OS intervals | 12 | 12 |
| CPU interval sum seconds | 60.01573915 | 59.9890199 |
| Weighted CPU ms/s | 3218.8171 | 3066.7070 |
| Weighted CPU % | 20.117607 | 19.166919 |
| Median CPU % | 20.8655 | 19.2005 |
| CPU % min–max | 13.052–25.189 | 17.777–20.378 |
| Private commit MiB | 6669.915 | 6651.31 |
| Working set MiB | 3625.245 | 3460.39 |
| Dedicated VRAM MiB | 3664.815 | 3686.145 |
| Shared VRAM MiB | 667.12 | 598.85 |
| Camera FPS median | 138.414 | 131.341 |
| Camera FPS min–max | 52.054–170.997 | 66.719–150.319 |
| Actual camera window seconds / frames | 61.805 / 8088 | 64.763 / 8445 |
| Camera max inter-render gap s | .583 | .191 |
| Focus agreement/start focus/visible/render/playback/view | 0 1 1 1 1 1 | 1 1 1 1 1 1 |
| Focus epoch start/end | 1/2 | 1/1 |

Apparent weighted CPU reduction 152.1101 CPU ms/s = 0.950688 percentage points = 4.72565% relative, far below 15% plan target. Median camera FPS -5.1100%, no proven causal degradation. A had actual focus change and GPU dedication variability (1328.01–3666.30 MiB versus B stable 3686.12–3686.21). **Inconclusive causal comparison**, no substantial demonstrated useful benefit; close this patch per revised C4, no further pairs. Do not claim proof of zero benefit or regression. Actual native flag forwarding worked in Unity; broader product eligibility unproven.

## Restoration

Final C4-B-receipt Status=pair-measured, Rollback=byte-exact-restored, Issues=[], exact original and restored SHA256:
- Runtime 00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36.
- Config 981F9A38D4F3896EDF7C8965058B50227A6587B8FC1FD3F389A699789038E0A1.
- Journal 573F04B7CF23F2B0F8C6859F671D3D043A5224A87FBA2CE44AD1F6407B64E3D2.

Pinned loader, game, AVPro originals, preset transaction, reference verified. Both owned editor processes exited 0; adapters removed, recovery clear. Durable backup retained locally outside runner cleanup; no private cfg or assets exported. No full profile rollback claim. Protected 0.2.0 HEAD c758d7ccc1eb9d38f15fb72421306f28c504b107 unchanged. No merge or release. C4 delivered, recommend NO-GO/close, curator decision only.
