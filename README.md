# Mac Native Monitor

A native macOS system monitor — **pure AppKit + private Apple frameworks, no sudo, no Xcode**, built with `swiftc` and the Command Line Tools. Live CPU (per-core), RAM, GPU memory, temperatures, fans, per-rail power, disk capacity + I/O, network throughput, and top processes.

Validated against [macmon](https://github.com/vladkens/macmon) (the same private APIs it uses) — see [RESEARCH.md](RESEARCH.md).

## Features (v0.1)

| Section | Data | Source API (sudoless) |
|---|---|---|
| System | chip, model, macOS, cores, RAM, uptime | `sysctl` |
| CPU | total + per-core utilization %, live graph, per-core bars | `host_statistics64` / `host_processor_info` |
| Memory | used/wired/compressed/purgeable, swap, memory pressure | `host_statistics64`, `sysctl vm.*` |
| GPU | system memory in use / allocated | IOKit `AGXAccelerator` → `PerformanceStatistics` |
| Temperatures | CPU/GPU sensor names + °C | IOHID temperature sensors (0xff00/5) |
| Fans | RPM + min/max limits | AppleSMC (`F<i>Ac` keys) |
| Power | chip/CPU/GPU/DRAM/DCS/ANE/GPU-SRAM watts + channel count | IOReport "Energy Model" deltas |
| Disks | per-volume capacity + aggregate read/write rates | `statfs`, IOBlockStorageDriver statistics |
| Network | rx/tx rates + 64-bit totals | `sysctl net.route` / IFMIB counters |
| Processes | count, top CPU, top memory | `libproc` |

Menu-bar status item shows a compact live readout; main window refreshes at 1 Hz.

## v0.2 — widget system, settings & appearance

- **Widgets** — every metric group is a self-contained widget card (system, CPU, memory, GPU, temperatures, fans, power, disks, network, processes) rendered from a registry into the main window; graph/data views live inside widgets. New window *profiles* (size/placement presets) can be added later by swapping the widget-list source — the host contract is already in place (`WidgetRegistry` + `MainViewController`).
- **Settings** — fully configurable and **exportable/importable as a single JSON file** (Settings ▸ Export…/Import…, or `~/Library/Application Support/MacNativeMonitor/settings.json`). The file carries sensor **addresses and keys** (temperature sensor-name patterns, fan SMC key formats, fan value types), widget list/visibility/order, refresh interval and appearance — so a config tuned for one Mac model can be shipped to another.
- **Dark/light toggle** in the window toolbar (System / Dark / Light); the choice is written to the settings file immediately and re-applied on launch.
- **Resizable window** (min 380×480); widgets and graphs stretch/reflow to the window width — no constraint conflicts down to the minimum size.

## Build & run

Requires only the Command Line Tools (`xcode-select --install`), macOS 13+.

```bash
./build.sh                 # → build/MacNativeMonitor.app (ad-hoc signed)
open build/MacNativeMonitor.app
```

Headless verification (prints one JSON sample, exit 0 = OK):

```bash
./build/MacNativeMonitor.app/Contents/MacOS/MacNativeMonitor --selftest
```

## Design

- **No Xcode project** — a single `swiftc` invocation compiles `Sources/` against a hand-written C shim (`Sources/include/shim.h`) that declares the private IOReport/IOKit interfaces, exposed to Swift via a `module.modulemap` (`import Shim`).
- **Module layout** — one file per sampler (`Sources/Modules/*.swift`), each returning a plain value struct; `Sampler.swift` orchestrates ticks on a background queue and owns rolling history; `Sources/UI/` is pure AppKit.
- **Two-sample deltas** — IOReport power and I/O rates need a previous sample; the first tick primes baselines, later ticks compute watts via channel units (mJ/µJ → W).
- **No rediscovery** — every sensor recipe was ported from a proven open-source monitor (see credits below and [RESEARCH.md](RESEARCH.md)).

## Roadmap

- [x] v0.1 — CPU/RAM/GPU-mem/temps/fans/power-rails/disks/net/processes, menu-bar readout, `--selftest`
- [x] v0.2 — widget system (registry-driven cards + graphs), settings JSON export/import with sensor keys/addresses, dark/light/system appearance toggle, resizable window
- [ ] v0.3 — CPU P/E cluster grouping + per-cluster frequency, GPU utilization & frequency (IOReport GPU channels), multi-series graphs (net/disk), battery, window profiles (named size/placement presets), per-process network, launch-at-login, signed + notarized releases

## Credits / prior art

Nothing here was invented from scratch — see [RESEARCH.md](RESEARCH.md) for the exact recipe map:

- [macmon](https://github.com/vladkens/macmon) (MIT) — IOReport Energy Model power rails, IFMIB 64-bit network counters, disk I/O statistics, CPU tick sampling, chip/SoC detection
- [SwiftTempBar](https://github.com/sriecains/SwiftTempBar) (MIT) — SMC fan reader (`FNum`/`F<i>Ac`/`F<i>Mn`/`F<i>Max`, `fpe2` decoding), IOHID temperature sensor matching & name predicates
- [siligpu](https://github.com/hable/siligpu) — IOReport private header declarations used by the C shim
- [Stats](https://github.com/exelban/stats), [iStat Menus](https://bjango.com/mac/istatmenus/), [htop](https://htop.dev/), [nvtop](https://github.com/Syllo/nvtop) — metric lists & UX conventions

## License

MIT — see [LICENSE](LICENSE).
