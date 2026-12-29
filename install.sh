#!/bin/sh
set -eu

repository=https://github.com/highercomve/Slatejump
case "$(uname -s):$(uname -m)" in
    Linux:x86_64) package=slatejump-x86_64-linux.tar.gz ;;
    Darwin:arm64) package=slatejump-aarch64-macos.app.tar.gz ;;
    *) printf '%s\n' 'Slatejump releases support Linux x86_64 and macOS Apple Silicon.' >&2; exit 1 ;;
esac

if [ "$#" -gt 1 ]; then
    printf '%s\n' 'Usage: sh install.sh [vMAJOR.MINOR.PATCH]' >&2
    exit 1
fi

get() {
    curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' "$@"
}

tag=${1:-}
tag_url="$repository/releases/tag/"
if [ -z "$tag" ]; then
    release_url=$(get --output /dev/null --write-out '%{url_effective}' "$repository/releases/latest")
    tag=${release_url#"$tag_url"}
fi
if ! printf '%s\n' "$tag" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$'; then
    printf '%s\n' 'Expected a release tag such as v0.2.6.' >&2
    exit 1
fi

workdir=$(mktemp -d "${TMPDIR:-/tmp}/slatejump-install.XXXXXX")
staging=
lock=
target=

cleanup() {
    code=$?
    if [ -n "$staging" ]; then
        if { [ -e "$staging/previous.app" ] || [ -L "$staging/previous.app" ]; } &&
            [ ! -e "$target" ] && [ ! -L "$target" ]; then
            if ! mv "$staging/previous.app" "$target"; then
                printf 'Restore your previous copy from %s/previous.app\n' "$staging" >&2
                staging=
                code=1
            fi
        fi
        if [ -n "$staging" ]; then rm -rf "$staging"; fi
    fi
    if [ -n "$lock" ]; then rmdir "$lock"; fi
    rm -rf "$workdir"
    exit "$code"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

base="$repository/releases/download/$tag"
printf 'Downloading Slatejump %s\n' "$tag"
get --output "$workdir/SHA256SUMS" "$base/SHA256SUMS"
get --output "$workdir/$package" "$base/$package"

expected=$(awk -v file="$package" '$2 == "./" file || $2 == file {print $1}' "$workdir/SHA256SUMS")
if command -v sha256sum >/dev/null 2>&1; then
    checksum=$(sha256sum "$workdir/$package")
else
    checksum=$(shasum -a 256 "$workdir/$package")
fi
if [ -z "$expected" ] || [ "${checksum%% *}" != "$expected" ]; then
    printf '%s\n' 'The package failed its SHA-256 check.' >&2
    exit 1
fi

case "$package" in
    slatejump-x86_64-linux.tar.gz)
        tar -xzf "$workdir/$package" -C "$workdir"
        sh "$workdir/scripts/install.sh"
        printf 'Installed %s/.local/bin/slatejump\n' "$HOME"
        ;;
    *)
        apps_dir="$HOME/Applications"
        target="$apps_dir/Slatejump.app"
        mkdir -p "$apps_dir"
        if ! mkdir "$apps_dir/.slatejump-install.lock"; then
            printf '%s\n' 'Could not acquire the Slatejump installation lock.' >&2
            exit 1
        fi
        lock="$apps_dir/.slatejump-install.lock"
        staging=$(mktemp -d "$apps_dir/.slatejump-install.XXXXXX")
        tar -xzf "$workdir/$package" -C "$staging"
        /usr/bin/codesign --verify --deep --strict "$staging/Slatejump.app"
        if [ -e "$target" ] || [ -L "$target" ]; then
            mv "$target" "$staging/previous.app"
        fi
        mv "$staging/Slatejump.app" "$target"
        printf 'Installed %s\n' "$target"
        ;;
esac
