import AppKit

// Headless verification mode: build/MacNativeMonitor.app/Contents/MacOS/MacNativeMonitor --selftest
// Samples every module twice (to produce delta-based rates), prints one JSON
// document with all readings, and exits 0 on success / 1 if a module failed.
if CommandLine.arguments.contains("--selftest") {
    exit(SelfTest.run())
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
