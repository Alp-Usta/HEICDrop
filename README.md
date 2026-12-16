# HEICDrop

A tiny native macOS menu bar app: drop photos or videos on the icon and the converted result lands on your clipboard, ready to paste anywhere.

**Images** (HEIC/HEIF, PNG, WebP, AVIF, TIFF) → JPEG at quality 85
- Optional **Shrink Images** for AI uploads: 2576 px (Claude's full detail) or 1568 px (about half the image tokens)
- Strips GPS location data by default
- Moves the original images to the Trash (optional)

**Videos** (MOV, MP4, M4V…) → H.264 MP4 under a size limit you pick (10 / 20 / 50 / 100 MB — 20 MB fits Discord's free tier)
- Bitrate is calculated from the video's length; long clips drop to 720p automatically
- Portrait videos stay upright; original videos are kept

Everything uses Apple frameworks (ImageIO, AVFoundation) — no dependencies, no network, zero idle CPU (no timers, no folder watching). Temporary results are deleted on the next drop and when the app quits.

## Build & install

Requires macOS 13+ and Xcode Command Line Tools (`xcode-select --install`).

```bash
./build.sh            # builds HEICDrop.app in this folder
./build.sh --install  # builds, copies to /Applications and launches
```

Then click the menu bar icon → **Open at Login**.

## Usage

Drag files onto the menu bar icon. It shows ⏳ while a video compresses and ✓ when the result is on your clipboard — just paste.
