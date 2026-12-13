# Source

Mac Native Monitor is a native macOS system monitor written in Swift +
AppKit. This archive ships the built app; the source lives on GitHub:

**https://github.com/SergeyFM/MacNativeMonitor**

## What's in the repository
- `Sources/` — the app: AppKit UI (cards, graphs, bars), samplers (CPU,
  GPU, memory, disks, network, fans, temperatures, power rails via
  IOReport/IOKit/AppleSMC), settings store with a versioned JSON schema.
- `Sources/include/` — C shim (module map) for the IOReport/IOKit/SMC calls.
- `tools/` — `readme_html.py` (README.md → self-contained README.html),
  `make_icon.swift` (app icon generation).
- `research/` — measurement notes (DVFS tables, GPU parameters, bandwidth).
- `build.sh` — the whole build.

## Building
Command Line Tools only — no Xcode project, no sudo, no kernel extensions:

```sh
./build.sh            # → build/MacNativeMonitor.app (ad-hoc signed)
./build/MacNativeMonitor.app/Contents/MacOS/MacNativeMonitor --selftest
```

The selftest prints one JSON sample on stdout and exits 0; absent sensor
values arrive as `null`, so a Mac without a channel still validates.

## License
See `LICENSE` in the repository.