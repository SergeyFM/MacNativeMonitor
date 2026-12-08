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
| `Network.swift` | rx/tx bytes | macmon `net_bytes()` (IFMIB_IFDATA 64-bit) |
| `Disk.swift` | volume capacity + I/O rates | `statfs` + macmon `disk_bytes()` |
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
- **GPU frequency still not located** (roadmap): candidates are
  `SoC Stats/Events/DIE_<d>_MGPU<k>_{ADCLK_TRG,DITHR_TRG,EXT_TRG0..2}`
  `[24Mticks]` counters; conversion unvalidated.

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
