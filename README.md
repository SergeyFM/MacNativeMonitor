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

![Status-item right-click menu](screenshots/status-menu.png)

## What it is for

Activity Monitor tells you *which app* is busy. Mac Native Monitor tells you
*what the hardware is doing*: how hard the CPU and GPU work, how much power the
chip is pulling right now (per rail: CPU / GPU / DRAM / ANE), how hot things
run, whether the fans are keeping up, and how much network and disk traffic
flows — sampled every second, drawn as live graphs, and exportable as a single
settings file. Everything works without sudo because every metric comes from a
sudoless API (see [RESEARCH.md](RESEARCH.md) for the exact recipe of each one).

## Features (v0.16)

| Section | Data | Source API (sudoless) |
|---|---|---|
| System | chip, model, macOS, cores, RAM, uptime, **thermal pressure state** | `sysctl`, `ProcessInfo` |
| CPU | total + per-core utilization %, **P/E cluster grouping**, live graph, per-core bars **with % digits**, **per-cluster + GPU frequency chart (MHz)** | `host_statistics64` / `host_processor_info`, IOReport Core Perf States × `voltage-states*` DVFS tables |
| Memory | used/wired/compressed/purgeable in **GiB**, **pressure bar with Normal/Warning/Critical state**, compressed + swap-used rows, live graph | `host_statistics64`, `sysctl vm.*`, `kern.memorystatus_*` |
| GPU | **GPU MHz readout with utilization %**, frequency graph in **absolute MHz**, memory in use/allocated (GiB), two live graphs | IOKit `AGXAccelerator` → `PerformanceStatistics`, IOReport GPU Perf States |
| Temperatures | CPU/GPU sensor names + °C, **SSD (NAND) temperature**, CPU/GPU series on one graph | IOHID temperature sensors (0xff00/5) |
| Fans | every fan's RPM on **one multi-color graph** + min/max limits | AppleSMC (`F<i>Ac` keys) |
| Power | **total system draw as the headline (SMC `PDTR`)** + chip/CPU/GPU/DRAM/DCS/ANE/GPU-SRAM watts, multi-rail graph with a teal Total series | IOReport "Energy Model" deltas, AppleSMC (`PDTR`) |
| Memory Bandwidth | read/write GB/s across all memory channels, live graph | IOReport AMC counters |
| Disks | **one labeled row per volume (name · used/total · % + capacity bar)** — the boot APFS container's bar splits into its contents (Data/System/VM/Preboot/Recovery/Update), read/write rates overlaid on one graph | `diskutil apfs list -plist` (sudoless), `statfs`, IOBlockStorageDriver statistics |
| Network | rx/tx rates overlaid on one graph + 64-bit totals | `sysctl net.route` / IFMIB counters |
| Processes | count, top CPU (**10 s average**, list refreshes every 5 s), top memory | `libproc` |
| Memory Errors | **macOS memory-error ledger** (`memory_errors.db`: correctable/uncorrected counts) + unified-log memory-error entries | `sudo sqlite3 /private/var/db/mmaintenanced/memory_errors.db`, `system_profiler SPMemoryDataType` |
| System Errors | unified-log **E/F counts** (60 s window + totals), newest message, and a **filterable error-list window** (source + timeframe filters, hover-tipped columns, expandable rows, per-row web search) | `log show` in incremental slices |

What's new in v0.12–v0.14:

- **CPU P/E cluster grouping + live frequencies** — per-core bars are split
  into Efficiency/Performance clusters, and a frequency chart plots the
  cluster clocks (MHz) next to the GPU's, derived from IOReport Core Perf
  States residency × the SoC's `voltage-states*` DVFS tables (validated
  against `macmon`). The DVFS table keys are configurable per Mac in
  Settings ▸ Sensor model (schema 6).
