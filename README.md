# Visualizer Studio for Logic Pro

Visualizer Studio is a native Logic Pro Audio Unit v2 prototype for music visualization. The current delivery keeps source discovery inside Logic: one component bundle contains the Master visualizer plus optional per-track Audio and MIDI sources.

## Current plugin workflow

1. Add **VIZR: Visualizer Studio** to the Stereo Out Audio FX slot.
2. Open its plug-in window. It defaults to **Tracks**, so the Master Mix is hidden until you choose **All sources** or **Master only**.
3. For independent track visuals, add **VIZR: Visualizer Audio Source** to an audio track's Audio FX chain.
4. For MIDI activity, add **VIZR: Visualizer MIDI Source** to a MIDI FX slot. It forwards MIDI to the instrument.

The Master visualizer deliberately focuses on two source-native views: **Oscilloscope** for audio and **Piano roll** for MIDI. Source view chooses the correct one automatically. The oscilloscope draws the captured left/right waveform, so it remains still when the source is silent. The piano roll records note-on/note-off spans and sustain-pedal holds, then scrolls with Logic's transport beat/tempo callback. The right edge of its stage is the transport position, with no grid, playhead line, or stage labels. Pressing play or relocating transport clears old MIDI spans before the new timeline runs.

Logic's supplied context name is used for each source when the host provides one. Click the actual waveform or MIDI note to select a source, or select it in the source list; either action immediately loads that source's settings. Click that selected visual again—or an empty part of the canvas—to deselect it and hide the editing border. This cleared state persists across live source-list refreshes until a source is selected again. The Track Settings sidebar gives each source its own visibility, visual color, sensitivity, size (up to 12×), rotation, and X/Y position; transform snap uses 24 px steps and 15° angles. Stages can be directly dragged and intentionally overlap. They are transparent layers—only the canvas has a black backdrop—so a stage never paints a black card over assets below it. MIDI history can retain 1/2/4/8 bars, the latest note/chord (including sustained overlaps), or the last 4/8/16/32/64/96 notes.

## Architecture

`Visualizer Studio.component` exports three Audio Unit components from one signed universal binary:

| Component | Logic placement | Purpose |
| --- | --- | --- |
| `VIZR: Visualizer Studio` | Stereo Out Audio FX | Transparent master effect and custom Cocoa visualizer UI. |
| `VIZR: Visualizer Audio Source` | Track Audio FX | Transparent per-track waveform, peak/RMS, and stereo source. |
| `VIZR: Visualizer MIDI Source` | MIDI FX | MIDI note, controller, expression source with pass-through output. |

All components use `LogicSourceRegistry.h`, a user-private shared-memory capture registry with non-blocking render writes and snapshot reads. It works whether Logic hosts a source tap and the master view in one process or separate execution contexts.

## Download and install

1. Download the latest macOS release from the [project releases](https://github.com/santismo/visualizer-studio/releases/latest).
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
