# Lumare

[简体中文](README.md) · [MIT license](LICENSE) · [Contributing](CONTRIBUTING.md)

**v0.1.0 Beta** is a source release for macOS 15 or later. No notarized installer is included.

Record a display or a window to H.264 MP4 with separate controls for system audio and microphone input. Trim a clip, remove a section, or compress an export locally. Lumare uses Swift, ScreenCaptureKit, AVFoundation and a Rust core. No external audio driver or FFmpeg installation is needed to run it.

## Build

Install Xcode with the macOS 15 SDK or later and Rust 1.80+ with Cargo. From the repository root, run

```sh
./scripts/build.sh --test-core
./scripts/build.sh
open build/Lumare.app
```

The build targets the current Mac and uses ad hoc signing by default. macOS may request permission again after a rebuild.

## Record and edit

Allow Lumare under System Settings → Privacy & Security → Screen & System Audio Recording. Reopen the app if prompted. Choose a source and press ⌘⇧R while Lumare is in front to start or stop. Recordings default to `~/Movies/Lumare`.

The microphone starts off. A single window limits the picture, but other tabs in the same app may still be audible. Silence unrelated tabs and notifications before recording.

Press ⌘O to edit a local video without granting screen capture access. Use I and O to select a range, then keep or remove it. Press ⌘Z to undo and ⌘E to export the full timeline to a new file. Closing the editor discards edit history. Optional 2× upscaling requires Xcode 26+, macOS 26+ and compatible hardware and input dimensions.

## Test coverage

The [test report](docs/交接.md) documents a single-window recording with verified system audio on Apple silicon. Microphone mixing, multiple displays, long sessions and Intel Macs still need live testing.
