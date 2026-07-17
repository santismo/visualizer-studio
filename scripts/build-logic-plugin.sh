#!/bin/zsh
set -euo pipefail

task_root="$(cd "$(dirname "$0")/.." && pwd)"
sdk_root="$task_root/work/AudioUnitSDK"
sdk_build="$task_root/work/AUSDKBuild/Build/Products/Release/libAudioUnitSDK.a"
component_path="$task_root/build/Visualizer Studio.component"
signing_identity="${VISUALIZER_CODESIGN_IDENTITY:-}"

if [[ -z "$signing_identity" ]]; then
  signing_identity="$(security find-identity -v -p codesigning 2>/dev/null | sed -n '1s/.*"\(.*\)"/\1/p')"
fi
if [[ -z "$signing_identity" ]]; then
  signing_identity="-"
fi

if [[ ! -d "$sdk_root/.git" ]]; then
  mkdir -p "$task_root/work"
  git clone --depth 1 https://github.com/apple/AudioUnitSDK.git "$sdk_root"
fi
if [[ ! -f "$sdk_build" ]]; then
  xcodebuild -project "$sdk_root/AudioUnitSDK.xcodeproj" -scheme AudioUnitSDK -configuration Release \
    -derivedDataPath "$task_root/work/AUSDKBuild" build CODE_SIGNING_ALLOWED=NO
fi

rm -rf "$component_path"
mkdir -p "$component_path/Contents/MacOS"
cp "$task_root/Resources/VisualizerLogicSuite-Info.plist" "$component_path/Contents/Info.plist"

compiler_flags=( -std=c++23 -O2 -fvisibility=hidden -fobjc-arc -arch x86_64 -arch arm64
  -I"$sdk_root/include" -I"$task_root/AudioUnits" )
linker_flags=( "$sdk_build" -bundle -framework AudioToolbox -framework CoreAudio -framework CoreMIDI -framework CoreFoundation -framework AppKit -framework QuartzCore )

clang++ "${compiler_flags[@]}" "$task_root/AudioUnits/VisualizerLogicSuite.cpp" "$task_root/AudioUnits/VisualizerLogicUI.mm" \
  "${linker_flags[@]}" -o "$component_path/Contents/MacOS/VisualizerLogicSuite"

codesign --force --sign "$signing_identity" --timestamp=none "$component_path"
echo "$component_path"
