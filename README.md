# Slatejump

<img src="assets/icon.png" width="112" height="112" alt="Slatejump logo">

A keyboard-driven launcher for Linux and macOS. It uses Zig and compiled `.oriel` views and exits when dismissed or when an action succeeds. The window adjusts to the result count and widens for clipboard previews. It resizes instantly when GTK animations are disabled or macOS Reduce Motion is enabled.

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

## Install from GitHub Releases

The release installer supports **Linux x86_64** and **macOS Apple Silicon**. Run these commands in a terminal. [Download install.sh](https://github.com/highercomve/Slatejump/releases/latest/download/install.sh)

```sh
curl -fLO https://github.com/highercomve/Slatejump/releases/latest/download/install.sh
sh install.sh
```

The script installs the latest published release for your platform and checks the package's SHA-256 checksum. On macOS it also verifies the app's code signature. To install a specific version, pass its release tag, for example `sh install.sh v0.2.6`.

### Launch on Linux

Install GTK 4 through your system package manager. On compositors that support Wayland layer shell, install gtk4-layer-shell for the launcher overlay. Clipboard history uses `cliphist` and `wl-copy`.

Run `~/.local/bin/slatejump` or open Slatejump from your app menu. To bind **Super+Space** on Hyprland, use the example for your config format.

**Lua**

```lua
hl.bind("SUPER + SPACE", hl.dsp.exec_cmd("~/.local/bin/slatejump"), { description = "Open Slatejump" })
```

**Hyprlang**

```ini
bind = SUPER, SPACE, exec, ~/.local/bin/slatejump
```

After saving the binding, run `hyprctl reload`.

### Launch on macOS

Open `~/Applications/Slatejump.app` in Finder. To enable window switching, grant Slatejump access in **System Settings → Privacy & Security → Accessibility**, then reopen it.

### Configure a global shortcut

Run `slatejump-shortcut init` to create `~/.config/slatejump/config.conf`, then edit the shortcut. The Mac executable path is shown below. Slatejump uses `$XDG_CONFIG_HOME/slatejump/config.conf` when that variable is set to an absolute path. Running `init` again preserves your existing file.

```ini
# Global shortcut for opening Slatejump
open = Ctrl+Alt+Space
```

The default is **Ctrl+Alt+Space**. Use one or more of `Ctrl`, `Alt`, `Shift` and `Super`, plus a letter, number, `Space`, `Return`, `Escape`, `Tab` or `F1`–`F12`. On Mac, `Alt` means Option and `Super` means Command. Letter and number shortcuts use the corresponding US ANSI physical key positions on Mac.

**macOS.** Install the per-user login helper from the app bundle. Run `install` again after changing the config. This starts a small shortcut listener in your graphical login session. It opens the app when you release the shortcut, and Slatejump exits as usual when dismissed.

```sh
shortcut="$HOME/Applications/Slatejump.app/Contents/MacOS/slatejump-shortcut"
"$shortcut" init
# Edit the config before installing if you want a different shortcut.
"$shortcut" install
"$shortcut" status
```

Use `"$shortcut" remove` to turn it off. If registration fails, check `~/Library/Logs/Slatejump/shortcut.log` and choose a combination that is free in System Settings. Adjust the path if you installed the app elsewhere.

**GNOME.** Run `~/.local/bin/slatejump-shortcut apply-gnome` from your desktop session after saving the config. This installs or updates Slatejump’s custom shortcut. Use `remove-gnome` to remove it.

**Hyprland and Sway.** Run `~/.local/bin/slatejump-shortcut show` for the matching binding. Put it in your compositor config and reload it. Replace the previous Slatejump binding when changing keys.

**Other Linux desktops.** Use the combination printed by `show` and set `~/.local/bin/slatejump` as the command in your desktop’s custom shortcut settings. Linux desktop bindings launch Slatejump on demand.

If you upgraded from an older Linux version with the in-app updater, run the release installer once to install the separate `slatejump-shortcut` tool.

### Manual installation

Download the package for your platform. [GitHub Releases](https://github.com/highercomve/Slatejump/releases)

- **Linux x86_64.** Extract `slatejump-x86_64-linux.tar.gz` into an empty directory. From that directory, run `sh scripts/install.sh`.
- **macOS Apple Silicon.** Open the DMG and drag Slatejump into `~/Applications`.

## Build from source

### Linux

Requires Zig 0.16.0, GTK 4, GIO, Wayland with `wayland-scanner`, and XCB. Oriel is pinned in `build.zig.zon`.

```sh
zig build test -Doptimize=ReleaseFast
zig build -Doptimize=ReleaseFast
sh scripts/install.sh
```

### macOS

Install Zig 0.16.0 and the Xcode command-line tools, then run the build.

```sh
zig build test -Doptimize=ReleaseSafe
zig build package-app package-dmg -Doptimize=ReleaseSafe -Dmacos-sign-identity=-
```

The app and disk image are under `zig-out/package`. The app is ad-hoc signed with the hardened runtime. Apple notarization requires a Developer ID signature.

## Clipboard previews

Open Clipboard with F2 or Tab. Move through the results with the arrow keys or click a row to preview the selected clip. Press Enter to copy the original clip. Slatejump loads one preview at a time and scales images to fit the pane.

## Window switching

Use Tab or F3 to reach Windows. Search by window title, app display name, or a combination, then press Enter to focus the selected window. On Linux, Slatejump looks up display names in the installed desktop entries and also searches the reported app ID or window class. It uses the Wayland foreign toplevel management protocol on Hyprland, Sway, and compatible compositors, EWMH on X11, and the Accessibility API on macOS.

GNOME Wayland uses the bundled Shell extension. Copy it into your user extensions directory, sign out and back in, and enable it.

```sh
mkdir -p ~/.local/share/gnome-shell/extensions
cp -R gnome/slatejump-windows@highercomve.github.io ~/.local/share/gnome-shell/extensions/
gnome-extensions enable slatejump-windows@highercomve.github.io
```

## Updates and releases

Press F4 or select **Check for updates** to check the latest GitHub release. Slatejump uses Oriel's updater to verify the signed manifest and package before replacing the installed executable on Linux or the app bundle on macOS. Select **Restart** to open the new version. Install Slatejump in a location your user can write to.

GitHub Actions builds and tests Linux x86_64 and macOS Apple Silicon on every pull request and push to `main`. A tag that matches the version in `build.zig.zon`, such as `v0.2.13`, publishes both installers and a shared `latest.json` for Oriel. The release job signs the manifest using the `SLATEJUMP_UPDATE_KEY` repository secret. The matching public key is embedded in the launcher.

## Validation

```sh
zig build atlas -- --check warn
zig build ward-check -- --check warn
zig build test -Doptimize=ReleaseSafe
zig build -Dheap_leak_check=true -Doptimize=ReleaseSafe -p zig-out/heap-check
GSK_RENDERER=cairo zig-out/heap-check/bin/slatejump
```

ZigAtlas writes the project dependency and diagnostics report under `zig-out/atlas`. Zigward's `ward-check` step runs the ZigAtlas static analyzer on the same source files and writes its report under `zig-out/ward-check`. Zigward also runs the provider allocation-failure test as part of `zig build test`. The diagnostic launcher checks its own Zig allocations after the window closes.

Add `-Dframework_heap_leak_check=true` to check Oriel's heap separately. For a development build of Oriel, point the `.oriel` entry in `build.zig.zon` at that checkout.

## License

Slatejump is released under the [MIT license](LICENSE).
