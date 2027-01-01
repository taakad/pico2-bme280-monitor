#!/usr/bin/env bash
# Build a distributable bundle of the whole system: source, prebuilt firmware
# UF2, installers (macOS + Windows) and docs. Output lands in dist/:
#
#   dist/pico2-bme280-monitor-<version>.zip   # works on Mac and Windows
#   dist/pico2-bme280-monitor-<version>.dmg   # macOS disk image (if hdiutil)
#
# The bundle contains no node_modules/dist/data: install.sh / install.ps1
# fetch Node, PostgreSQL and TimescaleDB on the target machine.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

version="${VERSION:-$(git describe --tags --always 2>/dev/null || echo dev)}"
name="pico2-bme280-monitor-$version"
stage="dist/$name"
rm -rf "$stage" "dist/$name.zip" "dist/$name.dmg"
mkdir -p "$stage"

# Track the same files git does, minus build outputs and dev cruft.
git ls-files -z | while IFS= read -r -d '' f; do
    mkdir -p "$stage/$(dirname "$f")"
    cp "$f" "$stage/$f"
done

# Ship the firmware binary so users never need the Arm toolchain.
if [ -f firmware/build/bme280_monitor.uf2 ]; then
    mkdir -p "$stage/firmware/uf2"
    cp firmware/build/bme280_monitor.uf2 "$stage/firmware/uf2/bme280_monitor.uf2"
    echo "including prebuilt firmware UF2"
else
    echo "note: no firmware/build/bme280_monitor.uf2 - run scripts/build.sh to include it"
fi

chmod +x "$stage/scripts/"*.sh 2>/dev/null || true

(cd dist && zip -qr "$name.zip" "$name" -x '*/.DS_Store')
echo "wrote dist/$name.zip ($(du -h "dist/$name.zip" | cut -f1))"

# --- macOS: drag-and-drop DMG with Setup.app ---------------------------------
# Classic drag-install layout: Setup.app sits next to an Applications alias so
# users can drag the app to /Applications, then run it. The app's Resources
# contain the whole bundle as a tar.gz; it shows a settings form (DB
# host/port/user/password, HTTP host/port) and runs scripts/install.sh with
# the entered values. Finder icon positions are baked in via AppleScript.
if command -v hdiutil >/dev/null 2>&1 && command -v swiftc >/dev/null 2>&1; then
    dmg="dist/$name.dmg"
    rm -f "$dmg"
    appdir="dist/Setup.app"
    rm -rf "$appdir"
    mkdir -p "$appdir/Contents/MacOS" "$appdir/Contents/Resources"
    echo "compiling installer app (swiftc) ..."
    swiftc -O -o "$appdir/Contents/MacOS/Setup" installer/macos/Setup.swift \
        -framework AppKit
    cat > "$appdir/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Pico2 BME280 Monitor Setup</string>
    <key>CFBundleIdentifier</key><string>dev.taakad.pico2-bme280-monitor.setup</string>
    <key>CFBundleExecutable</key><string>Setup</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${version#v}</string>
    <key>LSMinimumSystemVersion</key><string>12.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
    # Embed the bundle (same file set as the zip) as a tar.gz resource.
    (cd dist && COPYFILE_DISABLE=1 tar -czf "Setup.app/Contents/Resources/bundle.tar.gz" "$name")
    # Ad-hoc sign so Gatekeeper on the same machine accepts the freshly built app.
    codesign --force --deep -s - "$appdir" 2>/dev/null || true

    # Stage the DMG contents: Setup.app + an Applications alias for dragging.
    dmgstage="dist/dmg-stage"
    rm -rf "$dmgstage"
    mkdir -p "$dmgstage"
    cp -R "$appdir" "$dmgstage/"
    ln -s /Applications "$dmgstage/Applications"

    # Build a writable image, arrange icons via Finder, then convert to UDZO.
    rw_dmg="dist/.setup-rw.dmg"
    rm -f "$rw_dmg"
    hdiutil create -quiet -volname "Pico2 BME280 Monitor" -srcfolder "$dmgstage" \
        -ov -format UDRW "$rw_dmg"
    # Note: `hdiutil attach -quiet` suppresses the /Volumes line entirely, so
    # we must NOT use -quiet here — the awk below parses its output.
    mount_dir="$(hdiutil attach -readwrite -noverify "$rw_dmg" |
        awk -F'\t' '/\/Volumes\// {print $NF; exit}')"
    if [ -n "$mount_dir" ]; then
        osascript <<OSA || true
tell application "Finder"
    tell disk "Pico2 BME280 Monitor"
        open
        set current view of container window to icon view
        set the bounds of container window to {400, 200, 960, 500}
        set icon size of icon view options of container window to 96
        set arrangement of icon view options of container window to not arranged
        set position of item "Setup.app" of container window to {140, 160}
        set position of item "Applications" of container window to {420, 160}
        close
        update without registering applications
        delay 1
    end tell
end tell
OSA
        sync
        hdiutil detach -quiet "$mount_dir" || true
    fi
    hdiutil convert -quiet "$rw_dmg" -format UDZO -o "$dmg"
    rm -f "$rw_dmg"
    rm -rf "$dmgstage" "$appdir"
    # Ad-hoc sign the DMG itself so Gatekeeper reports a stable signature
    # instead of "unidentified". (Full bypass requires Developer ID +
    # notarization; without it users must right-click → Open once.)
    codesign --force --sign - "$dmg" 2>/dev/null || true
    echo "wrote $dmg ($(du -h "$dmg" | cut -f1)) with drag-and-drop Setup.app"
elif command -v hdiutil >/dev/null 2>&1; then
    # Fallback for machines without swiftc: classic folder-drag DMG.
    dmg="dist/$name.dmg"
    rm -f "$dmg"
    ln -sf /Applications "$stage/Applications" 2>/dev/null || true
    hdiutil create -quiet -volname "Pico2 BME280 Monitor" -srcfolder "$stage" -ov -format UDZO "$dmg"
    rm -f "$stage/Applications"
    echo "wrote $dmg ($(du -h "$dmg" | cut -f1)) [folder-drag fallback: swiftc missing]"
fi

rm -rf "$stage"
echo "bundle ready in dist/"
