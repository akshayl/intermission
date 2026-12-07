#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

. scripts/tools.sh
app="${INTERMISSION_BUILD_APP:-build/Intermission.app}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" .build/ModuleCache
"$compiler" -swift-version 5 -parse-as-library -O \
  -sdk "$sdk" -target "$target" \
  -module-cache-path .build/ModuleCache \
  Sources/*.swift \
  -o "$app/Contents/MacOS/Intermission"
cp scripts/session_control.py "$app/Contents/Resources/session_control.py"
cp Resources/Info.plist "$app/Contents/Info.plist"
# Optional: your own images for the two agents (see CUSTOMIZE.md).
for image in Claude OpenAI; do
  if [ -f "Assets/$image.png" ]; then cp "Assets/$image.png" "$app/Contents/Resources/"; fi
done
cp Assets/Intermission.svg "$app/Contents/Resources/Intermission.svg"
"$app/Contents/MacOS/Intermission" --export-icons .build/Intermission.iconset
/usr/bin/iconutil -c icns .build/Intermission.iconset -o "$app/Contents/Resources/Intermission.icns"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict "$app"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
printf 'Built %s\n' "$app"
