#!/bin/zsh
set -euo pipefail

task_root="$(cd "$(dirname "$0")/.." && pwd)"
app_path="$task_root/build/Visualizer Studio.app"
visualizer_signing_identity="${VISUALIZER_CODESIGN_IDENTITY:-}"

if [[ -z "$visualizer_signing_identity" ]]; then
  visualizer_signing_identity="$(security find-identity -v -p codesigning 2>/dev/null | sed -n '1s/.*"\(.*\)"/\1/p')"
fi
if [[ -z "$visualizer_signing_identity" ]]; then
  visualizer_signing_identity="-"
fi

cd "$task_root"
swift build -c release
rm -rf "$app_path"
mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
cp "$task_root/Resources/Info.plist" "$app_path/Contents/Info.plist"
cp "$task_root/.build/release/VisualizerStudio" "$app_path/Contents/MacOS/VisualizerStudio"
cp "$task_root/Resources/VisualizerStudio.icns" "$app_path/Contents/Resources/VisualizerStudio.icns"
codesign --force --sign "$visualizer_signing_identity" --timestamp=none "$app_path"
echo "$app_path"
