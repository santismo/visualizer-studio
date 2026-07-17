# Visualizer Studio for Logic Pro

Visualizer Studio is a native Logic Pro Audio Unit v2 prototype for music visualization. The current delivery keeps source discovery inside Logic: one component bundle contains the Master visualizer plus optional per-track Audio and MIDI sources.

## Current plugin workflow

1. Add **VIZR: Visualizer Studio** to the Stereo Out Audio FX slot.
2. Open its plug-in window. It defaults to **Tracks**, so the Master Mix is hidden until you choose **All sources** or **Master only**.
3. For independent track visuals, add **VIZR: Visualizer Audio Source** to an audio track's Audio FX chain.
4. For MIDI activity, add **VIZR: Visualizer MIDI Source** to a MIDI FX slot. It forwards MIDI to the instrument.

The Master visualizer deliberately focuses on two source-native views: **Oscilloscope** for audio and **Piano roll** for MIDI. Source view chooses the correct one automatically. The oscilloscope draws the captured left/right waveform, so it remains still when the source is silent. The piano roll records note-on/note-off spans and sustain-pedal holds, then scrolls with Logic's transport beat/tempo callback. The right edge of its stage is the transport position, with no grid, playhead line, or stage labels. Pressing play or relocating transport clears old MIDI spans before the new timeline runs.

Click a visual stage to select its source. The Track Settings sidebar gives each source its own visibility, visual color, sensitivity, size, rotation, and X/Y position. Stages can be directly dragged and intentionally overlap. They are transparent layers—only the canvas has a black backdrop—so a stage never paints a black card over assets below it. MIDI sources also support their own note shape or emoji; MIDI combined retains every selected source's individual visual treatment.

## Architecture

`Visualizer Studio.component` exports three Audio Unit components from one signed universal binary:

| Component | Logic placement | Purpose |
| --- | --- | --- |
| `VIZR: Visualizer Studio` | Stereo Out Audio FX | Transparent master effect and custom Cocoa visualizer UI. |
| `VIZR: Visualizer Audio Source` | Track Audio FX | Transparent per-track waveform, peak/RMS, and stereo source. |
| `VIZR: Visualizer MIDI Source` | MIDI FX | MIDI note, controller, expression source with pass-through output. |

All components use `LogicSourceRegistry.h`, an in-process capture registry with non-blocking render writes and snapshot reads. This removes the previous standalone app / shared-memory discovery requirement.

## Download and install

1. Download **`Visualizer-Studio-1.0.3-macOS.zip`** from the [latest release](https://github.com/santismo/visualizer-studio/releases/latest).
2. Unzip it.
3. Drag **Visualizer Studio.component** into `~/Library/Audio/Plug-Ins/Components`.
4. Quit and reopen Logic so it rescans the plug-in.

## Build

Requirements: macOS, Xcode Command Line Tools, and Xcode's Audio Unit SDK dependencies. The build script fetches Apple's AudioUnitSDK into a local ignored `work/` directory when needed.

```zsh
zsh scripts/build-logic-plugin.sh
```

The result is `build/Visualizer Studio.component`. To install a build from source:

```zsh
ditto "build/Visualizer Studio.component" "$HOME/Library/Audio/Plug-Ins/Components/Visualizer Studio.component"
```

Quit and reopen Logic after installation so it rescans the component.

## Validation

The three components are validated with Apple's `auval` tool:

```zsh
auval -v aufx VZVS VIZR
auval -v aufx VZAS VIZR
auval -v aumi VZMS VIZR
```

## License

MIT © 2026 Santismo. See [LICENSE](LICENSE).
