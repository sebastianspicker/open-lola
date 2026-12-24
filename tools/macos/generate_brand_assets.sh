#!/usr/bin/env bash
# Render and verify the checked-in Open LoLa social preview and macOS icon.
set -euo pipefail

mode="${1:-write}"
case "$mode" in
  write|--check)
    ;;
  *)
    echo "usage: $0 [write|--check]" >&2
    exit 2
    ;;
esac

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
asset_directory="$repository_root/.github/assets"
temporary_root="$(mktemp -d "${TMPDIR:-/tmp}/open-lola-brand-assets.XXXXXX")"
generated_icon="$temporary_root/OpenLoLa.icns"
generated_preview="$temporary_root/open-lola-social-preview.png"

# Remove only this run's temporary raster and icon intermediates.
cleanup() {
  rm -rf "$temporary_root"
}
trap cleanup EXIT

# Draw every size from the vector source; scaling one large picture down blurs the small ones.
for pixels in 16 32 64 128 256 512 1024; do
  swift "$repository_root/tools/macos/render_svg.swift" \
    "$asset_directory/open-lola-app-icon.svg" "$temporary_root/icon-$pixels.png" "$pixels" "$pixels"
done
swift "$repository_root/tools/macos/build_icns.swift" "$generated_icon" \
  "icp4=$temporary_root/icon-16.png" \
  "icp5=$temporary_root/icon-32.png" \
  "icp6=$temporary_root/icon-64.png" \
  "ic07=$temporary_root/icon-128.png" \
  "ic08=$temporary_root/icon-256.png" \
  "ic09=$temporary_root/icon-512.png" \
  "ic10=$temporary_root/icon-1024.png"
swift "$repository_root/tools/macos/render_svg.swift" \
  "$asset_directory/open-lola-social-preview.svg" "$generated_preview" 1280 640

if [[ "$mode" == "--check" ]]; then
  cmp -s "$generated_icon" "$asset_directory/OpenLoLa.icns" || {
    echo "OpenLoLa.icns is not reproducible from open-lola-app-icon.svg" >&2
    exit 1
  }
  cmp -s "$generated_preview" "$asset_directory/open-lola-social-preview.png" || {
    echo "open-lola-social-preview.png is not reproducible from its SVG source" >&2
    exit 1
  }
  echo "Brand assets are current and reproducible."
  exit 0
fi

cp "$generated_icon" "$asset_directory/OpenLoLa.icns"
cp "$generated_preview" "$asset_directory/open-lola-social-preview.png"
echo "Rendered OpenLoLa.icns and open-lola-social-preview.png."
