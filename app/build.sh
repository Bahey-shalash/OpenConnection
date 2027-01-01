#!/bin/zsh
set -eu
cd "${0:A:h}"
export CLANG_MODULE_CACHE_PATH="${TMPDIR:-/tmp}/openconnection-app-clang"
export SWIFTPM_MODULECACHE_OVERRIDE="${TMPDIR:-/tmp}/openconnection-app-manifest"
build_dir="${OPENCONNECTION_BUILD_DIR:-${TMPDIR:-/tmp}/openconnection-app-build}"
swift build --disable-sandbox --cache-path "${TMPDIR:-/tmp}/openconnection-app-cache" --scratch-path "$build_dir" -Xswiftc -module-cache-path -Xswiftc "${TMPDIR:-/tmp}/openconnection-app-modules"
app=build/OpenConnection.app
mkdir -p $app/Contents/MacOS $app/Contents/Resources
cp "$build_dir/debug/OpenConnectionApp" $app/Contents/MacOS/.OpenConnection.new
mv -f $app/Contents/MacOS/.OpenConnection.new $app/Contents/MacOS/OpenConnection
# Info.plist: bundle identity, the openconnection: link scheme and the languages the string catalog covers.
python3 - <<'PY'
import json, plistlib
from pathlib import Path
# The bundle identifier comes from deployment/identities.json, the one source of the names the firewall trusts.
identities = json.loads(Path('../deployment/identities.json').read_text())
Path('build/OpenConnection.app/Contents/Info.plist').write_bytes(plistlib.dumps({
 'CFBundleIdentifier':identities['bundleIdentifiers']['app'],'CFBundleName':'OpenConnection','CFBundleExecutable':'OpenConnection','CFBundlePackageType':'APPL',
 'CFBundleShortVersionString':'0.1.1','CFBundleVersion':'1','LSMinimumSystemVersion':'15.0','NSHighResolutionCapable':True,
 'CFBundleDevelopmentRegion':'en','CFBundleLocalizations':['en','de'],
 'CFBundleURLTypes':[{'CFBundleURLName':'OpenConnection link','CFBundleURLSchemes':['openconnection']}]}))
PY
# Compile the string catalog (English source, German translation) into the bundle's Resources.
rm -rf $app/Contents/Resources/en.lproj $app/Contents/Resources/de.lproj
xcrun xcstringstool compile Resources/Localizable.xcstrings --output-directory $app/Contents/Resources
# The monitor package's pinned public suffix list is a SwiftPM resource bundle. Its accessor looks next to the app.
rm -rf $app/OpenConnectionMonitor_TrafficStats.bundle
if [ -d "$build_dir/debug/OpenConnectionMonitor_TrafficStats.bundle" ]; then cp -R "$build_dir/debug/OpenConnectionMonitor_TrafficStats.bundle" $app/; fi
