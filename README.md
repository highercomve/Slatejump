# Oriel Launcher

A keyboard-driven launcher for Hyprland. It uses Zig and compiled `.oriel` views and exits when dismissed or when an action succeeds.

The Hyprland shortcut starts it with Cairo and drops the session's GLX vendor override to avoid loading unused graphics libraries. Applications opened from the launcher receive the original graphics settings.

| Key | Action |
| --- | --- |
| Super+Space | Open Oriel Launcher |
| Super+Ctrl+Enter | Open Rofi |
| F1 | Search installed applications or enter a calculation such as `20% off 150` |
| F2 | Search existing `cliphist` entries |
| F3 | Search open Hyprland windows |
| Up / Down | Select a result |
| Enter | Launch an app, copy a result, or focus a window |
| Escape | Close the launcher |

## Build and install

Requires Zig 0.16.0, GTK 4, GIO, gtk4-layer-shell, and the `cliphist` and `wl-copy` tools for clipboard actions. Oriel is pinned in `build.zig.zon`.

```sh
cd apps/oriel-launcher
zig build test -Doptimize=ReleaseFast
zig build -Doptimize=ReleaseFast
install -Dm755 zig-out/bin/oriel-launcher "$HOME/.local/bin/oriel-launcher"
hyprctl reload
```

## Validation

```sh
zig build atlas -- --check warn
zig build ward-check -- --check warn
zig build test -Doptimize=ReleaseSafe
zig build -Dheap_leak_check=true -Doptimize=ReleaseSafe -p zig-out/heap-check
GSK_RENDERER=cairo zig-out/heap-check/bin/oriel-launcher
```

ZigAtlas and Zigward write reports under `zig-out/atlas` and `zig-out/ward-check`. The provider tests use Zigward to fail each allocation in turn. The diagnostic launcher checks its own Zig allocations after the window closes.

Add `-Dframework_heap_leak_check=true` to check Oriel's heap separately. Oriel 0.23.4 retains the Linux overlay list's backing allocation at shutdown, which the framework check reports.
