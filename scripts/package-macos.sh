#!/usr/bin/env bash
set -euo pipefail

if [[ $(uname -s) != Darwin ]]; then
  echo "LiteSSH packaging requires macOS." >&2
  exit 1
fi
cd "$(dirname "$0")/.."

bundle=dist/LiteSSH.app
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
executable="$bundle/Contents/MacOS/LiteSSH"
if [[ ${1:-} == --universal ]]; then
  # SwiftPM's combined multi-arch build uses Xcode and requires its optional
  # Metal toolchain. Build each architecture with SwiftPM and merge the slices.
  swift build -c release --product LiteSSH --arch arm64
  swift build -c release --product LiteSSH --arch x86_64
  bin_dir=$(swift build -c release --show-bin-path --arch arm64)
  intel_dir=$(swift build -c release --show-bin-path --arch x86_64)
  /usr/bin/lipo -create "$bin_dir/LiteSSH" "$intel_dir/LiteSSH" -output "$executable"
  chmod 755 "$executable"
else
  swift build -c release --product LiteSSH
  bin_dir=$(swift build -c release --show-bin-path)
  install -m 755 "$bin_dir/LiteSSH" "$executable"
fi
install -m 644 SwiftTerm-LICENSE.txt "$bundle/Contents/Resources/SwiftTerm-LICENSE.txt"
install -m 644 Assets/LiteSSH.icns "$bundle/Contents/Resources/LiteSSH.icns"
if [[ -d "$bin_dir/SwiftTerm_SwiftTerm.bundle" ]]; then
  /usr/bin/ditto "$bin_dir/SwiftTerm_SwiftTerm.bundle" "$bundle/Contents/Resources/SwiftTerm_SwiftTerm.bundle"
fi
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>LiteSSH</string>
    <key>CFBundleIdentifier</key><string>com.litessh.app</string>
    <key>CFBundleName</key><string>LiteSSH</string>
    <key>CFBundleIconFile</key><string>LiteSSH.icns</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.3.0</string>
    <key>CFBundleVersion</key><string>6</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
/usr/bin/codesign --force --sign - "$bundle"
/usr/bin/ditto -c -k --keepParent "$bundle" dist/LiteSSH-macOS.zip
echo "dist/LiteSSH-macOS.zip"
