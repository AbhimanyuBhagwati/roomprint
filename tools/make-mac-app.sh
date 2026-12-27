#!/bin/sh
# Makes Roomprint.app: an icon to click that opens the Mac viewer (it starts the viewer's
# server if that is not running, then shows it in the browser). The typed way, `roomprint`,
# does the same.
#   tools/make-mac-app.sh            makes ~/Applications/Roomprint.app
#   tools/make-mac-app.sh FOLDER     makes it in FOLDER instead
# To remove it again, put Roomprint.app in the Bin. Nothing else is installed.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WHERE="${1:-$HOME/Applications}"
APP="$WHERE/Roomprint.app"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/roomprint-app.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/Roomprint.app/Contents/MacOS" "$WORK/Roomprint.app/Contents/Resources" "$WORK/Roomprint.iconset"

# The icon: the phone's on a Mac tile, in every size Finder asks for.
swift "$ROOT/tools/make-mac-icon.swift" "$ROOT/tools/icon.png" "$WORK/icon.png"
for size in 16 32 128 256 512; do
  sips -z $size $size "$WORK/icon.png" --out "$WORK/Roomprint.iconset/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) "$WORK/icon.png" --out "$WORK/Roomprint.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$WORK/Roomprint.iconset" -o "$WORK/Roomprint.app/Contents/Resources/Roomprint.icns"

cat > "$WORK/Roomprint.app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Roomprint</string>
  <key>CFBundleDisplayName</key><string>Roomprint</string>
  <key>CFBundleIdentifier</key><string>app.roomprint.viewer</string>
  <key>CFBundleExecutable</key><string>Roomprint</string>
  <key>CFBundleIconFile</key><string>Roomprint</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

cat > "$WORK/Roomprint.app/Contents/MacOS/Roomprint" <<LAUNCH
#!/bin/sh
# Opens the Roomprint viewer: starts its server if it is not running, then shows it in the browser.
ROOT="$ROOT"
say() { /usr/bin/osascript -e "display alert \"Roomprint\" message \"\$1\"" >/dev/null 2>&1; }
[ -f "\$ROOT/tools/roomprint" ] || { say "The Roomprint folder is no longer at \$ROOT. Make this app again with tools/make-mac-app.sh from where the folder is now."; exit 1; }
NODE=\$(ls -d "\$HOME"/.nvm/versions/node/*/bin/node 2>/dev/null | sort -rV | head -1)
for n in /opt/homebrew/bin/node /usr/local/bin/node; do [ -x "\$NODE" ] || NODE="\$n"; done
[ -x "\$NODE" ] || NODE=\$(/bin/zsh -lc 'command -v node' 2>/dev/null | tail -1)
[ -x "\$NODE" ] || { say "Roomprint needs Node.js, and none was found on this Mac."; exit 1; }
"\$NODE" "\$ROOT/tools/roomprint" >/dev/null 2>&1 || say "The viewer could not be opened. In a terminal, type roomprint to see why."
LAUNCH
chmod +x "$WORK/Roomprint.app/Contents/MacOS/Roomprint"

mkdir -p "$WHERE"
rm -rf "$APP"
mv "$WORK/Roomprint.app" "$APP"
touch "$APP"
echo "Made $APP"
