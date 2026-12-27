#!/bin/bash
# stalls.sh [FILE]: the moments in which the app on the iPhone stood still, newest last, and what it was doing then.
#
# The app notes them by itself in Documents/debug (see StallWatch.swift). This fetches the notes from the
# iPhone (or reads FILE), and puts names to the calls: those of iOS from the symbols Xcode has copied from
# the phone, those of the app from the last build for a phone. Nothing on the phone is changed.
set -e
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
here="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
file="$1"
if [ -z "$file" ]; then
  phone="$(xcrun devicectl list devices --json-output - 2>/dev/null | python3 -I -c '
import json, sys
text = sys.stdin.read(); found = json.loads(text[text.index("{"):])["result"]["devices"]
print(next((d["identifier"] for d in found if d["hardwareProperties"].get("platform") == "iOS" and d["hardwareProperties"].get("reality") == "physical"), ""))')"
  [ -n "$phone" ] || { echo "No iPhone found. Connect it and unlock it."; exit 1; }
  for name in stalls.txt stalls-where.txt; do
    xcrun devicectl device copy from --device "$phone" --domain-type appDataContainer --domain-identifier app.roomprint.Roomprint --source "Documents/debug/$name" --destination "$work/$name" > /dev/null 2>&1 || true
  done
  [ -f "$work/stalls.txt" ] && { echo "All of them:"; cat "$work/stalls.txt"; echo; }
  file="$work/stalls-where.txt"
fi
[ -f "$file" ] || { echo "Nothing has been noted about what it was doing."; exit 0; }
app="${APP:-$(find "$here/ios/build/Build/Products" -path '*iphoneos*' -path '*Roomprint.app/Roomprint' -type f 2>/dev/null | head -1)}"
python3 -I - "$file" "$app" <<'PY'
import glob, os, re, subprocess, sys
text, app = open(sys.argv[1], encoding="utf-8").read(), sys.argv[2]
homes = sorted(glob.glob(os.path.expanduser("~/Library/Developer/Xcode/iOS DeviceSupport/*/Symbols")), key=os.path.getmtime, reverse=True)
def image(name):
    if name in ("Roomprint", "Roomprint.debug.dylib"): return os.path.join(os.path.dirname(app), name) if app else None
    for home in homes:
        for place in (f"System/Library/Frameworks/{name}.framework/{name}", f"System/Library/PrivateFrameworks/{name}.framework/{name}", f"usr/lib/{name}", f"usr/lib/system/{name}", f"usr/lib/swift/{name}"):
            if os.path.exists(os.path.join(home, place)): return os.path.join(home, place)
wanted = {}
for name, far in re.findall(r"(?:: |< )(\S+?)\+([0-9a-f]+)", text): wanted.setdefault(name, set()).add(far)
names = {}
for name, far in wanted.items():
    path, far = image(name), sorted(far)
    if not path: continue
    said = subprocess.run(["xcrun", "atos", "-arch", "arm64e" if path.find("DeviceSupport") > 0 else "arm64", "-o", path, "-offset"] + ["0x" + f for f in far], capture_output=True, text=True).stdout.split("\n")
    for f, words in zip(far, said):
        if words and not words.startswith("0x"): names[name, f] = re.sub(r" \(in [^)]*\)", "", words)
for entry in text.strip("\n").split("\n"):
    head, *looks = entry.split("\r")
    print(head)
    for look in looks:
        print("  in:")
        for name, far, said in re.findall(r"(?:: |< )(\S+?)\+([0-9a-f]+)((?: (?!<)\S+)*)", look): print(f"    {name:26} {names.get((name, far)) or said.strip() or '+' + far}"[:190])
    print()
PY
