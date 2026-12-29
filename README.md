# Slatejump

<img src="assets/icon.png" width="112" height="112" alt="Slatejump logo">

A keyboard-driven launcher for Hyprland. It uses Zig and compiled `.oriel` views and exits when dismissed or when an action succeeds.

Slatejump runs with Cairo. Its startup script drops the session's GLX vendor override to avoid loading unused graphics libraries, and apps it opens receive the original graphics settings.

| Key | Action |
| --- | --- |
| F1 | Search installed applications or enter a calculation such as `20% off 150` |
| F2 | Search existing `cliphist` entries |
| F3 | Search open Hyprland windows |
| Up / Down | Select a result |
| Enter | Launch an app, copy a result, or focus a window |
| Escape | Close the launcher |

## Build and install

Requires Zig 0.16.0, GTK 4, GIO, gtk4-layer-shell, and the `cliphist` and `wl-copy` tools for clipboard actions. Oriel is pinned in `build.zig.zon`.

```sh
zig build test -Doptimize=ReleaseFast
zig build -Doptimize=ReleaseFast
./scripts/install.sh
```

Bind an unused shortcut or replace an existing launcher binding. For Lua-based Hyprland, add this binding.

```lua
hl.bind("SUPER + SPACE", hl.dsp.exec_cmd("~/.local/bin/slatejump"), { description = "Open Slatejump" })
```

For Hyprlang, use this form.

```ini
bind = SUPER, SPACE, exec, ~/.local/bin/slatejump
```

```sh
hyprctl reload
```

## Validation

```sh
zig build atlas -- --check warn
zig build ward-check -- --check warn
zig build test -Doptimize=ReleaseSafe
zig build -Dheap_leak_check=true -Doptimize=ReleaseSafe -p zig-out/heap-check
GSK_RENDERER=cairo zig-out/heap-check/bin/slatejump
```

ZigAtlas and Zigward write reports under `zig-out/atlas` and `zig-out/ward-check`. The provider tests use Zigward to fail each allocation in turn. The diagnostic launcher checks its own Zig allocations after the window closes.

Add `-Dframework_heap_leak_check=true` to check Oriel's heap separately. For a development build of Oriel, point the `.oriel` entry in `build.zig.zon` at that checkout. The pinned 0.23.4 release retains the Linux overlay list's backing allocation at shutdown.
