#!/bin/bash
# ./build.sh            build HEICDrop.app here
# ./build.sh --install  build, copy to /Applications and launch
set -euo pipefail
cd "$(dirname "$0")"
APP="HEICDrop.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"; cp Info.plist "$APP/Contents/"
swiftc -O -parse-as-library HEICDrop.swift -o "$APP/Contents/MacOS/HEICDrop" \
  -framework Cocoa -framework ImageIO -framework AVFoundation -framework ServiceManagement
codesign --force --sign - "$APP"
echo "Built $APP"
if [[ "${1:-}" == "--install" ]]; then
  pkill -x HEICDrop || true
  rm -rf "/Applications/$APP"; cp -R "$APP" /Applications/
  open "/Applications/$APP"
  echo "Installed. Click the icon → Open at Login to keep it."
fi
