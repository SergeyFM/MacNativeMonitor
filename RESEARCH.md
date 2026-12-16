# Research notes — where every metric comes from

Rule followed for this project: **do not rediscover the wheel.** Every sensor
recipe below was read in an existing open-source monitor first, then ported.
This file maps app modules → upstream sources, plus validation data and the
pitfalls hit along the way.

## Upstream sources studied

| Project | License | What was taken |
|---|---|---|
| [macmon](https://github.com/vladkens/macmon) v0.12.1 | MIT | IOReport Energy Model channel taxonomy & bucketing; `cpu_load_ticks` (`host_processor_info`); `libc_ram` (`host_statistics64`: active+inactive+wired+speculative+compressed−purgeable−external × page size); `net_bytes` (sysctl `IFMIB_IFDATA`, exclude `vmenet*`); `disk_bytes` (IOBlockStorageDriver `Statistics`, `Bytes (Read)`/`Bytes (Write)`, exclude disk images); `gpu_memory` (AGXAccelerator `PerformanceStatistics`: `Alloc system memory` / `In use system memory`); SoC info via `AppleARMIODevice` `voltage-states*-sram` props; chip name `machdep.cpu.brand_string`, `hw.memsize` |
| [SwiftTempBar](https://github.com/sriecains/SwiftTempBar) | MIT | SMC access (`IOConnectCallStructMethod`, kernel index 2, cmd 9 keyinfo / cmd 5 read bytes, 80-byte structs; `FNum` presence check; fan keys `F<i>Ac` current / `F<i>Mn` min / `F<i>Max` max; `fpe2` = big-endian u16 ÷ 4.0, `flt` = 32-bit float); IOHID temperature sensors (`IOHIDEventSystemClient`, matching dict `PrimaryUsagePage=0xff00, PrimaryUsage=5`, event type 15, valid range 0..<110, name predicates for CPU/GPU classification, `copyProperty` fast path ~0 ms vs `copyEvent` ~1.3 ms per sensor) |
| [siligpu](https://github.com/hable/siligpu) | MIT | Private IOReport C API declarations replicated in `Sources/include/shim.h` (IOReportCreateSubscription, group/subgroup enumeration, IOReportCopy*DeltaChannels, IOReportChannel{BucketName,UnitName,UnitScale}, IOReportStateUnion/UnionDataSize) |
| [Stats](https://github.com/exelban/stats), [iStat Menus](https://bjango.com/mac/istatmenus/), [nvtop](https://github.com/Syllo/nvtop), [htop](https://htop.dev/) | — | metric list & UX conventions (per-core bars, sparkline graphs, section layout, top-process lists) |

## Module → recipe map

| Module | Implements | Upstream recipe |
|---|---|---|
| `SystemInfo.swift` | chip/model/mem/OS/uptime | macmon `hw_native()` (sysctl) |
| `CPUTime.swift` | per-core % | macmon `cpu_load_ticks` (`host_processor_info(PROCESSOR_CPU_LOAD_INFO)`, tick deltas) |
| `Memory.swift` | RAM breakdown + swap + pressure | macmon `libc_ram`; `sysctl vm.swapusage`, `vm.memorystatus` |
| `Temperature.swift` | CPU/GPU °C sensors | SwiftTempBar `stb_TemperatureReader.swift` |
| `Fans.swift` | fan RPM + limits | SwiftTempBar `stb_FanReader.swift` |
| `Power.swift` | per-rail watts | macmon Energy Model bucketing: `"GPU Energy"`→gpu, `ends_with("CPU Energy")`→cpu, `starts_with("ANE"/"DRAM"/"DCS")`, `"GPU SRAM"`→gpu_ram; unit scaling mJ/µJ/nJ ÷ Δt |
| `GPU.swift` | GPU system memory + utilization | macmon `gpu_memory()`; utilization from the same `PerformanceStatistics` dict — key `Device Utilization %` (found by probing the service on this machine; configurable via `gpuUtilKey`) |
| `Frequency.swift` | P/E-cluster + GPU clocks (MHz) | IOReport Core Perf States state residency × `AppleARMIODevice voltage-states*-sram` frequency tables (macmon's SoC-info source); cluster membership from core topology; validated against `macmon` frequency output; GPU-side probes in `research/gpu-absolute-parameters.md` |
| `Network.swift` | rx/tx bytes | macmon `net_bytes()` (IFMIB_IFDATA 64-bit) |
| `Disk.swift` | volume capacity + I/O rates | `statfs` + macmon `disk_bytes()`; per-volume breakdown via `diskutil apfs list -plist` |
| `Bandwidth.swift` | DRAM read/write GB/s | IOReport AMC counters (macmon's AMC branch); ceilings validated against a 16-thread memcpy bench (see v0.16 notes below) |
| `SMC.swift` | shared SMC reader | SwiftTempBar `IOConnectCallStructMethod` path (kernel index 2, cmd 9/5, 80-byte structs); fans `F<i>Ac/Mn/Mx` + wall power `PDTR` |
| `Errors.swift` | unified-log E/F census + memory-error ledger | `log show` 15 s slices (overlap-weighted 60 s window); `memory_errors.db` `ecc_errors_v2` via `sudo -n sqlite3` (voltry-mac recipe) + `system_profiler SPMemoryDataType` ECC tables on Intel |
| `Processes.swift` | process table | libproc (`proc_listpids`, `proc_pidinfo`, `proc_pid_rusage`) — htop/nvtop convention |

## Validation on this machine (M2 Ultra, 24C/64GB, macOS 26.7)

Probe runs + `macmon pipe` oracle, 2026-12-08:

- IOReport **Energy Model** exposes **417 delta channels** on M2 Ultra: per-core
  `DIE_<d>_{EACC,PACC<k>}_CPUn` (mJ), cluster aggregates `DIE_<d>_*_CPU`,
  `PCPUDTLN×44`, `PCPUNDTLN×44`, `ECPUDTLN×24`, `DCS*`, `DRAM*`, `ANE*`,
  `ISP*`, `AVEN_*`, `GPU Energy` (nJ), `GPU SRAM*`.
- macmon oracle snapshot: `chip_power=8.12 W, cpu=3.12, gpu=0.30, ram=1.16,
  dcs=3.54, ane=0.0`, `gpu_freq=1060 MHz`, temps 52.4/51.4 °C, fans 997/991 RPM,
  GPU mem 55.9 GB alloc / 45.0 GB in use.
- Probe cross-check: idle per-core energy ≈ 0.05–0.8 W/core; `GPU Energy`
  unit=nJ ⇒ divide by Δt for watts (macmon `cfio_watts` rule).

## v0.3 additions — GPU utilization & GPU temperature probes (2026-12-08)

- **GPU utilization works**: `AGXAccelerator` `PerformanceStatistics` also
  exposes `Device Utilization %` (plus `Renderer Utilization %`,
  `Tiler Utilization %`, both 0 at idle). Selftest reads it live: 11 % at
  near-idle, 85 % while rendering the app's own graphs. The key is stored in
  settings (`sensors.gpuUtilKey`) so a rename by Apple is a settings edit, not
  a code change. Empty/absent key ⇒ utilization reported as nil (widget
  hides the graph row) rather than a fake 0.
- **GPU temperature is NOT available via IOReport on M2 Ultra**: the
  `GPU Stats/Temperature` group exposes 124 `Tg*` channels (Tg8a…Tg76a,
  Latest/Sum/Min/Max) — all read **0** raw and delta across two samples 1 s
  apart (probe2). IOHID temperature sensors likewise report `gpuCount: 0`
  (only PMU tdev/tdie CPU sensors + 28 "other"). The temperature widget keeps
  a CPU series here and draws a GPU series only on machines that report one.
- **GPU frequency located and shipped (v0.12)** — the `SoC Stats/Events/
  DIE_<d>_MGPU*` 24M-tick candidates were superseded: `GPU Stats|GPU
  Performance States` residency × `voltage-states9` DVFS table gives the
  GPU MHz curve (oracle 1390 MHz), and `Sources/Frequency.swift` plots it.
  The 24M-tick counters remain unvalidated and unused.

## Pitfalls (learned the hard way)

1. **Swift `String(format:"%s", swiftString)` crashes** (EXC_BAD_ACCESS in
   `_platform_strlen`) — `%s` expects a C string pointer, not a Swift String.
   Use interpolation. This segfaulted the first probe build.
2. **`IOReportSimpleChannelsGetStateCount`** is not usable on "simple"
   Energy-Model channels; the shim sticks to the delta-channel API that
   macmon actually exercises.
3. **`getifaddrs` counters truncate to 32 bits** on recent macOS — always use
   the 64-bit `IFMIB_IFDATA` sysctl path (macmon does).
4. **IOHID `copyEvent` costs ~1.3 ms per sensor**; SwiftTempBar prefers
   `copyProperty` and only falls back to events. Same strategy here.
5. **SMC fan data**: check `FNum` exists first; `fpe2` needs big-endian u16 ÷ 4.
6. **statfs on APFS**: `/` and `/System/Volumes/Data` report the same
   container — dedupe per-volume or the UI shows the disk twice.
7. **`macmon pipe` streams forever** — sample it with `Popen` + `SIGINT`,
   never `subprocess.run(..., timeout=...)`.
8. **IOReport sample lifecycle**: compute `IOReportCreateSamplesDelta(prev,
   new)` *before* releasing `prev` (release-after-use segfaults the delta).
9. **Swift `Codable` ignores property default values when a key is missing**
   (probed both ways): a missing *optional* key decodes to `nil` — the stored
   default is NOT applied; a missing *non-optional* key throws even with a
   default. Settings migration therefore relies on the tolerant
   `init(from:)`/`init(for:)` fallbacks in `Settings.swift`, and consumers
   carry their own fallbacks (e.g. `cfg.gpuUtilKey ?? "Device Utilization %"`).
   Never trust `var x: T = default` to survive an old JSON file.

## v0.5 indicator research (2026-12-09)

Full probe write-up: `research/v0.5-indicator-findings.md` (IOReport
inventory of 9853 channels / 944 groups, SMC direct-read probe, IOHID
census ×2, macmon oracle cross-check). Summary of what it settled:

### Shipped in v0.5
- **Wall power**: SMC `PDTR` (flt) = total adapter input power (macmon
  `get_smc_power("PDTR")` recipe; 40.9 W idle, 149.6 W under load per
  oracle). `PSTR` is a byte-identical mirror — skip. `PDBR`/`PBwo` absent
  (headless Mac Studio).
- **Thermal state**: `ProcessInfo.thermalState` (public API).
- **SSD temperature**: IOHID service `NAND CH0 temp` (43.0 °C) — un-excluded
  from the temp list into `ssdTempNamePatterns`.
- **tcal cleanup**: the 4 `PMU tcal` IOHID services are calibration
  references (constant 51.850 °C in every sample) — excluded; the 24 live
  `PMU TP*s/TP*g` package sensors remain as "other".
- **Memory bandwidth**: IOReport AMC counters (255 channels).

### Verified — shipped in v0.12 (were next-cycle candidates)
- **Per-core + P/E-cluster CPU frequency MHz** (biggest gap vs macmon):
  IOReport `CPU Stats|CPU Core Performance States` — 24 residency channels
  `DIE_<d>_{E,P}CPU_CPU<n>` with states IDLE + V-state names, 24M ticks —
  crossed with IORegistry `AppleARMIODevice` (pmgr) DVFS tables:
  `voltage-states1-sram` = E-cluster (6 states, 912–2424 MHz),
  `voltage-states5-sram` = P-cluster (17 states, 702–3504 MHz); 8-byte LE
  pairs freq-u32@0 / volt-u32@4, MHz = freq/1e6 (macmon `get_dvfs_mhz`).
  Non-`-sram` copies have freq=0 — must use the `-sram` variants. Oracle
  cross-check: pcpu 3501 / ecpu 2200 MHz. Method: per-state residency
  deltas → Σ(state×freq)/Δt over the interval. Shipped as
  `Sources/Frequency.swift` + the per-cluster + GPU frequency chart.
- **GPU frequency MHz**: same machinery — `GPU Stats|GPU Performance States`
  (GPUPH/BSTGPUPH states OFF,P1..P8) × `voltage-states9` (9 states, max
  1398 MHz). Oracle: gpu_freq 1390 MHz. Shipped in v0.12/v0.14.
- **P/E cluster topology labels**: sysctl `hw.perflevel0.name`
  (=Performance, 16 cores, l2c 16 MB) / `hw.perflevel1.name`
  (=Efficiency, 8 cores, l2c 4 MB) — static, for per-core UI grouping.
- Keys are SoC-generation-dependent (M5+ uses `acc-clusters` discovery
  instead) — keep the table property names configurable if porting.

### Negatives (do not re-probe)
- No `machdep.xcpm.*`, `hw.cpufrequency`, `hw.npu*` sysctls on Apple
  Silicon; no CPU/GPU frequency sysctls at all.
- No battery SMC keys (bacc/bclt/bcat…), no ambient (Ta0B/Ta0P), no GPU
  SMC temps (TG0D/Tg0D) — desktop facts.
- `AppleSmartBattery PowerTelemetryData` accumulators exist but are noisy
  (SystemPowerIn=0 instantaneous, 782k error count) — PDTR strictly better.
- AGXAccelerator `PerformanceStatistics` has nothing beyond util+mem worth
  adding (Tiler/Renderer splits add little).
- GPU Throttler Counters (7 ch), NVMe time-weighted throttle stats, SoC
  Events (186 ch), PPM ferocity counters: nonzero/zero but semantics
  unverified — skipped deliberately.
- SMC die temps (Tp09/Tp0A/…, Tf0A/…) duplicate IOHID sensors — skip.

## v0.16 status-line research (2026-12-16)

The menu-bar readout went through five user-driven rounds (v0.16b→h); the
findings that settled the design:

- **Icon convention**: menu-bar monitors (Stats, iStat Menus, osx_stats_nano)
  standardize on monochrome **SF Symbols** at small sizes — `cpu`,
  `memorychip`, `display`, `network`, `bolt` are the documented set. As
  `NSTextAttachment` runs they render template-tinted like the rest of the
  menu bar; emoji cannot (multi-cell colored glyphs with their own side
  bearings → uneven icon→value gaps). Shipped map: `bolt.fill` power, `cpu`,
  `display` GPU, `thermometer`, `fanblades`, `network`, `memorychip` RAM,
  `gauge.with.needle` bandwidth, `internaldrive` disks.
- **Font**: probe before picking — measure digit advances with
  `("00000" as NSString).size(withAttributes: [.font: f])` and require
  TABULAR digits (0/1/9 equal advance; the constant-width-field guarantee
  depends on it). Results at menu-bar size: monospacedSystemFont 6.8
  px/digit, AvenirNextCondensed-Medium 4.8 (−25 %, tabular confirmed);
  SF Compact/Condensed are not addressable by `NSFont(name:)` on this Mac.
  Line width fell 806 → 690 → 434 px across the rounds.
- **Vertical centering**: the status-button cell PINS the text baseline —
  attachment height does not re-center the line. Two levers only: per-run
  `.baselineOffset` (slides the text run; negative LOWERS — measured) and
  the attachment's `bounds.origin.y`. One shared offset cannot center every
  symbol: each SF Symbol keeps its ink at a different place in its image
  box (the drive glyph's platters sit low), so each symbol's alpha bounding
  box is measured at runtime (`symbolInkCenter`, cached) and its offset
  derived so ink centers coincide; `cpu` is the visually verified
  reference. Verified by dark-pixel band probes on 1× captures + 4× vision.
- **Power disagreement (v0.16h)**: the status part led with the IOReport
  chip aggregate while the POWER card headline leads with SMC `PDTR` wall
  total — same ⚡ icon, different numbers (≈62 W vs ≈101 W at the same
  tick). Both surfaces now read `dcInWatts ?? chipWatts`; the 5 s smoothing
  ring explains any residual transient difference.
- **The sliding status line (v0.16i)**: char-count padding assumed a space
  and a digit occupy the same width. In AvenirNextCondensed-Medium they do
  not — space 2.09 pt, digit 5.30 pt, and "M"/"%"/"W" run wider than a
  digit (23.9 pt for "239M" vs 21.2 pt for four digits) — so equal-length
  fields rendered at different pixel widths and every widget after a
  changing value moved (measured: 427→414 px across ticks). Fix: each
  field is an attributed run — the value plus a clear 1×1 attachment whose
  width completes the field to its format's worst-case string width;
  values beyond the worst case expand the field instead. Verified: 12/12
  ticks at one pixel width (466 px) while every value churned.
- **Noise bands on long timeframes (v0.16k)**: a filled 6 h ring holds
  43 200 samples across ~460 px of plot — 94 points per pixel, and the
  polyline degenerates into a band whose every pixel jumps ±13 units
  (measured mean |Δ| 13.3). Bucket-averaging to ~2.5 points per pixel
  (step = ceil(n/target), bucket mean at the bucket centre, exact newest
  sample always appended last so the head and the trend extrapolation stay
  true) drops that to 2.47 pts/px and mean |Δ| 2.4 — the shape survives,
  the noise dies. Below ~15 min the ring is thinner than the target and
  every sample is drawn raw. Settings ▸ General checkbox (schema 9) turns
  it off; the toolbar control is `[-] <the real dropdown> [+]` in a
  fixed-width slot so the presets step and jump without resizing.
- **Graph ergonomics (v0.16l/m)**: "Smooth graphs" off restores the classic
  stepped curve (no inter-sample scroll, head rests on the last sample);
  15 s / 12 h / 24 h joined the preset list and the ring cap went 45 000 →
  180 000 samples so a 24 h window at 0.5 s holds its full 172 800 samples.
  Graphs observe `.settingsDidChange` so any of these repaint on the spot.
  The padding setting first went to all four insets (v0.16l) and simply
  shrank every graph; it now IS the right-edge clearance — the gap between
  the last value and the card border (0…64 pt, default 24; measured 544 →
  568 px plot right edge at 24 → 0).
- **The backward jump (v0.16n)**: a sampler tick arriving (e − sps) late left
  the scroll offset at e/sps·dx, then reset it to ~0 while the buffer shifted
  by one sample — the line snapped BACK by (e − sps)·dx on every late tick.
  The tick now carries its overshoot into the new clock
  (`lastTick = now − max(0, e − sps)`), so screen position
  `minX + i·dx − scroll` is invariant across the shift: the curve only ever
  moves forward. X-axis ticks became local wall-clock times (DateFormatter,
  locale-aware; seconds for ≤5 min windows) instead of relative offsets.
- **What padding really means (v0.16o)**: shrinking the box was the wrong
  shape — the box border now stays where v0.16j put it and the setting
  ("Now clearance (pt)") pulls only the head in: data x-mapping, the tip,
  the "now" gridline/label and the time ticks all use a `head` rect of
  `plot.width − gap`, so the space appears INSIDE the box, right of the
  last value. Relative time labels came back with it ("45s", "2m", "now").
- **Smooth scroll, second attempt (v0.16p)**: v0.16n re-anchored the clock to
  `now − overshoot`, which stayed continuous across one late tick but snapped
  back on the next on-time tick; the first fix attempt seeded the measured
  period EMA with the first interval — 3.8 s of startup silence — and froze
  the phase forever (trace: `tickPeriod=0.000 elapsed=3.832 frac=1.000`
  constant). Now the period is an EMA of accepted ticks, seeded from the
  configured rate when the first interval spans a long gap, and a tick is
  accepted only at ≥ 90 % of it: late ticks land at phase ≈ 1 (continuous),
  early ticks leave the clock alone (phase keeps running). Trace at steady
  state: `tickPeriod=0.500 elapsed=0.174 frac=0.347` — the 30 fps ramp is
  real. `MNM_TRACE=1` prints it.
- **One position, not two (v0.16q)**: the remaining leftward jumps came from
  the split between the two animation halves. While filling, the growth
  animation lerped the newest point from the previous one's position with
  `e = ease(frac/0.6)` — at every tick frac reset and the head snapped LEFT
  by a full sample. Once full, the body scrolled by `fracRaw` which only
  reset continuously at phase exactly 1. Now a single position
  `s = (n−1) + phase` feeds both: scroll = (s − (cap−1))·dx once full, and
  the tip sits at minX + s·dx − scroll, pinned to head.maxX when full. A
  tick moves s by (1 − phase) ≤ 0.1 samples in either direction. Pixel
  check: tip x monotonic 113→158 while filling; body shifts +2…+8 px left
  only (never right) once full.
- **Catch-up, not teleport (v0.16r)**: the last jump was the VALUE, not the
  position — the tip snapped from the trend-predicted value to the real
  sample. Now each series keeps `headFrom` (the tip value at the last draw),
  `headTo` (the new sample) and `headShown` (what is on screen, fed back as
  the next `from`); the head eases `from → to` with easeOutCubic over
  1.5 × period, and the newest point is drawn at the eased value while k < 1.
  A sample that agrees with the trend animates nothing (from ≈ to); a big
  disagreement glides, and because every tick re-anchors `from` to the value
  currently shown, consecutive corrections chain instead of stacking snaps.
  A bold white-halo dot at the true sample (Settings → "Last-value dots")
  shows where the value really landed while the curve catches up.
- **No jumps at full scroll (v0.16s)**: three causes, three fixes. (1) The
  90 % accept gate used the measured-period EMA, which self-locked: accepted
  1 s intervals pushed it to its clamp, the gate then rejected every 0.5 s
  call, and the phase stalled at its clamp for half of every second — now the
  gate uses the CONFIGURED rate. (2) The EMA leaned 30 % on the measurement
  and lagged behind rate changes (0.5 s → 1 s under load), clamping the phase
  early in every interval — now 60 % lean, so it tracks within a tick or two.
  (3) Even with a perfect rate, a jittery tick makes the raw scroll target
  stall then hop; the DISPLAYED scroll is now a first-order low-pass
  (τ ≈ 0.12 s) of the target, turning both into deceleration/acceleration.
  Frame-pair correlation after: every pair translates leftward (+1…+8 px),
  none rightward, none static.
- **The sawtooth was in the target (v0.16t)**: a low-pass of a sawtooth
  overshoots — the windowed count resets at cap, so phase × dx collapsed to 0
  on every tick and the displayed scroll eased RIGHT for ~τ before the new
  ramp pushed LEFT: the residual "moves a little right, then more left"
  jitter. Fix: track an ABSOLUTE sample position (samplePos, +1 per accepted
  tick, resynced only when the window or sampler resets) and make the target
  (samplePos + phase − (cap−1))·dx, which is monotonic for all time. A
  first-order filter of a monotonic signal is monotonic: rightward motion is
  now impossible by construction, and the tip/bold dot ride the same
  absolute coordinate. Load-bump check: the step edge tracks 326 → 275 px
  leftward with no rightward excursion.
- **Coordinate systems must agree (v0.16u)**: making the scroll absolute
  (v0.16t) broke the points, which were still window-relative: every sample
  sat at `minX + i·dx − scroll` while scroll had grown by overflow·dx, so the
  whole curve compressed into the left ~40 % with a flat tail pinned to the
  bottom and an empty grid to "now". Fix: lift the point indices onto the
  absolute coordinate as well — `pointIndexOffset = samplePos − (cap−1)` when
  full, 0 while filling — used by pointV, the bold dot's x and the hover
  inverse mapping. With both sides absolute, the (samplePos …) terms cancel
  for the head and the low-pass only adds its ~2 px lag, so the smoothness
  from v0.16s/t survives: frame pairs translate +4…+6 px leftward.
- **DRAM bandwidth ceilings (M2 Ultra)**: the 800 GB/s spec is bus peak,
  never an operating point. Measured: GPU stream ~734–740 GB/s (92 %),
  CPU 16-thread memcpy 340–404 GB/s total (read+write) — and the IOReport
  AMC counters agree with the memcpy totals in the same units, so low
  desktop readings (3–30 GB/s idle, 300–400 compute) are honest.
