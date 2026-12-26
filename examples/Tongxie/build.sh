set -eu
src=$(cd "$(dirname "$0")" && pwd)
dest=${1:?Specify an unused directory}
mkdir "$dest"
app="$dest/同写.app/Contents"
mkdir -p "$app/MacOS"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Tongxie</string>
<key>CFBundleName</key><string>同写</string>
<key>CFBundleIdentifier</key><string>local.tongxie.papertrial</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMultipleInstancesProhibited</key><true/>
</dict></plist>
PLIST
shift
xcrun swiftc -swift-version 5 -parse-as-library "$src/Panel.swift" "$@" -o "$app/MacOS/Tongxie"
cp "$src/pen.py" "$dest/pen.py"
