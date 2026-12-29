#!/usr/bin/env bash
set -euo pipefail

version=$(sed -n 's/^ *\.version = "\([^"]*\)",$/\1/p' build.zig.zon)
if [[ ! $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || $GITHUB_REF_NAME != "v$version" ]]; then
  echo "The release tag must match the version in build.zig.zon." >&2
  exit 1
fi

umask 077
signing_dir=$(mktemp -d)
trap 'rm -rf "$signing_dir"' EXIT
printf '%s\n' "${SLATEJUMP_UPDATE_KEY:?Set SLATEJUMP_UPDATE_KEY to the Oriel signing key}" > "$signing_dir/key"
unset SLATEJUMP_UPDATE_KEY
umask 022

sign() {
  local target=$1 format=$2 asset=$3
  zig build sign-update -- "dist/$asset" \
    --app-id io.github.highercomve.Slatejump --version "$version" \
    --target "$target" --format "$format" \
    --url "https://github.com/$GITHUB_REPOSITORY/releases/download/$GITHUB_REF_NAME/$asset" \
    --key "$signing_dir/key" --out "$signing_dir/$target.json"
}

sign x86_64-linux raw.gz slatejump-x86_64-linux.gz
sign aarch64-macos app.tar.gz slatejump-aarch64-macos.app.tar.gz
zig build combine-manifests -- "$signing_dir/x86_64-linux.json" "$signing_dir/aarch64-macos.json" \
  --pub-date "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --out dist/latest.json
