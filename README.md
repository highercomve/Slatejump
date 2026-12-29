# Slatejump

<img src="assets/icon.png" width="112" height="112" alt="Slatejump logo">

A keyboard-driven launcher for Linux and macOS. It uses Zig and compiled `.oriel` views and exits when dismissed or when an action succeeds.

On Linux, Slatejump runs with Cairo. Its startup script drops the session's GLX vendor override to avoid loading unused graphics libraries, and apps it opens receive the original graphics settings.

| Key | Action |
| --- | --- |
| F1 | Search installed applications or enter a calculation such as `20% off 150` |
| F2 | Search and preview `cliphist` text and images where clipboard history is available |
| F3 | Search open windows |
| Tab / Shift+Tab | Cycle forward or backward through the available modes |
| F4 | Check for updates, then install and restart |
| Up / Down | Select a result |
| Enter | Launch an app, copy a result, or focus a window |
| Escape | Close the launcher |

## Install

Download and run [install.sh](https://github.com/highercomve/Slatejump/releases/latest/download/install.sh). It selects the package for your platform and verifies its SHA-256 checksum. On macOS it also verifies the app's code signature.

```sh
curl -fLO https://github.com/highercomve/Slatejump/releases/latest/download/install.sh
sh install.sh
```

To install a specific release, pass its tag, for example `sh install.sh v0.2.6`.

For a manual install, download a package from [GitHub Releases](https://github.com/highercomve/Slatejump/releases).

- **Linux x86_64.** Extract `slatejump-x86_64-linux.tar.gz` into an empty directory and run `./scripts/install.sh`. The installer places the launcher in `~/.local/bin/slatejump`. Install GTK 4 and gtk4-layer-shell using your system package manager.
- **macOS Apple Silicon.** Open the DMG and copy Slatejump to `~/Applications`. Grant Slatejump Accessibility permission to list and focus windows on macOS.

### Build from source on Linux

Requires Zig 0.16.0, GTK 4, GIO, Wayland with `wayland-scanner`, and XCB. Install gtk4-layer-shell where supported, plus `cliphist` and `wl-copy` for clipboard actions. Oriel is pinned in `build.zig.zon`.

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

### Build from source on macOS

Install Zig 0.16.0 and the Xcode command-line tools, then run:

```sh
zig build test -Doptimize=ReleaseSafe
zig build package-app package-dmg -Doptimize=ReleaseSafe -Dmacos-sign-identity=-
```

The app and disk image are under `zig-out/package`. The app is ad-hoc signed with the hardened runtime. Apple notarization requires a Developer ID signature.

## Clipboard previews

Open Clipboard with F2 or Tab. Move through the results with the arrow keys or click a row to preview the selected clip. Press Enter to copy the original clip. Slatejump loads one preview at a time and scales images to fit the pane.

## Window switching

Use Tab to reach Windows, search for a window, and press Enter to focus that exact window. Slatejump uses the Wayland foreign toplevel management protocol on Hyprland, Sway, and compatible compositors, EWMH on X11, and the Accessibility API on macOS.

GNOME Wayland uses the bundled Shell extension. Copy it into your user extensions directory, sign out and back in, and enable it.

```sh
mkdir -p ~/.local/share/gnome-shell/extensions
cp -R gnome/slatejump-windows@highercomve.github.io ~/.local/share/gnome-shell/extensions/
gnome-extensions enable slatejump-windows@highercomve.github.io
```

On macOS, add Slatejump in **System Settings → Privacy & Security → Accessibility**, then reopen the launcher.

## Updates and releases

Press F4 or select **Check for updates** to check the latest GitHub release. Slatejump uses Oriel's updater to verify the signed manifest and package before replacing the installed executable on Linux or the app bundle on macOS. Select **Restart** to open the new version. Install Slatejump in a location your user can write to.

GitHub Actions builds and tests Linux x86_64 and macOS Apple Silicon on every pull request and push to `main`. A tag that matches the version in `build.zig.zon`, such as `v0.2.8`, publishes both installers and a shared `latest.json` for Oriel. The release job signs the manifest using the `SLATEJUMP_UPDATE_KEY` repository secret. The matching public key is embedded in the launcher.

## Validation

```sh
zig build atlas -- --check warn
zig build ward-check -- --check warn
zig build test -Doptimize=ReleaseSafe
zig build -Dheap_leak_check=true -Doptimize=ReleaseSafe -p zig-out/heap-check
GSK_RENDERER=cairo zig-out/heap-check/bin/slatejump
```

ZigAtlas and Zigward write reports under `zig-out/atlas` and `zig-out/ward-check`. The provider tests use Zigward to fail each allocation in turn. The diagnostic launcher checks its own Zig allocations after the window closes.

Add `-Dframework_heap_leak_check=true` to check Oriel's heap separately. For a development build of Oriel, point the `.oriel` entry in `build.zig.zon` at that checkout.
