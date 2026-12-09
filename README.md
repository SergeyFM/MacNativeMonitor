# Mac Native Monitor

<img src="img/logo-512.png" alt="Mac Native Monitor" width="128">

A native macOS system monitor for Apple Silicon Macs. It shows what your machine
is actually doing — CPU, GPU, memory, temperatures, fans, per-rail power draw,
disk and network traffic — in one resizable window and an optional menu-bar
readout. **No sudo, no kernel extensions, no Electron, no Xcode project** —
just pure AppKit and the same private Apple frameworks the big third-party
monitors use, compiled with a single `swiftc` command.

![Main window](screenshots/main-window.png)

![Menu-bar status item](screenshots/menubar-item.png)

## What it is for

Activity Monitor tells you *which app* is busy. Mac Native Monitor tells you
*what the hardware is doing*: how hard the CPU and GPU work, how much power the
chip is pulling right now (per rail: CPU / GPU / DRAM / ANE), how hot things
run, whether the fans are keeping up, and how much network and disk traffic
flows — sampled every second, drawn as live graphs, and exportable as a single
settings file. Everything works without sudo because every metric comes from a
sudoless API (see [RESEARCH.md](RESEARCH.md) for the exact recipe of each one).

## Features (v0.5)

| Section | Data | Source API (sudoless) |
|---|---|---|
| System | chip, model, macOS, cores, RAM, uptime, **thermal pressure state** | `sysctl`, `ProcessInfo` |
| CPU | total + per-core utilization %, live graph, per-core bars **with % digits** | `host_statistics64` / `host_processor_info` |
| Memory | used/wired/compressed/purgeable, swap, memory pressure, live graph | `host_statistics64`, `sysctl vm.*` |
| GPU | **utilization %** + system memory in use/allocated, two live graphs | IOKit `AGXAccelerator` → `PerformanceStatistics` |
| Temperatures | CPU/GPU sensor names + °C, **SSD (NAND) temperature**, CPU/GPU series on one graph | IOHID temperature sensors (0xff00/5) |
| Fans | every fan's RPM on **one multi-color graph** + min/max limits | AppleSMC (`F<i>Ac` keys) |
| Power | chip/CPU/GPU/DRAM/DCS/ANE/GPU-SRAM watts **+ wall/adapter input power**, multi-rail graph | IOReport "Energy Model" deltas, AppleSMC (`PDTR`) |
| Memory Bandwidth | read/write GB/s across all memory channels, live graph | IOReport AMC counters |
| Disks | per-volume capacity + read/write rates overlaid on one graph | `statfs`, IOBlockStorageDriver statistics |
| Network | rx/tx rates overlaid on one graph + 64-bit totals | `sysctl net.route` / IFMIB counters |
| Processes | count, top CPU (**10 s average**, list refreshes every 5 s), top memory | `libproc` |

What's new since v0.4:

- **Grafana-style hover crosshair** — moving the mouse over any graph draws
  a vertical guide at the cursor with a marker dot and a **value chip**
  showing what each series reads at that exact time; the crosshair sits
  above lines and legends and disappears on exit.
- **Four new indicators** — **wall/adapter input power** (SMC `PDTR`, the
  total system draw including conversion losses — reads higher than the chip
  rails), **SSD (NAND) temperature** (captured from the storage sensors that
  used to be excluded, shown on the Disks card), **thermal pressure state**
  (nominal/fair/serious/critical from `ProcessInfo`, shown on the System
  card), and **memory bandwidth** (read/write GB/s over all 255 AMC
  channels, in its own widget and status-bar segment).
- **Status bar, fixed geometry** — all fans are listed with **full RPM
  numbers** (no `K` abbreviation), and every field is a constant-width
  monospaced slot, so the menu-bar item no longer changes length as values
  tick. The per-widget *Status bar* checkbox now only appears for widgets
  that can actually render in the menu bar (System and Processes cannot).
- **Power card shows its numbers** — the card header carries the chip watt
  value and the detail line lists every rail plus the wall-power reading.
- **Bigger, clearer graphs** — every graph is **50 % taller** (56 → 84 pt),
  and the CPU per-core bars now carry their percentage digits underneath.
- **Settings polish** — 20 pt padding between the content and the window
  edges; settings files from older versions keep loading (a tolerant decoder
  fills in keys added since — schema version 4); new rows for the SSD
  temperature patterns and the wall-power SMC key.

![Settings window](screenshots/settings.png)

## Build & run

Requires only the Command Line Tools (`xcode-select --install`), macOS 13+
on Apple Silicon.

```bash
./build.sh                 # → build/MacNativeMonitor.app (ad-hoc signed)
open build/MacNativeMonitor.app
```

Headless verification (prints one JSON sample, exit 0 = OK):

```bash
./build/MacNativeMonitor.app/Contents/MacOS/MacNativeMonitor --selftest
```

The app has no icon-less daemon: it runs as a regular windowed app plus a
menu-bar status item. Configuration lives in
`~/Library/Application Support/MacNativeMonitor/settings.json` and can be
exported/imported as a single JSON file (Settings ▸ Export…/Import…). The file
carries sensor addresses and keys — temperature sensor-name patterns, fan SMC
key formats, the GPU utilization key — so a configuration tuned for one Mac
model can be shipped to another.

