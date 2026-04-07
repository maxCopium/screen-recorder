# ScreenRecorder

A lightweight macOS screen recorder with live webcam overlay, system audio, and microphone capture.

## Quick Start

```bash
./build-app.sh
open ScreenRecorder.app
```

This builds a release binary and packages it as a standard `.app` bundle. Double-click it from Finder, or drag it to `/Applications`.

## Permissions

On first launch, macOS will prompt for:

- **Screen Recording** — System Settings > Privacy & Security > Screen Recording
- **Camera** — System Settings > Privacy & Security > Camera
- **Microphone** — System Settings > Privacy & Security > Microphone

> After granting Screen Recording, **quit and relaunch** the app.

## Features

- 1080p screen capture with webcam overlay (bottom-left)
- Webcam shape: circle, rounded rectangle, or square
- Webcam size: 10–40% of screen width
- Dual audio: system + microphone
- Quality: High (5 Mbps), Medium (2.5 Mbps), Low (1 Mbps)
- Output: `~/Desktop/recording-YYYY-MM-DD_HH-mm-ss.mov`

## Requirements

- macOS 13 (Ventura) or later
- Xcode Command Line Tools (`xcode-select --install`)

## Development

For debug builds with console output:

```bash
./run.sh
```
