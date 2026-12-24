#!/usr/bin/env bash
set -euo pipefail
dest="$PWD/$1/Contents/Helpers"
/usr/libexec/PlistBuddy -c "Add :CicadaQwen bool true" "$1/Contents/Info.plist"
cd mod/Qwen
swift build -c release --only-use-versions-from-resolved-file
bin=$(swift build -c release --show-bin-path)
mkdir -p "$dest"
cp "$bin/CicadaASR" "$dest/"
cp -R "$bin/mlx-swift_Cmlx.bundle" "$dest/"
for license in .build/checkouts/*/LICENSE* .build/checkouts/mlx-swift/Source/Cmlx/*/LICENSE*; do
  printf '\n%s\n' "${license#.build/checkouts/}"
  cat "$license"
done > "$dest/../Resources/Qwen-Licenses.txt"
codesign --force --sign - "$dest/mlx-swift_Cmlx.bundle"
codesign --force --sign - "$dest/CicadaASR"
