# HEICDrop

A tiny native macOS menu bar app: drop photos on the icon and they're converted to JPEG and copied to your clipboard, ready to paste anywhere.

- Converts HEIC/HEIF (and PNG, WebP, AVIF, TIFF) to JPEG at quality 85 using Apple's ImageIO — no dependencies
- Copies the result to the clipboard as both an image and a file, so it pastes into chat apps, browsers, Notes and Finder
- Moves the originals to the Trash (optional)
- Strips GPS location data by default (optional)
- Cleans up its temporary JPEGs automatically
- Zero idle CPU: no timers, no folder watching — it only runs when you drop something

## Build & install

Requires macOS 13+ and Xcode Command Line Tools (`xcode-select --install`).

```bash
./build.sh            # builds HEICDrop.app in this folder
./build.sh --install  # builds, copies to /Applications and launches
```

Then click the menu bar icon → **Open at Login**.

## Usage

Drag one or more images onto the menu bar icon. It shows a ✓ when the JPEGs are on your clipboard — just paste.

Menu options: **Move Originals to Trash**, **Remove Location Data**, **Open at Login**.
