# v0.14.0 — GPU MHz graph, compact header, self-contained release

**v0.14.0** — the GPU chart now plots the raw clock in MHz (the utilization %
stays in the value row), the window header is shorter and carries the version,
and the release ships as one clean self-contained archive.

![Main window](https://github.com/SergeyFM/MacNativeMonitor/releases/download/v0.14.0/main-window.png)
![Dark mode](https://github.com/SergeyFM/MacNativeMonitor/releases/download/v0.14.0/main-window-dark.png)

## What's new in v0.14.0

### GPU: frequency graph in absolute MHz
- The first GPU chart plots the **GPU clock in MHz** (axis pinned to the
  DVFS table's top state, +5% headroom) instead of utilization % and
  "% of max" series — the percentage belongs to the readout, the curve
  belongs to the clock.
- The value row is unchanged: `GPU 836 MHz (5%) · Memory: 40.7 GB in use /
  48.6 GB allocated`.
- The memory chart is unchanged: in-use as % of the GPU's allocated pool.

### GPU memory allocated — what the number means
- On Apple Silicon there is no separate VRAM: the GPU takes pages from the
  same physical DRAM pool as the CPU (unified memory architecture).
- `Alloc system memory` (IOKit `AGXAccelerator` → `PerformanceStatistics`,
  the same value `nvtop`/`macmon` show) is the footprint the AGX driver has
  reserved from system RAM for GPU use: window/framebuffer IOSurfaces,
  textures, compute buffers, command rings, video decode buffers, driver
  pools — including pages that are allocated but idle.
- `In use system memory` is the portion actively mapped and touched right
  now; the difference is reserved-but-idle surface memory the allocator has
  not returned yet.
- A big allocation (47–49 GiB on a 64 GiB Mac) is normal: the allocator
  reserves lazily and every process' surfaces (Chrome tabs, WindowServer,
  this app) count toward it; under pressure the driver frees and compresses
  instead of hitting a "VRAM full" wall like a discrete card would.

### Window header
- `unifiedCompact` toolbar style: same single row of title + buttons,
  shorter metrics; the content top margin dropped 12 pt → 6 pt.
- The title bar now reads **Mac Native Monitor v0.14.0**.

### Release packaging
- The release is **one archive** containing: `MacNativeMonitor.app`,
  `README.html`, `RELEASENOTES.md`, `settings-example.json`, `SOURCE.md`.
- `README.html` is **self-contained** — every screenshot embedded as a
  base64 data URI; it renders standalone with no sibling files.
- The archive is clean: no `.DS_Store`, no `__MACOSX`, no `._*` AppleDouble
  files.

## Compatibility
Apple Silicon Macs, macOS 13+. Built with Command Line Tools only
(`swiftc`, no Xcode project). Menu-bar mode: the app keeps running with the
window closed.

## Asset
`MacNativeMonitor-v0.14.0.zip` — SHA-256 published on the release page.