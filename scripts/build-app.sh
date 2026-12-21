#!/bin/zsh
# Builds "build/Volet.app". Pass "debug" for a quicker development build.
set -e
cd "${0:h}/.."
config=${1:-release}
swift build --build-system native -Xswiftc -module-cache-path -Xswiftc "$PWD/.build/modules" -c $config --product FastFinder -j 4
app="build/Volet.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
# Replace the file rather than overwriting it, so a running copy keeps working.
rm -f "$app/Contents/MacOS/Volet"
cp .build/$config/FastFinder "$app/Contents/MacOS/Volet"
if [[ ! -f build/AppIcon.icns || scripts/icon.swift -nt build/AppIcon.icns ]]; then
  swift scripts/icon.swift build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Volet</string>
<key>CFBundleDisplayName</key><string>Volet</string>
<key>CFBundleIdentifier</key><string>com.simonjoliveau.volet</string>
<key>CFBundleExecutable</key><string>Volet</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>To find and open servers and network drives near you.</string>
<key>NSDesktopFolderUsageDescription</key><string>To show and organize the files on your Desktop.</string>
<key>NSDocumentsFolderUsageDescription</key><string>To show and organize the files in your Documents folder.</string>
<key>NSDownloadsFolderUsageDescription</key><string>To show and organize the files in your Downloads folder.</string>
<key>NSRemovableVolumesUsageDescription</key><string>To show and organize the files on this drive.</string>
<key>NSNetworkVolumesUsageDescription</key><string>To show and organize the files on this server.</string>
<key>NSBonjourServices</key><array><string>_smb._tcp</string></array>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>Folder</string>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>LSHandlerRank</key><string>Alternate</string>
<key>LSItemContentTypes</key><array><string>public.folder</string></array>
</dict></array>
</dict></plist>
P
./scripts/sign.sh "$app"
echo "Built $app"
