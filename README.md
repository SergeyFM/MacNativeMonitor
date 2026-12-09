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

## Features (v0.4)

| Section | Data | Source API (sudoless) |
|---|---|---|
| System | chip, model, macOS, cores, RAM, uptime | `sysctl` |
| CPU | total + per-core utilization %, live graph, per-core bars | `host_statistics64` / `host_processor_info` |
| Memory | used/wired/compressed/purgeable, swap, memory pressure, live graph | `host_statistics64`, `sysctl vm.*` |
| GPU | **utilization %** + system memory in use/allocated, two live graphs | IOKit `AGXAccelerator` → `PerformanceStatistics` |
| Temperatures | CPU/GPU sensor names + °C, CPU/GPU series on one graph | IOHID temperature sensors (0xff00/5) |
| Fans | every fan's RPM on **one multi-color graph** + min/max limits | AppleSMC (`F<i>Ac` keys) |
| Power | chip/CPU/GPU/DRAM/DCS/ANE/GPU-SRAM watts, multi-rail graph | IOReport "Energy Model" deltas |
| Disks | per-volume capacity + read/write rates overlaid on one graph | `statfs`, IOBlockStorageDriver statistics |
| Network | rx/tx rates overlaid on one graph + 64-bit totals | `sysctl net.route` / IFMIB counters |
| Processes | count, top CPU (**10 s average**, list refreshes every 5 s), top memory | `libproc` |

What's new since v0.3:

- **Two columns when the window is wide** — once the content area is at
  least 820 pt wide, widget cards pack into **two height-balanced columns**
  (catalog order preserved); narrowing the window falls back to one column.
- **Graph timeframe dropdown** — Settings ▸ General ▸ *Graph timeframe*
  (30 s … 1 h) sets the visible time window of **every** graph at once;
  axis labels rescale immediately. The setting applies as soon as you pick
  it — no Save needed.
- **Save semantics, hardened** — the button is now just **Save**, and
  closing the Settings window with unsaved changes asks **Save / Discard /
  Cancel**. Controls with an immediate effect (per-widget *Status bar*
  checkboxes, appearance, graph timeframe, refresh interval once committed)
  apply and persist right away; everything else is written to disk **only**
  when you press Save.
- **Smooth graph scrolling** — a shared 30 Hz repaint timer slides the
  charts between sampler ticks, so motion stays fluid even at the 0.2 s
  refresh interval; the timer sleeps when no graph is on screen.
- **Process list: 10 s CPU averages** — the table refreshes every 5 s and
  the CPU column shows each process's average utilization over the previous
  10 s (noted in the list footer), so transient spikes stop jittering the
  rankings.
- **App icon** — generated programmatically (`tools/make_icon.swift` →
  `img/`: `AppIcon.icns`, `AppIcon.iconset`, `logo-512.png`), embedded in
  the app bundle, and used as the logo above.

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
    Ultra) and GPU statistics;
  - **IOKit** — `AGXAccelerator` `PerformanceStatistics` (GPU memory +
    utilization), `IOBlockStorageDriver` disk I/O statistics;
  - **AppleSMC** (`IOConnectCallStructMethod`) — fan RPM/min/max;
  - **IOHIDEventSystem** — temperature sensors (usage page 0xff00/5);
  - **sysctl / libproc / host_statistics64** — CPU ticks, RAM breakdown,
    network IFMIB counters, process table.
- **Architecture** — one file per sampler (`Sources/Modules/*.swift`)
  returning plain value structs; `Sampler.swift` orchestrates ticks on a
  background queue and owns rolling 120-sample history; `Sources/UI/` is pure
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
