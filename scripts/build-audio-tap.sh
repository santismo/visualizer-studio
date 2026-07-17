#!/bin/zsh
set -euo pipefail

task_root="$(cd "$(dirname "$0")/.." && pwd)"
sdk_root="$task_root/work/AudioUnitSDK"
sdk_build="$task_root/work/AUSDKBuild/Build/Products/Release/libAudioUnitSDK.a"
audio_component_path="$task_root/build/Visualizer Audio Tap.component"
midi_component_path="$task_root/build/Visualizer MIDI Tap.component"
visualizer_signing_identity="${VISUALIZER_CODESIGN_IDENTITY:-}"

if [[ -z "$visualizer_signing_identity" ]]; then
  visualizer_signing_identity="$(security find-identity -v -p codesigning 2>/dev/null | sed -n '1s/.*"\(.*\)"/\1/p')"
fi
if [[ -z "$visualizer_signing_identity" ]]; then
  visualizer_signing_identity="-"
fi

if [[ ! -d "$sdk_root/.git" ]]; then
  mkdir -p "$task_root/work"
  git clone --depth 1 https://github.com/apple/AudioUnitSDK.git "$sdk_root"
fi

if [[ ! -f "$sdk_build" ]]; then
  xcodebuild -project "$sdk_root/AudioUnitSDK.xcodeproj" -scheme AudioUnitSDK -configuration Release \
    -derivedDataPath "$task_root/work/AUSDKBuild" build CODE_SIGNING_ALLOWED=NO
fi

rm -rf "$audio_component_path" "$midi_component_path"
mkdir -p "$audio_component_path/Contents/MacOS" "$midi_component_path/Contents/MacOS"
cp "$task_root/Resources/VisualizerAudioTap-Info.plist" "$audio_component_path/Contents/Info.plist"
cp "$task_root/Resources/VisualizerMIDITap-Info.plist" "$midi_component_path/Contents/Info.plist"

compiler_flags=( -std=c++23 -O2 -fvisibility=hidden -arch x86_64 -arch arm64
  -I"$sdk_root/include" -I"$task_root/AudioUnits" )
linker_flags=( "$sdk_build" -bundle -framework AudioToolbox -framework CoreAudio -framework CoreMIDI -framework CoreFoundation )

clang++ "${compiler_flags[@]}" "$task_root/AudioUnits/VisualizerAudioTap.cpp" "${linker_flags[@]}" \
  -o "$audio_component_path/Contents/MacOS/VisualizerAudioTap"
clang++ "${compiler_flags[@]}" "$task_root/AudioUnits/VisualizerMIDITap.cpp" "${linker_flags[@]}" \
  -o "$midi_component_path/Contents/MacOS/VisualizerMIDITap"

codesign --force --sign "$visualizer_signing_identity" --timestamp=none "$audio_component_path"
codesign --force --sign "$visualizer_signing_identity" --timestamp=none "$midi_component_path"
echo "$audio_component_path"
echo "$midi_component_path"