- **GPU frequency graph in absolute MHz** — the GPU value row leads with the
  clock ("GPU 1338 MHz (97%)", utilization % included), and the chart plots
  the raw clock curve (MHz, axis pinned to the DVFS table's max state)
  instead of a percentage series.
- **Disks: one labeled row per volume** — every mounted volume gets a
  named row (name · used/total · % + capacity bar); the boot volume's bar
  still splits into its APFS container contents. Chart captions across the
  window explain what each graph plots.
- **Adaptive graph heights** — graphs grow/shrink to fill the window
  (within 60–140 pt), so both columns end flush with the window bottom
  instead of leaving dead space; the scroller takes over only when the
  caps run out.
- **RAM in GiB** — a "64 GB" Mac now reads 64 GB (64 GiB = 68.7 decimal GB
  used to round to "69"); memory rows and GPU memory use the binary unit,
  disk volumes keep decimal GB.
- **Fixes** — the right column no longer "jumps": the stretch surplus that
  used to inflate the first card of the shorter column now lands in an
  invisible bottom filler (and, better, in the graphs themselves).
- **GPU clock graph without a twin percentage series (v0.14)** — the GPU
  chart plots the raw MHz curve with its axis pinned to the DVFS table's
  maximum state, so idle and boost clocks stay comparable across timeframes;
  the utilization percentage stays in the value row ("GPU 1338 MHz (98%)").
- **Compact header with the version in it (v0.14)** — a single-line
  `.unifiedCompact` toolbar and the build version appended to the window
  title ("Mac Native Monitor v0.14.0"), read from the bundle so it cannot
  drift from Info.plist.
- **Self-contained README.html + one-file release archive (v0.14)** — the
  HTML document embeds its screenshots as base64 (one file, renders
  anywhere), and every release ships as a single clean zip holding exactly
  the app, README.html, RELEASENOTES.md, settings-example.json and SOURCE.md
  — no macOS metadata files inside.

What's new in v0.15:

- **Memory Errors & System Errors widgets** — two new indicators:
  - *Memory Errors* reports what the platform actually exposes. The ECC
    research probed SMC, IORegistry, IOReport, `sysctl`, `nvram` and
    `system_profiler`: on Apple Silicon (M2 Ultra) **no ECC error counters
    exist** — the "AMC Stats" `DCS RAS`/`DCS CAS` channels turn out to be
    DRAM row/column *command* counters (tens of thousands per second at
    idle), and the only ECC-named surface is the platform's
    `l2-ecc-correctable-panic` boot flag (L2 cache, not DRAM). What other
    projects do read is macOS's private **memory-error ledger**:
    `voltry-mac` queries `/private/var/db/mmaintenanced/memory_errors.db`
    (table `ecc_errors_v2`: addr/row/column/bank/count/correctable) through
    `sudo -u _mmaintenanced sqlite3`. The app adopts the same recipe —
    `sudo -n` + `sqlite3 -readonly -json`, degrading to the platform report
    when the db is unreachable — so the card reads
    `macOS memory error log: 0 corrected · 0 uncorrected errors` on a clean
    machine; Intel Macs, whose `SPMemoryDataType` carries per-module ECC
    error tables, get corrected/uncorrected counts from that report too.
  - *System Errors* shows macOS unified-log health: error (`messageType 16`)
    and fault (`17`) counts in a 60 s window, totals including a 15-minute
    pre-roll, and the newest message. The scanner reads `log show` in 15 s
    slices (a full 24 h scan is 1.6 M entries and times out), the first scan
    runs synchronously at launch, and the 60 s window weights each slice by
    its overlap so the pre-roll never lands wholly inside the window. The
    little list button next to the card title opens the **error-list
    window**: a live table of the retained entries (Time / Level / Process /
    Message) with a source filter — "All" plus every process seen in the
    ring, sorted by count; the selection survives rescan count changes —
    and a **timeframe filter** (last 10 min / hour / 24 h / all). Every
    column header carries a hover bubble explaining it (what `E` and `F`
    mean in Level, and so on); clicking a row expands its message to full
    width over multiple lines; the globe button at the right of each row
    opens the message as a Google search in the default browser.
- **`host_statistics64` count fix** — the app passed the SDK struct stride
  (104 `integer_t`) as the host_statistics64 buffer count; the kernel
  expects `HOST_VM_INFO64_COUNT` (62) and warned *every tick* ("count is
  larger than expected … likely a bug in MacNativeMonitor"). The System
  Errors widget was literally counting its own bug — now fixed.
- **Built-in defaults mirror the maintainer's live configuration** —
  appearance, refresh interval, graph window, window size, widget order and
  status-bar flags now compile in from his `settings.json` (re-synced at
  every release), and the new widgets append to the catalog for everyone.

![Settings window](screenshots/settings.png)

![Settings — sensor model & DVFS keys](screenshots/settings-sensors.png)

![Memory Errors & System Errors cards](screenshots/main-window-errors.png)

![Error-list window: timeframe filter set to "Last 10 min", expanded row, per-row web-search buttons](screenshots/errors-list.png)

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
menu-bar status item — a left click on the item opens or re-focuses the
window, a right click shows a small Settings… / About / Quit menu. Every
indicator enabled under Settings ▸ Widgets contributes one fixed-width
icon+value part to that item; rate parts read as `R/W` pairs (v0.16) and a
rolling-average window (Settings ▸ General ▸ Status smoothing) smooths every
value so single-sample spikes stop flickering the menu bar. Since v0.16e the
parts are monochrome **SF Symbols** (`bolt.fill`, `cpu`, `display`,
`thermometer`, `fanblades`, `network`, `memorychip`, `gauge.with.needle`,
`internaldrive` — the generally accepted small-size icon set) in a condensed
tabular-numeral font, the icon sits flush against its value and widgets join
with a uniform gutter, so the line is compact, evenly spaced and never
slides when a value changes digit count.
Configuration lives in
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
    Ultra), "Core Perf States" DVFS residency (cluster + GPU clocks), and
    the AMC memory-bandwidth counters;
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
- **Errors** — `Sources/Modules/Errors.swift`: an incremental unified-log
  scanner (`log show` slices, overlap-weighted 60 s window, synchronous
  first scan) plus a `system_profiler` ECC-report parser; both degrade to an
  honest "not exposed" line where the platform carries no counters.
- **Verification** — `--selftest` prints one pretty-printed JSON sample of
  every sensor and exits 0; metrics were cross-checked against
  [macmon](https://github.com/vladkens/macmon) (see [RESEARCH.md](RESEARCH.md)).

## Roadmap

- [x] v0.1 — CPU/RAM/GPU-mem/temps/fans/power-rails/disks/net/processes, menu-bar readout, `--selftest`
- [x] v0.2 — widget system (registry-driven cards), settings JSON export/import, dark/light/system appearance, resizable window
- [x] v0.3 — graphs for every metric with axes/grid/legend, multi-series overlays (fans, net, disks, power rails), GPU utilization graph, persisted window size, per-widget menu-bar indicators, icon-only toolbar
- [x] v0.4 — two-column layout at wide widths, graph timeframe dropdown, smooth 30 Hz graph scrolling, 10 s-average process list (5 s refresh), Save-only persistence with unsaved-changes prompt, immediate-effect controls, generated app icon
- [x] v0.5 — Grafana-style hover crosshair with value chips, wall power (SMC `PDTR`) + SSD temperature + thermal-pressure state + memory-bandwidth indicators, full-fan status-bar readout with fixed-width fields, graphs 50 % taller, per-core digits, settings padding + tolerant decoding (schema 4)
- [x] v0.8 — Settings drag-reorder for widgets (applies live, Save to keep), crosshair synchronized across all graphs, 3 h / 6 h timeframes with retained history + decimation, toolbar controls persist immediately
- [x] v0.9 — status line: icons flush against values, CPU icon, Power indicator
- [x] v0.10 — editable indicator descriptions: ⓘ editor per widget row in Settings, persisted per widget (schema 5), shown as hover tooltips in the main window
- [x] v0.11 — memory pressure/compressed/swap rows, segmented disk-space indicator with legend, click-to-open status item with right-click menu, total system power draw + Total graph series
- [x] v0.12 — CPU P/E cluster grouping, per-cluster + GPU frequency chart (IOReport Core Perf States × `voltage-states*` DVFS tables), GPU MHz readout, DVFS keys in Settings (schema 6)
- [x] v0.13 — labeled per-volume disk rows, chart captions, GPU frequency-% series, adaptive graph heights (fill-the-window with caps + scroll fallback), GiB RAM, two-column stretch fix
- [x] v0.14 — GPU MHz-only graph (axis pinned to the DVFS max, % in the value row), compact unified toolbar + version in the window title, self-contained README.html, single clean release archive (app, README.html, RELEASENOTES.md, settings-example.json, SOURCE.md)
- [x] v0.15 — Memory Errors & System Errors widgets (memory_errors.db ledger + ECC surfaces probed; incremental unified-log scan with overlap-weighted 60 s window + error-list window: source & timeframe filters, hover-tipped columns, expandable rows, per-row web search), `host_statistics64` count fix, built-in defaults mirror the maintainer's live settings
- [x] v0.16 — status line: Disks indicator = boot-volume free space + read/write rates, Network = globe icon with a simple `R/W` pair, Memory Bandwidth = read/write pair instead of a summed total; rolling-average smoothing for every menu-bar value with a Settings ▸ General window popup (schema 7)
- [x] v0.16c — status-line polish: even inter-widget gutters, constant-width right-aligned fields (the line no longer slides when a value changes digit count), 🧠 Memory + 💨 Bandwidth icons, smaller menu-bar font
- [x] v0.16d — brief description per indicator (gray label on the Settings row, hover tooltip in the main window; ⓘ edits brief + long description, schema 8); compact status line (2-space gutter, 4-char integer-mantissa fields, ~15 % narrower); 💭 replaces the Memory brain icon
- [x] v0.16e — status line on monochrome SF Symbols with a condensed tabular-numeral font (line 434 px, icon flush against values); Dock-tile reopen brings the window back; ⓘ sheet rebuilt (3-line description box + brief field)
- [ ] next — battery, window profiles (named size/placement presets), per-process network, launch-at-login, signed + notarized releases, GPU absolute parameters (Renderer/Tiler utilization, P-state + throttle reasons, memory latency — researched in [research/gpu-absolute-parameters.md](research/gpu-absolute-parameters.md))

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
