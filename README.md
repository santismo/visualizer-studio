# Visualizer Studio for Logic Pro

Visualizer Studio is a native Logic Pro Audio Unit v2 prototype for music visualization. The current delivery keeps source discovery inside Logic: one component bundle contains the Master visualizer plus optional per-track Audio and MIDI sources.

## Current plugin workflow

1. Add **VIZR: Visualizer Studio** to the Stereo Out Audio FX slot.
2. Open its plug-in window to see the master mix visualizer.
3. For independent track visuals, add **VIZR: Visualizer Audio Source** to an audio track's Audio FX chain.
4. For MIDI activity, add **VIZR: Visualizer MIDI Source** to a MIDI FX slot. It forwards MIDI to the instrument.

The Master visualizer detects all sources in-process. It includes Spectrum, Orbit, and Grid modes, per-source labels, and randomized colour/layout styling.

## Architecture

`Visualizer Studio.component` exports three Audio Unit components from one signed universal binary:

| Component | Logic placement | Purpose |
| --- | --- | --- |
| `VIZR: Visualizer Studio` | Stereo Out Audio FX | Transparent master effect and custom Cocoa visualizer UI. |
| `VIZR: Visualizer Audio Source` | Track Audio FX | Transparent per-track peak/RMS source. |
| `VIZR: Visualizer MIDI Source` | MIDI FX | MIDI activity source with pass-through output. |

All components use `LogicSourceRegistry.h`, an in-process lock-free registry. This removes the previous standalone app / shared-memory discovery requirement.

## Build

Requirements: macOS, Xcode Command Line Tools, and Xcode's Audio Unit SDK dependencies. The build script fetches Apple's AudioUnitSDK into a local ignored `work/` directory when needed.

```zsh
zsh scripts/build-logic-plugin.sh
```

The result is `build/Visualizer Studio.component`.

To install it locally:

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
