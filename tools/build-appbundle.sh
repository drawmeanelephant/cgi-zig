#!/bin/sh
set -eu

if [ "$#" -ne 4 ]; then
    echo "usage: $0 CGID CGIBAR EXAMPLES_DIR OUTPUT_APP" >&2
    exit 2
fi

cgid=$1
cgibar=$2
examples=$3
out=$4
stage="$out.stage.$$"
trap 'rm -rf "$stage"' EXIT HUP INT TERM
rm -rf "$stage"
mkdir -p "$stage/Contents/MacOS" "$stage/Contents/Resources/examples"
cp "$cgid" "$stage/Contents/MacOS/cgid"
cp "$cgibar" "$stage/Contents/MacOS/cgibar"
chmod 755 "$stage/Contents/MacOS/cgid" "$stage/Contents/MacOS/cgibar"
cp -R "$examples/www" "$stage/Contents/Resources/examples/www"
cp -R "$examples/cgi-bin" "$stage/Contents/Resources/examples/cgi-bin"
cp -R "$examples/lib" "$stage/Contents/Resources/examples/lib"
cp -R "$examples/blosxom" "$stage/Contents/Resources/examples/blosxom"
cat > "$stage/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>cgibar</string>
    <key>CFBundleIdentifier</key>
    <string>dev.cgi-zig.cgibar</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>cgi.zig</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.2</string>
    <key>CFBundleVersion</key>
    <string>0.2</string>
    <key>LSMinimumSystemVersion</key>
    <string>12.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST
rm -rf "$out"
mv "$stage" "$out"
trap - EXIT HUP INT TERM
