#!/bin/sh
set -eu

repo_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
binary=${1:-"$repo_dir/zig-out/bin/slatejump"}
data_dir=${XDG_DATA_HOME:-"$HOME/.local/share"}
desktop_id=io.github.highercomve.Slatejump
icon="$data_dir/slatejump/icon.png"
desktop_dir="$data_dir/applications"

install -Dm755 "$binary" "$HOME/.local/libexec/slatejump"
install -Dm755 "$repo_dir/scripts/slatejump" "$HOME/.local/bin/slatejump"
shortcut="$(dirname -- "$binary")/slatejump-shortcut"
if [ -x "$shortcut" ]; then
    install -Dm755 "$shortcut" "$HOME/.local/bin/slatejump-shortcut"
fi
install -Dm644 "$repo_dir/assets/icon.png" "$icon"
mkdir -p "$desktop_dir"
cat > "$desktop_dir/$desktop_id.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Slatejump
Comment=Keyboard launcher for Hyprland
Exec="$HOME/.local/bin/slatejump"
Icon=$icon
Terminal=false
Categories=Utility;
EOF