## Technical details

- **Language** — Swift (compiled directly with `swiftc` from the Command Line
  Tools; no Xcode project, no SPM, no third-party packages).
- **UI** — pure AppKit: `NSWindow` + custom widget cards, hand-drawn
  `NSView`-subclassed charts (`GraphView`) with grid, axes and legends;
  `NSToolbar` with icon-only items; `NSStatusItem` for the menu bar.
- **Sensor access** — a hand-written C shim (`Sources/include/shim.h`)
  declares the *private* Apple interfaces and is exposed to Swift through a
  `module.modulemap` (`import Shim`):
  - **IOReport** — "Energy Model" power rails (417 delta channels on M2
    Ultra), GPU statistics, and the AMC memory-bandwidth counters;
  - **IOKit** — `AGXAccelerator` `PerformanceStatistics` (GPU memory +
    utilization), `IOBlockStorageDriver` disk I/O statistics;
  - **AppleSMC** (`IOConnectCallStructMethod`) — fan RPM/min/max and
    wall/adapter input power (`PDTR`), through one shared reader;
  - **IOHIDEventSystem** — temperature sensors (usage page 0xff00/5);
  - **sysctl / libproc / host_statistics64** — CPU ticks, RAM breakdown,
    network IFMIB counters, process table.
- **Architecture** — one file per sampler (`Sources/Modules/*.swift`)
  returning plain value structs; `Sampler.swift` orchestrates ticks on a
  background queue and owns the rolling time-based history (buffer sized to
  the configured graph timeframe, hard memory cap); `Sources/UI/` is pure
  AppKit; widgets are built from a registry so they can be shown/hidden/
  reordered from Settings. Two-sample deltas compute watts/rates; the first
  tick only primes baselines.
- **Settings** — one versioned JSON document (`schemaVersion`), tolerant
  decode (unknown/missing keys fall back to defaults), validated export/import.
- **Verification** — `--selftest` prints one pretty-printed JSON sample of
  every sensor and exits 0; metrics were cross-checked against
  [macmon](https://github.com/vladkens/macmon) (see [RESEARCH.md](RESEARCH.md)).

## Roadmap

- [x] v0.1 — CPU/RAM/GPU-mem/temps/fans/power-rails/disks/net/processes, menu-bar readout, `--selftest`
- [x] v0.2 — widget system (registry-driven cards), settings JSON export/import, dark/light/system appearance, resizable window
- [x] v0.3 — graphs for every metric with axes/grid/legend, multi-series overlays (fans, net, disks, power rails), GPU utilization graph, persisted window size, per-widget menu-bar indicators, icon-only toolbar
- [x] v0.4 — two-column layout at wide widths, graph timeframe dropdown, smooth 30 Hz graph scrolling, 10 s-average process list (5 s refresh), Save-only persistence with unsaved-changes prompt, immediate-effect controls, generated app icon
- [x] v0.5 — Grafana-style hover crosshair with value chips, wall power (SMC `PDTR`) + SSD temperature + thermal-pressure state + memory-bandwidth indicators, full-fan status-bar readout with fixed-width fields, graphs 50 % taller, per-core digits, settings padding + tolerant decoding (schema 4)
- [ ] next — CPU P/E cluster grouping + per-cluster frequency, GPU frequency, battery, window profiles (named size/placement presets), per-process network, launch-at-login, signed + notarized releases

## Credits / prior art

Nothing here was invented from scratch — every sensor recipe was read in an
existing open-source monitor first, then ported (exact map in
[RESEARCH.md](RESEARCH.md)):

- [macmon](https://github.com/vladkens/macmon) (MIT) — IOReport Energy Model power rails, IFMIB 64-bit network counters, disk I/O statistics, CPU tick sampling, AGXAccelerator memory keys, chip/SoC detection
- [SwiftTempBar](https://github.com/sriecains/SwiftTempBar) (MIT) — SMC fan reader (`FNum`/`F<i>Ac`/`F<i>Mn`/`F<i>Max`, `fpe2` decoding), IOHID temperature sensor matching & name predicates
- [siligpu](https://github.com/hable/siligpu) — IOReport private header declarations used by the C shim
- [Stats](https://github.com/exelban/stats), [iStat Menus](https://bjango.com/mac/istatmenus/), [htop](https://htop.dev/), [nvtop](https://github.com/Syllo/nvtop) — metric lists & UX conventions

## Built with

- **Model:** Qwen4-35B-A3B-U-43GB (running locally via MLX on the target machine)
- **Harness:** [Hermes Agent](https://hermes-agent.nousresearch.com/docs) (Nous Research)
- **Machine:** Mac14,14 — Apple M2 Ultra, 24 cores, 64 GB, macOS 26.7

The whole app — samplers, C shim, UI, settings, build script, docs — was
designed and written by the model above through the Hermes Agent harness, with
each sensor recipe validated on real hardware against `macmon` output.

## License

MIT — see [LICENSE](LICENSE).
