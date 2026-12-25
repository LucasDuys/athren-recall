#!/bin/bash
source "$(dirname "$0")/env.sh"
if [[ "${1:-}" == --feed ]]; then
    appdir=".work/Messages Sample.app/Contents"
    mkdir -p "$appdir/MacOS"
    cat >"$appdir/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Messages Sample</string>
<key>CFBundleExecutable</key><string>Feed</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIdentifier</key><string>nl.athren.recall.test.messages</string>
</dict></plist>
PLIST
    exec xcrun swiftc Tests/VM/Feed.swift -o "$appdir/MacOS/Feed"
fi
if [[ "${1:-}" == --terminal ]]; then
    # The VM terminal ladder (Tests/VM/lab.sh run terminal) builds the same way.
    exec "${swift[@]}" -D RECALL_DESKTOP_TEST "${app[@]}" Tests/VM/Terminal/*.swift -o .work/terminal
fi
mkdir -p ".work/Local Field.app/Contents/MacOS" .work/browser
cat >".work/Local Field.app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Local Field</string>
<key>CFBundleExecutable</key><string>Local Field</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIdentifier</key><string>nl.athren.recall.test.field</string>
</dict></plist>
PLIST
xcrun swiftc Tests/Desktop/Field.swift -o ".work/Local Field.app/Contents/MacOS/Local Field"
"${swift[@]}" -D RECALL_DESKTOP_TEST "${app[@]}" "${2:-Tests/Desktop/Live.swift}" -o .work/desktop
if [[ "${1:-}" == --compile-only ]]; then exit 0; fi
.work/desktop
